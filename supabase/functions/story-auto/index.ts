// 이야기 게시판 자동 글 (Verify JWT 끔). 표·cron: supabase/migrations/20261129_story_auto.sql
//   { daily: true }    cron 매일 10:30(한국): 오늘 발행일인 블로그 글(준비됨·발행함)을 짧은 이야기 글로 (질문으로 끝냄)
//   { weekly: true }   cron 일요일 11:00(한국): "이번 주 현장 질문" 참여형 글 하나
//   { ..., dry_run: true }  운영자만: 올리지 않고 만들 글만 돌려줌
//   운영자 = Authorization: Bearer <로그인한 운영자(app_admins)의 토큰> 또는 <service_role 키>
//   글쓴이는 운영자 계정(app_admins 첫 번째)이고, 본문 첫 줄에 [판다산다 블로그] / [이번 주 현장 질문] 을 붙여 운영자 글임을 밝힘
//   이야기 자동 검토 규칙(링크 2개 이상이면 숨김)에 걸리지 않게 링크는 1개만
// 비밀값: ANTHROPIC_API_KEY
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, SupabaseClient } from "npm:@supabase/supabase-js@2";
import Anthropic from "npm:@anthropic-ai/sdk";

const SITE = "https://www.pandasanda.com";
const MODEL = "claude-opus-5-5";
// deno-lint-ignore no-explicit-any
type Row = Record<string, any>;
const env = (k: string) => Deno.env.get(k) || "";
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
const kstDate = (d = 0) => new Date(Date.now() + 9 * 3600_000 + d * 86400_000).toISOString().slice(0, 10);
const clip = (s: unknown, n: number) => { const t = String(s ?? "").replace(/\s+/g, " ").trim(); return t.length > n ? t.slice(0, n) + "…" : t; };
const FORMAL = /(습니다|습니까|입니다|합니다|됩니다|십시오)[.!?]?(?=\s|$|["'”’)])/g;

// 글 종류 → 이야기 주제 · 안내 링크 (블로그 글 끝 링크와 같은 화면)
const PILLAR: Record<string, { topic: string; path: string; label: string }> = {
  support: { topic: "tip", path: "/diagnose", label: "우리 회사 맞춤 지원사업 30초 진단" },
  buying: { topic: "tip", path: "/rfq/new", label: "찾는 장비, 구해요에 올리고 견적 받기" },
  maintenance: { topic: "tip", path: "/rfq/new", label: "수리·부품 견적, 구해요에 올리기" },
  disposal: { topic: "tip", path: "/liquidation", label: "공장 설비 한 번에 정리하기 (매입 제안 비교)" },
  safety: { topic: "tip", path: "/support", label: "안전·설비 지원사업 보기" },
  qna: { topic: "question", path: "/community", label: "이야기 게시판 둘러보기" },
};
// 이야기 자동 검토는 'https://'·'www.'·'.com' 을 각각 링크로 세서 2개 이상이면 숨기므로, 주소는 pandasanda.com/... 꼴로 (게시판 화면이 눌리는 링크로 바꿔 줌)
const utm = (path: string, campaign: string) => SITE.replace(/^https:\/\/www\./, "") + path + (path.includes("?") ? "&" : "?") + "utm_source=story&utm_medium=community&utm_campaign=" + campaign;

const SCHEMA = { type: "object", additionalProperties: false, required: ["body"], properties: { body: { type: "string" } } };
const RULES = `판다산다(공구·기계 같은 산업용품 신품·중고 거래 앱)의 이야기 게시판(당근 동네생활 같은 곳)에 운영팀이 올릴 글을 써요. 읽는 사람은 공장·제조업 사장님과 현장 사람들이에요.
- 모든 문장은 친근한 "~해요"체. "~습니다·~입니다·~합니다" 같은 합쇼체는 한 번도 쓰지 마요.
- 첫 줄은 궁금해서 누르고 싶은 한 줄 제목 (40자 이하). 그다음 줄부터 본문.
- 모바일에서 읽기 쉽게 짧은 문단, 줄바꿈을 넉넉히. 목록은 "· " 로 시작.
- 링크·주소·전화번호·이메일은 쓰지 마요 (링크는 따로 붙여요). 해시태그도 쓰지 마요.
- 마지막 줄은 댓글을 달고 싶게 만드는 구체적인 질문 하나로 끝내요.
- 자료에 없는 숫자·사실은 지어내지 마요.`;

async function ask(system: string, user: string) {
  const client = new Anthropic({ apiKey: env("ANTHROPIC_API_KEY"), maxRetries: 1, timeout: 120_000 });
  // deno-lint-ignore no-explicit-any
  const res: any = await client.beta.messages.create({
    model: MODEL, max_tokens: 8000, betas: ["server-side-fallback-2026-07-01"], fallbacks: "default", // 거절하면 서버가 다른 모델로 다시 시도
    output_config: { effort: "low", format: { type: "json_schema", schema: SCHEMA } },
    system, messages: [{ role: "user", content: user }],
  // deno-lint-ignore no-explicit-any
  } as any);
  if (res.stop_reason === "refusal") throw new Error("AI 가 글쓰기를 거절했어요");
  // deno-lint-ignore no-explicit-any
  const text = (res.content as any[]).filter((b) => b.type === "text").map((b) => b.text).join("");
  return String(JSON.parse(text).body || "").replace(/https?:\/\/\S+/g, "").trim();
}

// 해요체·길이 검사, 어기면 한 번 다시 씀
async function writeChecked(user: string) {
  let body = await ask(RULES, user);
  const bad = () => (body.match(FORMAL) || []).length > 0 || body.length < 150 || body.length > 1800;
  if (bad()) body = await ask(RULES, user + `\n\n<고칠 점>합쇼체를 모두 "~해요"체로 바꾸고, 150~1,200자로 맞춰 주세요.</고칠 점>\n<이전 글>\n${body}\n</이전 글>`);
  if (bad()) throw new Error("글 규칙(해요체·길이)을 맞추지 못했어요");
  return body;
}

async function adminAuthor(admin: SupabaseClient) {
  const { data } = await admin.from("app_admins").select("profile_id").limit(1);
  return data?.[0]?.profile_id as string | undefined;
}

// 블로그 글 하나 → 이야기 글
function blogMaterial(d: Row) {
  const title = d.titles?.[d.title_pick || 0]?.text || d.topic;
  const keys: string[] = [];
  const lines: string[] = [];
  for (const b of d.blocks || []) {
    if (b.type === "image") continue;
    for (const t of [b.text, ...(b.items || [])]) {
      if (!t) continue;
      const plain = String(t).replace(/\[([^\]]+)\]\([^)]+\)/g, "$1");
      for (const m of plain.matchAll(/\*\*([^*\n]+?)\*\*/g)) keys.push(m[1]);
      lines.push((b.type === "heading" ? "## " : "") + plain.replace(/\*\*/g, ""));
    }
  }
  return { title, text: `제목: ${title}\n첫 줄: ${d.hook}\n핵심 문장:\n${keys.map((k) => "- " + k).join("\n")}\n\n본문:\n${lines.join("\n").slice(0, 6000)}` };
}

async function daily(admin: SupabaseClient, dry: boolean) {
  const today = kstDate();
  const { data: drafts } = await admin.from("blog_drafts").select("*").eq("slot_date", today).in("status", ["ready", "published"]);
  const out: Row[] = [];
  for (const d of drafts || []) {
    const { data: done } = await admin.from("story_auto_posts").select("id").eq("kind", "blog").eq("ref", String(d.id)).maybeSingle();
    if (done) { out.push({ draft: d.id, skipped: "already" }); continue; }
    const p = PILLAR[d.pillar] || PILLAR.support;
    const m = blogMaterial(d);
    const body = await writeChecked(`아래 블로그 글을 이야기 게시판용 짧은 글(300~800자)로 다시 써 주세요. 블로그 글의 핵심 답은 그대로 담고, 끝은 현장 경험을 묻는 질문으로 마무리해요.\n\n<블로그 글>\n${m.text}\n</블로그 글>`);
    const link = d.naver_url ? `\n\n📖 자세한 내용은 판다산다 블로그에서 볼 수 있어요\n${String(d.naver_url).replace(/^https?:\/\//, "")}` : `\n\n👉 ${p.label}\n${utm(p.path, "blog_" + d.slot_date + "_" + d.pillar)}`;
    const text = (`[판다산다 블로그] ` + body + link + `\n\n— 판다산다 운영팀이 블로그 글을 짧게 정리했어요`).slice(0, 2900);
    const images = (d.images || []).slice(0, 1).map((i: Row) => i.url);
    if (dry) { out.push({ draft: d.id, topic: p.topic, body: text, images }); continue; }
    const author = await adminAuthor(admin);
    if (!author) throw new Error("운영자 계정이 없어요");
    const { data: id, error } = await admin.rpc("story_auto_insert", { p_author: author, p_topic: p.topic, p_body: text, p_images: images });
    if (error) throw new Error("이야기 글 저장 실패: " + error.message);
    await admin.from("story_auto_posts").insert({ kind: "blog", ref: String(d.id), post_id: id });
    out.push({ draft: d.id, post_id: id });
  }
  return { date: today, results: out };
}

async function weekly(admin: SupabaseClient, dry: boolean) {
  const week = kstDate(-new Date(Date.now() + 9 * 3600_000).getUTCDay()); // 이번 주 일요일
  const { data: done } = await admin.from("story_auto_posts").select("id").eq("kind", "weekly").eq("ref", week).maybeSingle();
  if (done && !dry) return { week, skipped: "already" };
  const author = await adminAuthor(admin);
  const { data: prev } = await admin.from("story_posts").select("body").eq("topic", "question").eq("author_id", author || "").order("created_at", { ascending: false }).limit(20);
  const { data: next } = await admin.from("blog_drafts").select("slot_date,pillar,topic").gt("slot_date", kstDate()).lte("slot_date", kstDate(7)).order("slot_date");
  const month = Number(kstDate().slice(5, 7));
  const body = await writeChecked(`이번 주 이야기 게시판에 올릴 "이번 주 현장 질문" 글을 하나 써 주세요 (200~600자).
- 공장·제조 현장 사람이라면 누구나 한마디 하고 싶은, 경험을 묻는 질문 하나 (예: 겨울철 장비 관리 요령, 중고 장비 살 때 꼭 보는 곳, 단골 수리 업체 찾는 법, 지원사업 서류 팁).
- 지금은 ${month}월이에요. 계절에 맞으면 좋아요.
- 질문 배경을 2~3문장으로 쓰고, 답하기 쉽게 예시 답 1~2개를 보여 준 뒤 "댓글로 알려 주세요"로 끝내요. 정답을 정해 주지 마요.
- 다음 주 판다산다 블로그 주제(참고만, 겹쳐도 되고 안 겹쳐도 돼요): ${(next || []).map((r) => r.topic).join(" / ") || "없음"}
- 이미 올린 질문과 겹치지 않게:\n${(prev || []).map((r) => "- " + clip(r.body, 60)).join("\n") || "- 없음"}`);
  const text = (`[이번 주 현장 질문] ` + body + `\n\n— 판다산다 운영팀이 매주 하나씩 여쭤봐요. 좋은 답은 블로그 글에도 소개할게요`).slice(0, 2900);
  if (dry) return { week, topic: "question", body: text };
  if (!author) throw new Error("운영자 계정이 없어요");
  const { data: id, error } = await admin.rpc("story_auto_insert", { p_author: author, p_topic: "question", p_body: text, p_images: [] });
  if (error) throw new Error("이야기 글 저장 실패: " + error.message);
  await admin.from("story_auto_posts").insert({ kind: "weekly", ref: week, post_id: id });
  return { week, post_id: id };
}

async function isOperator(admin: SupabaseClient, req: Request) {
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) return false;
  if (token === env("SUPABASE_SERVICE_ROLE_KEY")) return true;
  const { data } = await admin.auth.getUser(token);
  if (!data?.user) return false;
  const { data: row } = await admin.from("app_admins").select("profile_id").eq("profile_id", data.user.id).maybeSingle();
  return !!row;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ code: "method_not_allowed" }, 405);
  let b: Row = {};
  try { b = await req.json(); } catch { /* 빈 본문 */ }
  if (!env("ANTHROPIC_API_KEY")) return json({ code: "no_anthropic_key" }, 500);
  const admin = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
  const dry = b.dry_run === true;
  if (dry && !(await isOperator(admin, req))) return json({ code: "forbidden" }, 403);
  const run = b.daily === true ? () => daily(admin, dry) : b.weekly === true ? () => weekly(admin, dry) : null;
  if (!run) return json({ code: "bad_request" }, 400);
  const job = run().then((r) => ({ ok: true, ...r }), (e) => { console.error("story-auto", (e as Error).message); return { ok: false, error: clip((e as Error).message, 400) }; });
  // cron 은 30초만 기다리므로, 실제로 올릴 때는 바로 답하고 뒤에서 마저 씀 (dry_run 은 결과를 돌려줘야 하니 기다림)
  // deno-lint-ignore no-explicit-any
  const rt = (globalThis as any).EdgeRuntime;
  if (!dry && rt?.waitUntil) { rt.waitUntil(job); return json({ ok: true, accepted: true }, 202); }
  const r = await job;
  return json(r, r.ok ? 200 : 500);
});
