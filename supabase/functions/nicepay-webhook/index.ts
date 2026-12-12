// 나이스페이먼츠 웹훅 (가맹점 관리자 > 웹훅에 이 주소를 등록: .../functions/v1/nicepay-webhook)
//   나이스페이가 결제·가상계좌 발급·입금·취소 때 JSON 을 POST 한다 (로그인 토큰 없음 → verify_jwt 끔).
//   서명 hex(sha256(tid + amount + ediDate + secretKey)) 과 주문·금액을 확인한 뒤에만 처리한다.
//   처리하는 일 (가상계좌):
//     입금(status paid)       → 입금 대기(waiting) 주문을 결제 완료(paid)로
//     기한 만료(expired/failed) → 입금 대기 주문을 실패(failed)로
//     취소(cancelled)          → 입금 대기 주문을 취소(canceled)로 (입금된 주문은 로그만: 관리자 확인)
//   나이스페이는 응답 본문이 "OK" 가 아니면 실패로 보고 다시 보내므로, 처리했거나 처리할 게 없으면 항상 OK (text/html)
// 필요한 비밀값: NICEPAY_SECRET_KEY
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const ok = () => new Response("OK", { status: 200, headers: { "Content-Type": "text/html; charset=utf-8" } });

async function sha256hex(s: string) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return ok();
  const secret = Deno.env.get("NICEPAY_SECRET_KEY") || "";
  if (!secret) return new Response("not configured", { status: 503 });

  let h: Record<string, any>;
  try { h = await req.json(); } catch { return ok(); } // 관리자 'TEST 호출' 등 형식이 다른 요청
  const tid = String(h.tid || ""), orderId = String(h.orderId || ""), ediDate = String(h.ediDate || "");
  const amount = Number(h.amount);
  if (!tid || !orderId || !Number.isFinite(amount)) return ok();

  // 위변조 확인: 맞지 않으면 아무것도 하지 않음
  if (String(h.signature || "") !== await sha256hex(tid + String(h.amount) + ediDate + secret)) {
    console.error("nicepay webhook bad signature", orderId, tid);
    return ok();
  }
  if (h.payMethod !== "vbank") return ok(); // 카드·계좌이체·간편결제는 결제창 승인(nicepay-return)에서 이미 처리

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: o } = await admin.from("market_orders")
    .select("id,status,total_amount,payment_key").eq("order_no", orderId).maybeSingle();
  if (!o || o.payment_key !== tid) { console.error("nicepay webhook order mismatch", orderId, tid); return ok(); }
  if (o.total_amount !== amount) { console.error("nicepay webhook amount mismatch", orderId, amount); return ok(); }

  const status = String(h.status || "");
  let patch: Record<string, unknown> | null = null;
  if (status === "paid" && h.resultCode === "0000") {
    if (o.status === "paid") return ok(); // 같은 웹훅이 다시 옴
    if (o.status === "waiting") {
      patch = { status: "paid", paid_at: h.paidAt && h.paidAt !== "0" ? new Date(h.paidAt).toISOString() : new Date().toISOString() };
    }
  } else if (status === "expired" || status === "failed") {
    if (o.status === "waiting") patch = { status: "failed" };
  } else if (status === "cancelled") {
    if (o.status === "waiting") patch = { status: "canceled", canceled_at: new Date().toISOString(), cancel_reason: "가상계좌 발급 취소" };
    else if (o.status === "paid") console.error("nicepay webhook: paid vbank order cancelled outside the app", orderId, tid);
  }
  if (!patch) return ok();

  const { error } = await admin.from("market_orders").update(patch).eq("id", o.id).eq("status", o.status);
  if (error) {
    // 저장 실패 → 200 이 아닌 응답으로 나이스페이가 다시 보내게 함
    console.error("nicepay webhook save", orderId, error.message);
    return new Response("save failed", { status: 500 });
  }
  return ok();
});
