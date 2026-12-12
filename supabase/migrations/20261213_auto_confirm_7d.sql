-- 자동 구매 확정: 발송 후 14일 → 7일 (2026-12-13)
--   발송 후 7일 동안 구매 확정이 없으면 8일째부터(매시간 확인) 자동 확정 → 바로 정산 예정
--   취소·반품 요청이 대기 중인 주문은 자동 확정하지 않음 (변경 없음)
--   화면의 PS.AUTO_RECEIVE_DAYS 와 같이 바꿀 것
create or replace function public.auto_confirm_orders()
returns integer language plpgsql security definer set search_path = public as $$
declare o record; n integer := 0;
begin
  for o in select id from market_orders
            where status = 'paid' and received_at is null and shipped_at <= now() - interval '7 days'
              and cancel_request_status is distinct from 'requested'
            limit 500 loop
    update market_orders set received_at = now(), received_auto = true where id = o.id;
    perform create_order_settlement(o.id, now());
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public.auto_confirm_orders() from anon, authenticated, public;
