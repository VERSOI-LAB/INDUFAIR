// 나이스페이먼츠 결제창(Server 승인) returnUrl
//   결제창에서 인증이 끝나면 브라우저가 이 주소로 form POST 를 보낸다 (로그인 토큰 없음 → verify_jwt 끔).
//   주문·금액·서명을 확인한 뒤 승인 API 를 부르고, 결과 화면(/pay-success 또는 /pay-fail)으로 돌려보낸다.
//   가상계좌는 승인 때 계좌만 발급되므로 주문을 '입금 대기'(waiting)로 두고, 입금은 nicepay-webhook 이 처리한다.
//   개인(비사업자) 판매자의 물건은 가상계좌로만 결제한다 (다른 결제수단이면 승인하지 않음).
//   설비 처분 매입 거래(rfq_deal_id)도 같은 규칙이다.
// 필요한 비밀값: NICEPAY_CLIENT_ID, NICEPAY_SECRET_KEY (나이스페이먼츠 가맹점 관리자 > 개발정보)
//   clientId 가 S 로 시작하면 샌드박스(sandbox-api), 아니면 운영(api) 서버로 승인한다.
// 선택: SITE_URL (기본 https://www.pandasanda.com)
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const SITE = (Deno.env.get("SITE_URL") || "https://www.pandasanda.com").replace(/\/+$/, "");

async function sha256hex(s: string) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

// mallReserved 에는 결제 전 화면으로 돌아갈 정보만 담는다: "seller=<id>", "pid=<id>" 또는 "deal=<id>"
function backQuery(mallReserved: string) {
  const m = /^(seller|pid|deal)=([0-9a-f-]{36})$/i.exec(mallReserved || "");
  return m ? "&" + m[1] + "=" + encodeURIComponent(m[2]) : "";
}

function go(path: string) {
  return new Response(null, { status: 303, headers: { Location: SITE + path } });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return go("/");

  let f: FormData;
  try { f = await req.formData(); } catch { return go("/pay-fail?code=BAD_REQUEST"); }
  const v = (k: string) => String(f.get(k) ?? "");
  const authResultCode = v("authResultCode");
  const authResultMsg = v("authResultMsg");
  const tid = v("tid");
  const orderId = v("orderId");
  const amount = Number(v("amount"));
  const authToken = v("authToken");
  const signature = v("signature");
  const back = backQuery(v("mallReserved"));
  const fail = (code: string, message?: string) =>
    go("/pay-fail?code=" + encodeURIComponent(code) + (message ? "&message=" + encodeURIComponent(message) : "") + back);

  // 인증 실패·사용자 취소: 승인하지 않음 (돈이 빠져나가지 않음)
  if (authResultCode !== "0000") {
    const canceled = /취소/.test(authResultMsg);
    return fail(canceled ? "USER_CANCEL" : "AUTH_" + (authResultCode || "FAIL"), canceled ? undefined : authResultMsg || undefined);
  }

  const clientId = Deno.env.get("NICEPAY_CLIENT_ID") || "";
  const secret = Deno.env.get("NICEPAY_SECRET_KEY") || "";
  if (!clientId || !secret) return fail("NOT_CONFIGURED", "결제 설정이 아직 끝나지 않았어요");
  if (v("clientId") !== clientId || !tid || !orderId || !Number.isFinite(amount)) return fail("BAD_REQUEST");

  // 결제창이 보낸 값이 위변조되지 않았는지: hex(sha256(authToken + clientId + amount + secretKey))
  if (signature !== await sha256hex(authToken + clientId + v("amount") + secret)) return fail("BAD_SIGNATURE");

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: order } = await admin.from("market_orders")
    .select("id,seller_id,total_amount,status,seller_business").eq("order_no", orderId).maybeSingle();
  if (!order) return fail("ORDER_NOT_FOUND");
  if (order.status === "paid" || order.status === "waiting") return go("/pay-success?orderId=" + encodeURIComponent(orderId) + back);
  if (order.status !== "pending") return fail("ORDER_CLOSED", "이미 끝난 주문이에요");
  // 주문 금액과 다르면 승인하지 않음 (금액 위변조 방지)
  if (order.total_amount !== amount) return fail("AMOUNT_MISMATCH");
  // 안전결제는 승인된 사업자 판매자만 (주문 뒤 승인이 풀렸으면 결제하지 않음)
  const { data: payable, error: payErr } = await admin.rpc("pay_seller_ok", { p_seller: order.seller_id });
  if (payErr || payable !== true) {
    await admin.from("market_orders").update({ status: "failed" }).eq("id", order.id).eq("status", "pending");
    return fail("seller_not_payable", "지금은 안전결제를 할 수 없는 판매자예요. 돈은 빠져나가지 않았어요");
  }

  // 개인 판매자 물건은 가상계좌만: tid 의 11~12번째 자리가 결제수단 (01 카드, 02 계좌이체, 03 가상계좌 …)
  let individual = order.seller_business === false;
  if (order.seller_business == null) {
    const { data: biz } = await admin.rpc("seller_is_business", { p_seller: order.seller_id });
    individual = biz !== true;
  }
  if (individual && tid.slice(10, 12) !== "03") {
    await admin.from("market_orders").update({ status: "failed" }).eq("id", order.id).eq("status", "pending");
    return fail("VBANK_ONLY", "개인 판매자의 물건은 가상계좌로만 결제할 수 있어요. 돈은 빠져나가지 않았어요");
  }

  const api = clientId.startsWith("S") ? "https://sandbox-api.nicepay.co.kr" : "https://api.nicepay.co.kr";
  const auth = "Basic " + btoa(clientId + ":" + secret);
  let pay: Record<string, any> = {};
  try {
    const res = await fetch(api + "/v1/payments/" + encodeURIComponent(tid), {
      method: "POST",
      headers: { Authorization: auth, "Content-Type": "application/json" },
      body: JSON.stringify({ amount }),
      signal: AbortSignal.timeout(25000),
    });
    pay = await res.json().catch(() => ({}));
  } catch (e) {
    // 응답을 못 받음 → 승인됐을 수도 있으니 망취소 (1시간 안)
    console.error("nicepay approve timeout", orderId, e);
    await fetch(api + "/v1/payments/netcancel", {
      method: "POST",
      headers: { Authorization: auth, "Content-Type": "application/json" },
      body: JSON.stringify({ orderId }),
    }).catch((e2) => console.error("nicepay netcancel", orderId, e2));
    await admin.from("market_orders").update({ status: "failed" }).eq("id", order.id).eq("status", "pending");
    return fail("APPROVE_TIMEOUT", "결제 확인이 늦어져 취소했어요. 다시 시도해 주세요");
  }

  // 가상계좌: 승인하면 계좌만 발급되고(status ready) 돈은 나중에 들어옴 → '입금 대기'로 두고 웹훅(nicepay-webhook)이 입금을 처리
  if (pay.resultCode === "0000" && pay.status === "ready" && pay.payMethod === "vbank" && pay.vbank &&
      Number(pay.amount) === amount && pay.orderId === orderId) {
    const vb = pay.vbank;
    const { error } = await admin.from("market_orders").update({
      status: "waiting", payment_key: tid, payment_method: "vbank",
      vbank_code: String(vb.vbankCode || ""), vbank_name: String(vb.vbankName || ""), vbank_number: String(vb.vbankNumber || ""),
      vbank_holder: String(vb.vbankHolder || ""), vbank_due: vb.vbankExpDate ? new Date(vb.vbankExpDate).toISOString() : null,
    }).eq("id", order.id).eq("status", "pending");
    if (error) console.error("nicepay vbank save", orderId, tid, error.message);
    return go("/pay-success?orderId=" + encodeURIComponent(orderId) + back);
  }

  // 혹시 개인 판매자 물건이 가상계좌가 아닌 결제수단으로 승인됐으면 바로 취소
  if (individual && pay.resultCode === "0000" && pay.status === "paid") {
    console.error("nicepay individual non-vbank", orderId, tid, pay.payMethod);
    await fetch(api + "/v1/payments/" + encodeURIComponent(tid) + "/cancel", {
      method: "POST",
      headers: { Authorization: auth, "Content-Type": "application/json" },
      body: JSON.stringify({ reason: "개인 판매자 물건은 가상계좌로만 결제", orderId }),
    }).catch((e) => console.error("nicepay cancel", orderId, e));
    await admin.from("market_orders").update({ status: "failed" }).eq("id", order.id).eq("status", "pending");
    return fail("VBANK_ONLY", "개인 판매자의 물건은 가상계좌로만 결제할 수 있어요. 결제는 바로 취소했어요");
  }

  if (pay.resultCode !== "0000" || pay.status !== "paid" || Number(pay.amount) !== amount || pay.orderId !== orderId) {
    console.error("nicepay approve", orderId, pay.resultCode, pay.resultMsg, pay.status);
    await admin.from("market_orders").update({ status: "failed" }).eq("id", order.id).eq("status", "pending");
    return fail("APPROVE_FAILED", pay.resultMsg || undefined);
  }

  const { error } = await admin.from("market_orders").update({
    status: "paid", payment_key: tid, payment_method: pay.payMethod || null, paid_at: pay.paidAt ? new Date(pay.paidAt).toISOString() : new Date().toISOString(),
  }).eq("id", order.id);
  if (error) console.error("nicepay save", orderId, tid, error.message); // 승인은 됨: tid 로 관리자에서 확인
  // 물건 상태는 바꾸지 않음 (판매자가 판매관리에서 직접 바꿈)
  return go("/pay-success?orderId=" + encodeURIComponent(orderId) + back);
});
