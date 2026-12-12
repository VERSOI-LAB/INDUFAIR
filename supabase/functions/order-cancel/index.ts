// 주문 취소 (전액 환불): 나이스페이먼츠 결제 취소 후 주문을 '취소됨'으로
//   구매자: 판매자가 발송하기 전에만 바로 취소 (발송 뒤에는 request_order_cancel 로 요청)
//   판매자: 결제된 주문은 언제든 취소 가능. 사유 필수 (구매자의 취소·반품 요청에 동의하는 경우는 그 사유를 그대로 씀)
//   가상계좌: 입금 전(waiting)은 구매자가 바로 취소(계좌 발급 취소), 입금 뒤에는 구매자 환불계좌(order_refund_accounts)로 환불
// 필요한 비밀값: NICEPAY_CLIENT_ID, NICEPAY_SECRET_KEY (S 로 시작하는 clientId 는 샌드박스)
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json({ code: "method_not_allowed" }, 405);

  const clientId = Deno.env.get("NICEPAY_CLIENT_ID") || "";
  const secret = Deno.env.get("NICEPAY_SECRET_KEY") || "";
  if (!clientId || !secret) return json({ code: "not_configured" }, 503);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: who } = await admin.auth.getUser(token);
  const user = who?.user;
  if (!user) return json({ code: "login_required" }, 401);

  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json({ code: "bad_request" }, 400); }
  const orderId = typeof b.orderId === "string" ? b.orderId : "";
  let reason = typeof b.reason === "string" ? b.reason.trim().slice(0, 500) : "";
  if (!orderId) return json({ code: "bad_request" }, 400);

  const { data: o } = await admin.from("market_orders")
    .select("id,order_no,buyer_id,seller_id,status,payment_key,payment_method,shipped_at,cancel_request_status,cancel_request_reason,return_status,return_reason")
    .eq("id", orderId).maybeSingle();
  if (!o || (o.buyer_id !== user.id && o.seller_id !== user.id)) return json({ code: "order_not_found" }, 404);
  if (o.status === "canceled") return json({ ok: true, already: true });

  const api = clientId.startsWith("S") ? "https://sandbox-api.nicepay.co.kr" : "https://api.nicepay.co.kr";
  const auth = "Basic " + btoa(clientId + ":" + secret);

  // 가상계좌 입금 전: 구매자만 취소. 발급한 계좌를 없앰 (돈이 들어오지 않았으니 환불 없음)
  if (o.status === "waiting") {
    if (o.buyer_id !== user.id || !o.payment_key) return json({ code: "not_paid" }, 409);
    const r0 = await fetch(api + "/v1/payments/" + encodeURIComponent(o.payment_key) + "/cancel", {
      method: "POST", headers: { Authorization: auth, "Content-Type": "application/json" },
      body: JSON.stringify({ reason: (reason || "입금 전 주문 취소").slice(0, 100), orderId: o.order_no }),
    });
    const p0 = await r0.json().catch(() => ({}));
    if (p0?.resultCode !== "0000" && p0?.status !== "cancelled") {
      console.error("nicepay vbank cancel", r0.status, p0?.resultCode, p0?.resultMsg);
      return json({ code: "cancel_failed", message: p0?.resultMsg || null }, 400);
    }
    await admin.from("market_orders").update({
      status: "canceled", canceled_at: new Date().toISOString(), canceled_by: "buyer", cancel_reason: reason || "입금 전 주문 취소",
    }).eq("id", o.id).eq("status", "waiting");
    return json({ ok: true, by: "buyer" });
  }
  if (o.status !== "paid" || !o.payment_key) return json({ code: "not_paid" }, 409);

  // 이미 판매자에게 정산된 주문은 여기서 취소할 수 없음 (돈이 이미 나감)
  const { data: st } = await admin.from("order_settlements").select("id,status").eq("order_id", o.id).maybeSingle();
  if (st?.status === "paid") return json({ code: "already_settled" }, 409);

  const by = o.seller_id === user.id ? "seller" : "buyer";
  if (by === "buyer" && o.shipped_at) return json({ code: "already_shipped" }, 409); // 발송 뒤에는 판매자 동의가 필요
  // 판매자가 구매자의 취소 요청에 동의하는 경우: 사유를 따로 안 쓰면 구매자의 요청 사유를 남김
  if (by === "seller" && !reason && o.cancel_request_status === "requested") {
    reason = "구매자 요청에 동의: " + (o.cancel_request_reason || "");
  }
  if (by === "seller" && !reason && o.return_status === "requested") {
    reason = "구매자 반품 요청에 동의: " + (o.return_reason || "");
  }
  if (!reason) return json({ code: "reason_required" }, 400);

  // 전액 환불 (payment_key 에 나이스페이먼츠 tid 를 저장해 둠)
  const body: Record<string, string> = { reason: reason.slice(0, 100), orderId: o.order_no };
  // 가상계좌로 입금된 돈은 구매자가 주문할 때 적은 환불계좌로 돌려줌 (영업일 다음 날 17시 기준 처리)
  if (o.payment_method === "vbank") {
    const { data: ra } = await admin.from("order_refund_accounts").select("bank_code,account_no,holder").eq("order_id", o.id).maybeSingle();
    if (!ra) return json({ code: "refund_account_required" }, 409);
    body.refundAccount = ra.account_no; body.refundBankCode = ra.bank_code; body.refundHolder = ra.holder;
  }
  const res = await fetch(api + "/v1/payments/" + encodeURIComponent(o.payment_key) + "/cancel", {
    method: "POST",
    headers: { Authorization: auth, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  const pay = await res.json().catch(() => ({}));
  // 이미 취소된 결제를 다시 취소하면 실패로 오므로, 결제 상태가 cancelled 면 성공으로 봄
  if (pay?.resultCode !== "0000" && pay?.status !== "cancelled") {
    console.error("nicepay cancel", res.status, pay?.resultCode, pay?.resultMsg);
    return json({ code: "cancel_failed", message: pay?.resultMsg || null }, 400);
  }

  const { error } = await admin.from("market_orders").update({
    status: "canceled", canceled_at: new Date().toISOString(), canceled_by: by, cancel_reason: reason,
  }).eq("id", o.id).eq("status", "paid");
  if (error) {
    // 환불은 됐는데 저장이 안 된 경우: 운영자가 tid 로 나이스페이먼츠 관리자에서 확인 후 상태를 맞춤
    console.error("order cancel save", error.message);
    return json({ code: "save_failed" }, 500);
  }
  if (st) await admin.from("order_settlements").update({ status: "canceled" }).eq("id", st.id).neq("status", "paid");
  return json({ ok: true, by });
});
