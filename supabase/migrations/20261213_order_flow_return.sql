-- 주문 진행 다듬기 (개인 판매자도 안전결제를 쓰게 되어 2026-12)
--   1) 발송: 택배사와 송장번호 모두 필수 (화물·용달, 직접 전달만 송장번호 없이)
--   2) 반품 요청: 수령 완료 뒤 7일 안에 구매자가 사유를 적어 요청 → 판매자가 동의하면 order-cancel 로 전액 환불, 거절하면 고객센터 확인
--   3) 반품 요청이 걸려 있는 동안은 정산(송금) 완료 처리를 막음
--   실제 환불과 '취소됨' 처리는 지금처럼 Edge Function order-cancel 만 함

alter table public.market_orders
  add column if not exists return_status text,            -- null | 'requested' | 'rejected'
  add column if not exists return_reason text,
  add column if not exists return_requested_at timestamptz;
alter table public.market_orders drop constraint if exists market_orders_return_status_check;
alter table public.market_orders add constraint market_orders_return_status_check
  check (return_status is null or return_status in ('requested', 'rejected'));

-- 1) 판매자: 발송함 (다시 부르면 송장 정보 수정). 결과: 'ok' | 'not_seller' | 'not_paid' | 'received' | 'bad_input' | 'tracking_required'
create or replace function public.ship_market_order(p_order_id uuid, p_carrier text, p_tracking_no text)
returns text language plpgsql security definer set search_path = public as $$
declare o record; v_carrier text := nullif(btrim(coalesce(p_carrier, '')), ''); v_no text := nullif(btrim(coalesce(p_tracking_no, '')), '');
begin
  select id, seller_id, status, shipped_at, received_at into o from market_orders where id = p_order_id;
  if not found or o.seller_id is distinct from auth.uid() then return 'not_seller'; end if;
  if o.status <> 'paid' then return 'not_paid'; end if;
  if o.received_at is not null then return 'received'; end if;
  if v_carrier is null or length(v_carrier) > 30 or length(coalesce(v_no, '')) > 40 then return 'bad_input'; end if;
  if v_no is null and v_carrier not in ('화물·용달', '직접 전달') then return 'tracking_required'; end if;
  if v_no is not null and v_no !~ '^[0-9A-Za-z-]{6,40}$' then return 'bad_input'; end if;
  update market_orders
     set shipped_at = coalesce(shipped_at, now()), carrier = v_carrier, tracking_no = v_no
   where id = p_order_id;
  return 'ok';
end $$;
revoke execute on function public.ship_market_order(uuid, text, text) from anon, public;
grant execute on function public.ship_market_order(uuid, text, text) to authenticated;

-- 2) 구매자: 반품 요청 (수령 뒤 7일 안, 정산 전). 결과: 'ok' | 'not_buyer' | 'not_paid' | 'not_received' | 'expired' | 'settled' | 'already' | 'bad_input'
create or replace function public.request_order_return(p_order_id uuid, p_reason text)
returns text language plpgsql security definer set search_path = public as $$
declare o record; v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  select id, buyer_id, status, received_at, return_status into o from market_orders where id = p_order_id;
  if not found or o.buyer_id is distinct from auth.uid() then return 'not_buyer'; end if;
  if o.status <> 'paid' then return 'not_paid'; end if;
  if o.received_at is null then return 'not_received'; end if;   -- 받기 전에는 취소 요청
  if o.received_at < now() - interval '7 days' then return 'expired'; end if;
  if o.return_status = 'requested' then return 'already'; end if;
  if exists (select 1 from order_settlements where order_id = p_order_id and status = 'paid') then return 'settled'; end if;
  if v_reason is null or length(v_reason) > 500 then return 'bad_input'; end if;
  update market_orders
     set return_status = 'requested', return_reason = v_reason, return_requested_at = now()
   where id = p_order_id;
  return 'ok';
end $$;
revoke execute on function public.request_order_return(uuid, text) from anon, public;
grant execute on function public.request_order_return(uuid, text) to authenticated;

-- 3) 판매자: 반품 요청 거절. 결과: 'ok' | 'not_seller' | 'no_request'
create or replace function public.reject_order_return(p_order_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare o record;
begin
  select id, seller_id, status, return_status into o from market_orders where id = p_order_id;
  if not found or o.seller_id is distinct from auth.uid() then return 'not_seller'; end if;
  if o.status <> 'paid' or o.return_status is distinct from 'requested' then return 'no_request'; end if;
  update market_orders set return_status = 'rejected' where id = p_order_id;
  return 'ok';
end $$;
revoke execute on function public.reject_order_return(uuid) from anon, public;
grant execute on function public.reject_order_return(uuid) to authenticated;

-- 4) 송금 후 정산 완료 처리: 반품 요청이 걸린 주문은 막음 (서버만)
create or replace function public.mark_settlement_paid(p_settlement_id uuid, p_payout_ref text)
returns text language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from order_settlements s join market_orders m on m.id = s.order_id
              where s.id = p_settlement_id and m.return_status = 'requested') then
    return 'return_pending';
  end if;
  update order_settlements set status = 'paid', paid_at = now(), payout_ref = p_payout_ref
   where id = p_settlement_id and status in ('scheduled', 'failed');
  return case when found then 'ok' else 'not_found' end;
end $$;
revoke execute on function public.mark_settlement_paid(uuid, text) from anon, authenticated, public;
grant execute on function public.mark_settlement_paid(uuid, text) to service_role;
