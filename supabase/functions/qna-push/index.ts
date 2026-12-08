// 상품 문의 알림: 새 문의 → 판매자, 답변 → 문의한 사람
// DB 트리거(on_product_question_push)가 { question_id, kind: 'question' | 'answer' } 로 호출
// 같은 알림은 한 번만 (product_questions.push_q_at / push_a_at). 비밀 문의는 내용을 알림에 넣지 않음
// 비밀값: VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT. 트리거가 JWT 없이 부르므로 'Verify JWT' 를 끈다
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
const cut = (s: string, n: number) => (s.length > n ? s.slice(0, n) + "…" : s);

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ code: "method_not_allowed" }, 405);
  const pub = Deno.env.get("VAPID_PUBLIC_KEY"), priv = Deno.env.get("VAPID_PRIVATE_KEY");
  if (!pub || !priv) return json({ code: "not_configured" }, 503);
  webpush.setVapidDetails(Deno.env.get("VAPID_SUBJECT") || "mailto:admin@pandasanda.com", pub, priv);

  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json({ code: "bad_request" }, 400); }
  const id = Number(b.question_id), kind = b.kind === "answer" ? "answer" : "question";
  if (!Number.isSafeInteger(id) || id <= 0) return json({ code: "bad_request" }, 400);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: q } = await admin.from("product_questions")
    .select("id,product_id,asker_id,seller_id,question,answer,is_secret,created_at,answered_at,hidden").eq("id", id).maybeSingle();
  if (!q || q.hidden) return json({ code: "not_found" }, 404);
  const at = kind === "answer" ? q.answered_at : q.created_at;
  if (!at || Date.now() - new Date(at).getTime() > 5 * 60 * 1000) return json({ code: "too_old" });

  // 한 번만: 아직 안 보낸 경우에만 시각을 찍고 진행
  const col = kind === "answer" ? "push_a_at" : "push_q_at";
  const { data: claimed } = await admin.from("product_questions")
    .update({ [col]: new Date().toISOString() }).eq("id", id).is(col, null).select("id");
  if (!claimed || !claimed.length) return json({ code: "already_sent" });

  const to = kind === "answer" ? q.asker_id : q.seller_id;
  const { data: subs } = await admin.from("push_subscriptions").select("id,endpoint,p256dh,auth").eq("profile_id", to);
  if (!subs || !subs.length) return json({ ok: true, sent: 0 });

  const { data: p } = await admin.from("products").select("title").eq("id", q.product_id).maybeSingle();
  const title = cut(String(p?.title || "내 물건"), 30);
  const text = q.is_secret ? "비밀 문의예요. 눌러서 확인해 주세요" : cut(String((kind === "answer" ? q.answer : q.question) || ""), 120);
  const payload = JSON.stringify({
    title: kind === "answer" ? "문의에 답변이 달렸어요 · " + title : "새 상품 문의 · " + title,
    body: text,
    url: "/product/" + q.product_id + "#qna",
    tag: "qna-" + q.id,
  });

  let sent = 0;
  await Promise.all(subs.map(async (s) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 60 * 60 * 24, urgency: "normal" });
      sent++;
      await admin.from("push_subscriptions").update({ last_used_at: new Date().toISOString() }).eq("id", s.id);
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) await admin.from("push_subscriptions").delete().eq("id", s.id);
      else console.error("push", code, (e as Error).message);
    }
  }));
  return json({ ok: true, sent });
});
