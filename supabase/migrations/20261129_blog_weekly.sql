-- 블로그 글: 매주 일요일 한국시간 21:00 (UTC 12:00) 에 다음 주 월·수·금 글을 한꺼번에 만들어 둠
--   멈춘 글 이어 가기는 매일 한국시간 21:30 따로 (새 글은 만들지 않음). 여러 번 실행해도 안전
select cron.unschedule('blog-draft') where exists (select 1 from cron.job where jobname = 'blog-draft');
select cron.schedule('blog-draft', '0 12 * * 0', $$
  select net.http_post(
    url := 'https://rqjfergjfhcrcuvfuhkm.supabase.co/functions/v1/blog-draft',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{"run": true}'::jsonb,
    timeout_milliseconds := 30000
  );
$$);
select cron.unschedule('blog-draft-sweep') where exists (select 1 from cron.job where jobname = 'blog-draft-sweep');
select cron.schedule('blog-draft-sweep', '30 12 * * *', $$
  select net.http_post(
    url := 'https://rqjfergjfhcrcuvfuhkm.supabase.co/functions/v1/blog-draft',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := '{"sweep": true}'::jsonb,
    timeout_milliseconds := 30000
  );
$$);
