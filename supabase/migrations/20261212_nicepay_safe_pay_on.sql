-- 회원 간 안전결제 다시 켜기 (나이스페이먼츠)
--   20261124_safe_pay_off.sql 에서 막은 두 함수를 20261112_pay_sellers.sql 의 원래 내용으로 되돌린다.
--   결제: Edge Function nicepay-return (결제창 returnUrl, 금액·서명 확인 후 승인), 환불: order-cancel
--   화면 스위치: js/app.js 의 PS.NICEPAY_CLIENT_ID (비어 있으면 PS.SAFE_PAY 가 꺼짐)
--   안전결제는 여전히 '안전결제 판매자'로 승인된 사업자(국세청 계속사업자)에게만.

-- 1) 안전결제 판매자 목록
create or replace function public.get_pay_sellers(p_ids uuid[])
returns table (id uuid)
language sql stable security definer set search_path = public as $$
  select bv.profile_id from business_verifications bv
   where bv.profile_id = any(p_ids) and bv.pay_status = 'approved' and bv.nts_status = 'active';
$$;
grant execute on function public.get_pay_sellers(uuid[]) to anon, authenticated;

-- 2) 주문은 안전결제 판매자에게만
create or replace function public.market_orders_pay_seller_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not pay_seller_ok(new.seller_id) then raise exception 'seller not payable'; end if;
  return new;
end $$;
