-- 탈퇴한 회원의 신원 정보를 따로 보관 (사기·분쟁 대응). 개인정보처리방침 3번 '보유 기간'과 같아야 함
--   결제한 기록이 있음 → 5년 / 신고와 관련됨, 또는 물건·채팅·견적·후기 등 거래 활동이 있음 → 3년 / 아무 활동도 없음 → 보관하지 않음
--   마지막 접속 IP 는 3개월 뒤 지움. 기간이 지나면 cron 이 자동으로 지움
--   사이트에서는 아무도 못 읽음(운영자도). Supabase 대시보드의 Table Editor 에서만 볼 수 있음
create table if not exists public.withdrawn_members (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  reason text not null check (reason in ('payment', 'report', 'trade')),
  name text, email text, phone text,
  logins jsonb,          -- 로그인 방법과 카카오·구글 회원 식별값
  business jsonb,        -- 사업자 인증 정보
  payout_account jsonb,  -- 정산 계좌 (예전 안전결제)
  last_ip text, last_seen_at timestamptz,
  joined_at timestamptz,
  withdrawn_at timestamptz not null default now(),
  delete_after timestamptz not null
);
comment on table public.withdrawn_members is '탈퇴 회원 신원 정보 분리 보관. 사기·분쟁 확인과 수사기관 요청에만 사용. delete_after 가 지나면 자동 삭제';
alter table public.withdrawn_members enable row level security;
revoke all on public.withdrawn_members from public, anon, authenticated, service_role;

-- 탈퇴(delete-account)가 정보를 지우기 바로 전에 부름. 중간에 실패해 다시 불러도 먼저 보관한 값을 빈 값으로 덮지 않음
create or replace function public.archive_withdrawn_member(p_uid uuid)
returns text language plpgsql security definer set search_path = public as $$
declare why text; s record;
begin
  why := case
    when exists (select 1 from billing_orders where profile_id = p_uid and paid_at is not null)
      or exists (select 1 from market_orders where p_uid in (buyer_id, seller_id) and paid_at is not null)
      or exists (select 1 from biz_sub_payments where owner_id = p_uid and status = 'paid') then 'payment'
    when exists (select 1 from user_reports where p_uid in (target_id, reporter_id)) then 'report'
    -- 거래 활동만으로 보관하는 것은 방침 시행일(2026-12-31)부터
    when now() >= timestamptz '2026-12-31 00:00+09' and (
         exists (select 1 from products where seller_profile_id = p_uid)
      or exists (select 1 from chats where p_uid in (buyer_id, seller_id))
      or exists (select 1 from rfq_requests where buyer_id = p_uid)
      or exists (select 1 from rfq_quotes where seller_id = p_uid)
      or exists (select 1 from businesses where owner_id = p_uid)
      or exists (select 1 from trade_reviews where p_uid in (reviewer_id, reviewee_id))) then 'trade'
  end;
  if why is null then return 'none'; end if;
  select host(ip) as ip, coalesce(refreshed_at at time zone 'UTC', updated_at, created_at) as seen into s
    from auth.sessions where user_id = p_uid and ip is not null order by 2 desc limit 1;
  insert into withdrawn_members as w (profile_id, reason, name, email, phone, logins, business, payout_account, last_ip, last_seen_at, joined_at, delete_after)
  select p.id, why, p.name, coalesce(p.email, u.email), p.phone,
    (select jsonb_agg(jsonb_build_object('provider', i.provider, 'id', i.provider_id)) from auth.identities i where i.user_id = p.id),
    (select jsonb_build_object('company_name', b.company_name, 'ceo_name', b.ceo_name, 'biz_reg_no', b.biz_reg_no, 'address', b.address)
       from business_verifications b where b.profile_id = p.id),
    (select jsonb_build_object('bank_name', a.bank_name, 'account_no', a.account_no, 'holder_name', a.holder_name)
       from seller_payout_accounts a where a.profile_id = p.id),
    s.ip, s.seen, p.created_at,
    now() + case when why = 'payment' then interval '5 years' else interval '3 years' end
  from profiles p left join auth.users u on u.id = p.id
  where p.id = p_uid and coalesce(p.status, 'active') <> 'withdrawn'
  on conflict (profile_id) do update set
    reason = excluded.reason, name = coalesce(excluded.name, w.name), email = coalesce(excluded.email, w.email), phone = coalesce(excluded.phone, w.phone),
    logins = coalesce(excluded.logins, w.logins), business = coalesce(excluded.business, w.business),
    payout_account = coalesce(excluded.payout_account, w.payout_account), last_ip = coalesce(excluded.last_ip, w.last_ip),
    last_seen_at = coalesce(excluded.last_seen_at, w.last_seen_at), withdrawn_at = now(), delete_after = excluded.delete_after;
  return why;
end $$;
revoke execute on function public.archive_withdrawn_member(uuid) from public, anon, authenticated;
grant execute on function public.archive_withdrawn_member(uuid) to service_role;

-- 탈퇴한 뒤에 신고가 들어오면 그날부터 3년은 보관
create or replace function public.keep_reported_withdrawn()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  update withdrawn_members set delete_after = greatest(delete_after, now() + interval '3 years') where profile_id = new.target_id;
  return new;
end $$;
revoke execute on function public.keep_reported_withdrawn() from public, anon, authenticated;
drop trigger if exists user_reports_keep_withdrawn on public.user_reports;
create trigger user_reports_keep_withdrawn after insert on public.user_reports
  for each row execute function public.keep_reported_withdrawn();

-- 매일 정리: 기간이 지난 보관 정보, 3개월 지난 접속 기록, 탈퇴가 끝까지 되지 않은 회원의 보관 정보
create or replace function public.purge_withdrawn_members()
returns void language sql security definer set search_path = public as $$
  delete from withdrawn_members w where w.delete_after <= now()
    or (w.withdrawn_at < now() - interval '1 day' and exists (select 1 from profiles p where p.id = w.profile_id and coalesce(p.status, 'active') <> 'withdrawn'));
  update withdrawn_members set last_ip = null, last_seen_at = null
    where withdrawn_at < now() - interval '3 months' and (last_ip is not null or last_seen_at is not null);
$$;
revoke execute on function public.purge_withdrawn_members() from public, anon, authenticated;
select cron.schedule('withdrawn-members-purge', '50 18 * * *', 'select public.purge_withdrawn_members()');
