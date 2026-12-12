-- 안전결제를 모든 판매자에게 (개인·비사업자 포함)
--   나이스페이먼츠가 판다산다를 C2C 중개몰(에스크로·개인 셀러 지급대행)로 받아 준다는 가정으로 연다. (2026-12-12)
--   이용 중(active)인 회원이면 누구의 물건이든 결제할 수 있다. 판매 대금은 판매자가 정산 계좌를 등록해야 지급된다.
--   사업자 인증·통신판매업 확인(business_verifications.pay_status)은 그대로 남겨 둔다.
--   되돌릴 때(사업자 판매자만): 20261212_nicepay_safe_pay_on.sql 과 20261112_pay_sellers.sql 의 pay_seller_ok 를 다시 실행한다.

create or replace function public.pay_seller_ok(p_seller uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = p_seller and status = 'active');
$$;
revoke execute on function public.pay_seller_ok(uuid) from anon, authenticated, public;
grant execute on function public.pay_seller_ok(uuid) to service_role;

create or replace function public.get_pay_sellers(p_ids uuid[])
returns table (id uuid)
language sql stable security definer set search_path = public as $$
  select p.id from profiles p where p.id = any(p_ids) and p.status = 'active';
$$;
grant execute on function public.get_pay_sellers(uuid[]) to anon, authenticated;
