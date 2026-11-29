-- 이야기 게시판 자동 글 (운영자 이름으로, 운영자가 쓴 글임이 보이게)
--   ① 블로그 요약: 매일 한국시간 10:30 — 그날 올라간(예약발행) 블로그 글을 짧은 이야기 글로 (질문으로 끝내 댓글 유도)
--   ② 이번 주 현장 질문: 매주 일요일 한국시간 11:00 — 참여형 질문 글 하나
--   글쓰기는 Edge Function story-auto (Verify JWT 끔). 같은 글은 한 번만 (story_auto_posts)
--   여러 번 실행해도 안전

-- 1) 기록 (중복 방지)
create table if not exists public.story_auto_posts (
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('blog', 'weekly')),
  ref text not null,                    -- blog: blog_drafts.id, weekly: 그 주 일요일 날짜
  post_id bigint references public.story_posts(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (kind, ref)
);
alter table public.story_auto_posts enable row level security;
revoke all on public.story_auto_posts from anon, authenticated;
grant all on public.story_auto_posts to service_role;

-- 2) 서버(service_role)만 운영자 이름으로 글을 넣는 함수 (story_posts_guard 가 작성자를 auth.uid() 로 덮어쓰지 않게)
create or replace function public.story_auto_insert(p_author uuid, p_topic text, p_body text, p_images jsonb default '[]'::jsonb)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not exists (select 1 from app_admins where profile_id = p_author) then raise exception 'author must be an app admin'; end if;
  perform set_config('ps.internal', '1', true);
  insert into story_posts (author_id, topic, body, images, region, status, created_at, updated_at)
  values (p_author, p_topic, p_body, coalesce(p_images, '[]'::jsonb), null, 'active', now(), now())
  returning id into v_id;
  return v_id;
end $$;
revoke execute on function public.story_auto_insert(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.story_auto_insert(uuid, text, text, jsonb) to service_role;

-- 3) cron
select cron.unschedule('story-auto-daily') where exists (select 1 from cron.job where jobname = 'story-auto-daily');
select cron.schedule('story-auto-daily', '30 1 * * *', $$
  select net.http_post(
    url := 'https://rqjfergjfhcrcuvfuhkm.supabase.co/functions/v1/story-auto',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{"daily": true}'::jsonb,
    timeout_milliseconds := 30000
  );
$$);
select cron.unschedule('story-auto-weekly') where exists (select 1 from cron.job where jobname = 'story-auto-weekly');
select cron.schedule('story-auto-weekly', '0 2 * * 0', $$
  select net.http_post(
    url := 'https://rqjfergjfhcrcuvfuhkm.supabase.co/functions/v1/story-auto',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{"weekly": true}'::jsonb,
    timeout_milliseconds := 30000
  );
$$);
