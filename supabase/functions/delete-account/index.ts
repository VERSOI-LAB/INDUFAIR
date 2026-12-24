// 회원 탈퇴: 올린 물건·업체 소개를 내리고, 내 정보를 지운 뒤 계정을 닫는다.
//   - 본인 확인: 본문 { password } 로 비밀번호를 한 번 더 확인 (틀리면 wrong_password).
//     카카오·구글 회원은 비밀번호 대신, 10분 안에 그 계정으로 다시 로그인한 세션이면 됨 (아니면 reauth_required)
//   - 결제 후 수령 완료·정산이 끝나지 않은 거래가 있으면 탈퇴할 수 없음 (orders_in_progress)
//   - 거래·채팅 기록은 법정 보관 기간 때문에 남기고, 프로필만 '탈퇴한 회원'으로 바꿈
//     신원 정보는 withdrawn_members 에 따로 보관 (결제 5년, 거래·신고 3년)
//   - 계정은 soft delete: 다시 로그인할 수 없고, 같은 이메일로 새로 가입할 수 있음
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

// 이 세션이 최근에 카카오·구글 로그인으로 만들어졌는지. 토큰을 새로 받아도 처음 로그인한 시각(amr)은 그대로다
//   (토큰은 getUser 로 진짜인지 확인한 뒤에만 넘길 것)
const REAUTH_SECONDS = 10 * 60;
function recentSocialLogin(token: string): boolean {
  try {
    const part = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const amr = JSON.parse(atob(part.padEnd(Math.ceil(part.length / 4) * 4, "="))).amr;
    const now = Date.now() / 1000;
    return Array.isArray(amr) && amr.some((a) => a?.method === "oauth" && typeof a.timestamp === "number" && now - a.timestamp < REAUTH_SECONDS);
  } catch { return false; }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ code: "method_not_allowed" }, 405);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: who } = await admin.auth.getUser(token);
  const user = who?.user;
  if (!user) return json({ code: "login_required" }, 401);
  const uid = user.id;

  // 비밀번호를 한 번 더 확인 (실수·남이 쓰던 기기에서 탈퇴하는 걸 막기)
  let body: { password?: unknown } = {};
  try { body = await req.json(); } catch { /* 빈 본문 */ }
  const password = typeof body.password === "string" ? body.password : "";
  if (!password && !recentSocialLogin(token)) {
    const social = (user.identities || []).some((i) => i.provider !== "email");
    return json({ code: social ? "reauth_required" : "password_required" }, 400);
  }
  if (password) {
    if (!user.email) return json({ code: "failed" }, 500);
    const checker = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: signed, error: pwErr } = await checker.auth.signInWithPassword({ email: user.email, password });
    if (pwErr || !signed?.session) {
      const status = (pwErr as { status?: number } | null)?.status;
      return json({ code: status === 429 ? "too_many_tries" : "wrong_password" }, status === 429 ? 429 : 401);
    }
    // 확인용으로 생긴 세션은 바로 닫음
    await admin.auth.admin.signOut(signed.session.access_token, "local").catch(() => {});
  }

  // 끝나지 않은 거래: 결제됐는데 구매자가 아직 구매 확정을 안 했거나(가상계좌 입금 대기 포함), 판매자 정산이 남은 주문
  const { data: orders, error: oErr } = await admin.from("market_orders")
    .select("id,buyer_id,seller_id,received_at").in("status", ["paid", "waiting"]).or(`buyer_id.eq.${uid},seller_id.eq.${uid}`);
  if (oErr) { console.error("orders", oErr); return json({ code: "failed" }, 500); }
  if ((orders || []).some((o) => !o.received_at)) return json({ code: "orders_in_progress" }, 409);
  const { data: pending, error: sErr } = await admin.from("order_settlements")
    .select("id").eq("seller_id", uid).in("status", ["scheduled", "failed"]).limit(1);
  if (sErr) { console.error("settlements", sErr); return json({ code: "failed" }, 500); }
  if (pending && pending.length) return json({ code: "orders_in_progress" }, 409);

  // 거래·결제·신고 기록이 있으면 신원 정보를 따로 보관 (사기 치고 탈퇴하는 경우 대비, 기간이 지나면 자동 삭제). 실패하면 아무것도 지우지 않고 멈춤
  const { error: aErr } = await admin.rpc("archive_withdrawn_member", { p_uid: uid });
  if (aErr) { console.error("archive", aErr); return json({ code: "failed", step: "archive" }, 500); }

  // 올린 서류(사업자등록증 등)와 프로필 사진 파일. 모두 '내 id/파일이름' 으로 저장되어 있음
  for (const bucket of ["biz-docs", "biz-certs", "avatars"]) {
    const { data: files, error: lErr } = await admin.storage.from(bucket).list(uid, { limit: 1000 });
    const paths = (files || []).filter((f) => f.id).map((f) => `${uid}/${f.name}`);
    const { error: fErr } = lErr || !paths.length ? { error: lErr } : await admin.storage.from(bucket).remove(paths);
    if (fErr) { console.error("files", bucket, fErr); return json({ code: "failed", step: "files" }, 500); }
  }

  const now = new Date().toISOString();
  const steps: [string, PromiseLike<{ error: unknown }>][] = [
    ["subscriptions", admin.from("biz_subscriptions")
      .update({ status: "ended", next_charge_at: null, billing_key: "", canceled_at: now, updated_at: now })
      .eq("owner_id", uid).in("status", ["active", "past_due", "canceled"])],
    ["products", admin.from("products").update({ status: "deleted" }).eq("seller_profile_id", uid).neq("status", "deleted")],
    ["businesses", admin.from("businesses").update({ status: "deleted" }).eq("owner_id", uid).neq("status", "deleted")],
    ["payout", admin.from("seller_payout_accounts").delete().eq("profile_id", uid)],
    ["verification", admin.from("business_verifications").delete().eq("profile_id", uid)],
    ["addresses", admin.from("addresses").delete().eq("profile_id", uid)],
    ["refund_accounts", admin.from("order_refund_accounts").delete().eq("buyer_id", uid)],
    ["favorites", admin.from("favorites").delete().eq("profile_id", uid)],
    ["business_likes", admin.from("business_likes").delete().eq("profile_id", uid)],
    ["keyword_alerts", admin.from("keyword_alerts").delete().eq("profile_id", uid)],
    ["notifications", admin.from("notifications").delete().eq("profile_id", uid)],
    ["push_subscriptions", admin.from("push_subscriptions").delete().eq("profile_id", uid)],
    ["rfq", admin.from("rfq_requests").update({ status: "closed" }).eq("buyer_id", uid).eq("status", "open")],
    ["company_profiles", admin.from("company_profiles").delete().eq("profile_id", uid)],
    ["support_alerts", admin.from("support_alerts").delete().eq("profile_id", uid)],
    ["support_alert_sent", admin.from("support_alert_sent").delete().eq("profile_id", uid)],
    ["marketing_consents", admin.from("marketing_consents").delete().eq("profile_id", uid)],
    ["journey_sends", admin.from("journey_sends").delete().eq("profile_id", uid)],
  ];
  for (const [name, run] of steps) {
    const { error } = await run;
    if (error) { console.error(name, error); return json({ code: "failed", step: name }, 500); }
  }

  const { error: pErr } = await admin.from("profiles").update({
    name: "탈퇴한 회원", phone: null, email: null, avatar_url: null, marketing_opt_in: false,
    status: "withdrawn", withdrawn_at: now,
  }).eq("id", uid);
  if (pErr) { console.error("profile", pErr); return json({ code: "failed", step: "profile" }, 500); }

  // soft delete: auth.users 행은 남겨(거래 기록의 연결 유지) 로그인만 막는다
  const { error: dErr } = await admin.auth.admin.deleteUser(uid, true);
  if (dErr) { console.error("auth", dErr); return json({ code: "failed", step: "auth" }, 500); }

  return json({ ok: true });
});
