// 사업자 구독 카드 정기결제 (토스페이먼츠 자동결제, 월 33,000원)
//   subscribe: 카드 등록(authKey) → 자동결제 키 발급 → 무료 기간·구독이 남았으면 그 끝에 첫 결제, 없으면 바로 결제   (로그인 필요)
//   cancel:    해지. 남은 기간은 그대로 이용, 다음 청구 없음                                                  (로그인 필요)
//   refund:    카드 결제 취소 + 기간 되돌리기                                                             (운영자)
//   cron:      청구일이 된 구독 결제 (pg_cron 1시간마다). 실패하면 하루 뒤 다시, 3번 실패하면 종료
// 비밀값: TOSS_SECRET_KEY (자동결제 계약이 된 상점의 API 개별 연동 시크릿 키, test_sk_... 또는 live_sk_...)
//   화면의 클라이언트 키(billing_settings.toss_client_key)와 짝이 맞아야 함. test 키면 카드 등록만 되고 청구하지 않음
// 배포: verify_jwt 끔 (cron 은 로그인 없이 호출. 청구일이 된 것만, 같은 회차는 한 번만 결제됨). 로그인은 여기서 직접 확인
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, SupabaseClient } from "npm:@supabase/supabase-js@2";

const ORDER_NAME = "판다산다 사업자 구독 (1개월)";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

type Sub = { profile_id: string; customer_key: string; billing_key: string; amount: number; next_charge_at: string; fail_count: number };

// status 0 = 연결이 끊겨 결과를 모름
async function toss(secret: string, method: string, path: string, body?: unknown, idem?: string) {
  try {
    const res = await fetch("https://api.tosspayments.com" + path, {
      method,
      headers: {
        Authorization: "Basic " + btoa(secret + ":"), "Content-Type": "application/json",
        ...(idem ? { "Idempotency-Key": idem } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(65_000),
    });
    return { ok: res.ok, status: res.status, data: await res.json().catch(() => ({})) };
  } catch (e) {
    console.error("toss", path.split("/").slice(0, 3).join("/"), String(e));
    return { ok: false, status: 0, data: {} as Record<string, unknown> };
  }
}

// 한 달치 결제. 주문번호가 회차마다 정해져 있어 다시 불려도 두 번 결제되지 않음
async function charge(admin: SupabaseClient, secret: string, s: Sub, final = false) {
  const orderId = `sub_${s.profile_id.replace(/-/g, "")}_${Math.floor(Date.parse(s.next_charge_at) / 1000)}_${s.fail_count}`;
  let r = await toss(secret, "POST", "/v1/billing/" + encodeURIComponent(s.billing_key),
    { customerKey: s.customer_key, amount: s.amount, orderId, orderName: ORDER_NAME }, orderId);
  // 결과를 모르거나 이미 처리된 주문이면 실제로 결제됐는지 조회
  if (!r.ok) {
    const q = await toss(secret, "GET", "/v1/payments/orders/" + orderId);
    if (q.ok && q.data?.status === "DONE") r = q;
    // 결과를 알 수 없으면(끊김·토스 오류·처리 중) 실패로 세지 않고 다음 시간에 같은 주문번호로 다시
    else if (r.status === 0 || r.status === 409 || r.status === 429 || r.status >= 500 || q.status !== 404) return { state: "unknown" as const };
  }
  if (r.ok && r.data?.status === "DONE" && Number(r.data?.totalAmount) === s.amount) {
    const { data, error } = await admin.rpc("record_card_charge", {
      p_profile: s.profile_id, p_payment_key: r.data.paymentKey, p_amount: s.amount, p_receipt: r.data?.receipt?.url || null,
    });
    if (error) { console.error("record", error.message); return { state: "unknown" as const }; }
    return { state: "paid" as const, until: data?.until as string };
  }
  const message = String(r.data?.message || "결제 실패");
  const { error } = await admin.rpc("fail_card_charge", { p_profile: s.profile_id, p_message: message, p_final: final });
  if (error) console.error("fail", error.message);
  return { state: "failed" as const, message };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ code: "method_not_allowed" }, 405);
  const secret = Deno.env.get("TOSS_SECRET_KEY") || "";
  const usable = /^(test|live)_sk_/.test(secret);
  const test = !secret.startsWith("live_");
  const url = Deno.env.get("SUPABASE_URL")!;
  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json({ code: "bad_request" }, 400); }

  if (b.action === "cron") {
    if (!usable) return json({ code: "not_configured" }, 503);
    const { data, error } = await admin.rpc("due_card_subscriptions", { p_test: test });
    if (error) { console.error("due", error.message); return json({ code: "db_error" }, 500); }
    const n = { paid: 0, failed: 0, unknown: 0 };
    await Promise.all(((data || []) as Sub[]).map(async (s) => { n[(await charge(admin, secret, s)).state]++; }));
    return json({ ok: true, ...n });
  }

  const auth = req.headers.get("Authorization") || "";
  const { data: who } = await admin.auth.getUser(auth.replace(/^Bearer\s+/i, ""));
  const user = who?.user;
  if (!user) return json({ code: "login_required" }, 401);

  if (b.action === "cancel") {
    const { data: sub } = await admin.from("seller_subscriptions").select("status,billing_key").eq("profile_id", user.id).maybeSingle();
    if (!sub || !["active", "past_due"].includes(sub.status)) return json({ ok: true, already: true });
    const now = new Date().toISOString();
    const { error } = await admin.from("seller_subscriptions")
      .update({ status: "canceled", next_charge_at: null, billing_key: "", canceled_at: now, updated_at: now }).eq("profile_id", user.id);
    if (error) { console.error("cancel", error.message); return json({ code: "db_error" }); }
    await admin.rpc("refresh_seller_products", { p_uid: user.id });
    if (usable && sub.billing_key) await toss(secret, "DELETE", "/v1/billing/" + encodeURIComponent(sub.billing_key));
    return json({ ok: true });
  }

  if (!usable) return json({ code: "not_configured" });

  if (b.action === "subscribe") {
    const authKey = typeof b.authKey === "string" ? b.authKey : "";
    // customerKey 는 로그인한 사람의 것이어야 함 (남의 카드 등록 결과를 끼워 넣지 못하게)
    if (!authKey || b.customerKey !== user.id) return json({ code: "bad_request" });
    const { data: ver } = await admin.from("business_verifications").select("profile_id").eq("profile_id", user.id).maybeSingle();
    if (!ver) return json({ code: "need_verify" });
    const issued = await toss(secret, "POST", "/v1/billing/authorizations/issue", { authKey, customerKey: user.id });
    if (!issued.ok || !issued.data?.billingKey) {
      console.error("issue", issued.data?.code);
      return json({ code: "card_failed", message: issued.data?.message || null });
    }
    const no = String(issued.data?.cardNumber || issued.data?.card?.number || "");
    const label = [issued.data?.cardCompany, no.slice(-4)].filter(Boolean).join(" ") || null;
    const { data: saved, error } = await admin.rpc("save_card_subscription", {
      p_profile: user.id, p_customer_key: user.id, p_billing_key: issued.data.billingKey, p_card: label, p_test: test,
    });
    if (error || saved?.error) { console.error("save", error?.message); return json({ code: saved?.error || "db_error" }); }
    if (!saved.charge_now) return json({ ok: true, next: saved.next, test });
    const { data: due } = await admin.rpc("due_card_subscriptions", { p_test: test, p_profile: user.id });
    const s = (due || [])[0] as Sub | undefined;
    if (!s) return json({ ok: true, next: saved.next });
    const r = await charge(admin, secret, s, true);
    if (r.state === "failed") return json({ code: "charge_failed", message: r.message });
    return json({ ok: true, charged: r.state === "paid", pending: r.state === "unknown", until: r.state === "paid" ? r.until : null });
  }

  if (b.action === "refund") {
    const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: auth } } });
    const { data: isAdmin } = await asUser.rpc("is_app_admin");
    if (isAdmin !== true) return json({ code: "forbidden" }, 403);
    const supply = Number(b.supply);
    const { data: o } = await admin.from("billing_orders").select("id,status,pay_method,payment_key,supply_amount").eq("id", String(b.orderId)).maybeSingle();
    if (!o || o.status !== "paid" || o.pay_method !== "card") return json({ code: "not_paid" });
    if (!Number.isInteger(supply) || supply <= 0 || supply > o.supply_amount) return json({ code: "bad_amount" });
    const c = await toss(secret, "POST", `/v1/payments/${encodeURIComponent(o.payment_key)}/cancel`,
      { cancelReason: "사업자 구독 환불", cancelAmount: supply + Math.floor(supply / 10) }, `refund_${o.id}`);
    if (!c.ok) return json({ code: "toss_failed", message: c.data?.message || null });
    const { data: done, error } = await asUser.rpc("admin_refund_order", { p_order: o.id, p_supply: supply });
    if (error || done !== "ok") { console.error("refund record", error?.message, done); return json({ code: "record_failed" }); }
    return json({ ok: true });
  }

  return json({ code: "bad_request" }, 400);
});
