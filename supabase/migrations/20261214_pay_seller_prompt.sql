-- 안전결제 판매자 신청 안내 (물건 올릴 때)
--   통신판매업 신고 면제: 직전 연도 통신판매 50회 미만이거나 간이과세자
--   면제 기준을 벗어나면 '나중에' 없이 신청(신고번호 알리기)만 할 수 있게 한다
--   간이과세자 여부는 국세청 상태조회의 과세유형(tax_type_cd)으로: 02·07 = 간이과세자

alter table public.business_verifications add column if not exists nts_tax_type text;
comment on column public.business_verifications.nts_tax_type is '국세청 과세유형 코드 (01 일반, 02·07 간이, 04 면세 …). 모르면 null';

-- 직전 연도(한국 시간) 판다산다 안전결제 판매 횟수
create or replace function public.seller_sales_last_year(p_seller uuid)
returns integer language sql stable security definer set search_path = public as $$
  select count(*)::integer from market_orders
   where seller_id = p_seller and status = 'paid'
     and paid_at >= (date_trunc('year', now() at time zone 'Asia/Seoul') - interval '1 year') at time zone 'Asia/Seoul'
     and paid_at <  date_trunc('year', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul';
$$;
revoke all on function public.seller_sales_last_year(uuid) from public;

-- 통신판매업 신고 면제 기준에 들어가는지. 과세유형을 아직 모르면 막지 않음(true)
create or replace function public.mail_order_exempt_ok(p_seller uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select seller_sales_last_year(p_seller) < 50
      or coalesce((select nts_tax_type from business_verifications where profile_id = p_seller), '') not in ('01', '03', '04', '05', '06');
$$;
revoke all on function public.mail_order_exempt_ok(uuid) from public;

-- 지금 로그인한 판매자에게 안전결제 신청을 안내할지
--   kind: individual(사업자 인증 없음) | business
--   done: 더 할 일 없음 (개인: 정산 계좌 등록, 사업자: 신청했거나 승인 + 정산 계좌)
--   must: 면제 기준을 벗어나 신청(신고번호)이 꼭 필요함 → '나중에' 없음
create or replace function public.pay_seller_prompt()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v record; v_uid uuid := auth.uid(); v_acct boolean; v_ok boolean; v_done boolean; v_expired boolean;
begin
  if v_uid is null then return null; end if;
  v_acct := exists (select 1 from seller_payout_accounts where profile_id = v_uid);
  select * into v from business_verifications where profile_id = v_uid;
  if not found or v.verified_at is null then
    return jsonb_build_object('kind', 'individual', 'done', v_acct, 'must', false);
  end if;
  v_ok := mail_order_exempt_ok(v_uid);
  v_expired := v.pay_status = 'approved' and coalesce(v.mail_order_exempt, false) and not v_ok; -- 면제로 승인됐는데 기준을 넘음
  v_done := v_acct and (v.pay_status = 'requested' or (v.pay_status = 'approved' and not v_expired));
  return jsonb_build_object('kind', 'business', 'done', v_done, 'must', not v_done and not v_ok,
    'exempt_ok', v_ok, 'exempt_expired', v_expired, 'sales_last_year', seller_sales_last_year(v_uid),
    'simplified', case when v.nts_tax_type in ('02', '07') then true when coalesce(v.nts_tax_type, '') = '' then null else false end);
end $$;
revoke all on function public.pay_seller_prompt() from public;
grant execute on function public.pay_seller_prompt() to authenticated;

-- 신청: 면제 기준을 벗어났으면 '면제'로 신청할 수 없고, 면제로 승인됐다가 기준을 넘으면 다시 신청할 수 있음
create or replace function public.request_pay_seller(p_mail_order_no text, p_exempt boolean, p_cert_path text)
returns text language plpgsql security definer set search_path = public as $$
declare v record; v_no text := nullif(btrim(coalesce(p_mail_order_no, '')), ''); v_path text := nullif(btrim(coalesce(p_cert_path, '')), '');
  v_ok boolean;
begin
  if auth.uid() is null then return 'login_required'; end if;
  select * into v from business_verifications where profile_id = auth.uid();
  if not found then return 'not_verified'; end if;
  if v.nts_status <> 'active' then return 'nts_not_active'; end if;
  v_ok := mail_order_exempt_ok(auth.uid());
  if v.pay_status = 'approved' and not (coalesce(v.mail_order_exempt, false) and not v_ok) then return 'already_approved'; end if;
  if not exists (select 1 from seller_payout_accounts where profile_id = auth.uid()) then return 'payout_required'; end if;
  if coalesce(p_exempt, false) and not v_ok then return 'exempt_not_allowed'; end if;
  if not coalesce(p_exempt, false) and (v_no is null or length(v_no) > 40) then return 'mail_order_required'; end if;
  if v_path is not null and v_path not like auth.uid()::text || '/%' then v_path := null; end if;
  update business_verifications
     set mail_order_no = case when coalesce(p_exempt, false) then null else v_no end,
         mail_order_exempt = coalesce(p_exempt, false),
         mail_order_cert_path = coalesce(v_path, mail_order_cert_path),
         pay_status = 'requested', pay_requested_at = now(), pay_reject_reason = null
   where profile_id = auth.uid();
  return 'ok';
end $$;
