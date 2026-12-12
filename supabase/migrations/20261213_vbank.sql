-- 가상계좌(무통장 입금) 결제 (2026-12-13)
--   결제창에서 계좌가 발급되면 주문은 'waiting'(입금 대기) → 입금되면 웹훅(nicepay-webhook)이 'paid' 로
--   입금 기한이 지나면 'failed', 입금 전 구매자가 취소하면 'canceled' (paid_at 없음)
--   입금 대기 주문은 판매자에게 보이지 않음 (판매자 목록은 paid_at 이 있는 주문만)
--   입금 뒤 환불은 구매자 환불계좌로 (취소 API에 refundAccount·refundBankCode·refundHolder)

alter table public.market_orders drop constraint if exists market_orders_status_check;
alter table public.market_orders add constraint market_orders_status_check
  check (status in ('pending', 'waiting', 'paid', 'canceled', 'failed'));

alter table public.market_orders
  add column if not exists vbank_code text,
  add column if not exists vbank_name text,
  add column if not exists vbank_number text,
  add column if not exists vbank_holder text,
  add column if not exists vbank_due timestamptz;

-- 환불계좌: 구매자 본인만 넣고 봄 (판매자는 못 봄). 환불은 서버(order-cancel)가 service_role 로 읽음
create table if not exists public.order_refund_accounts (
  order_id uuid primary key references public.market_orders(id) on delete cascade,
  buyer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  bank_code text not null check (bank_code ~ '^[0-9]{3}$'),
  account_no text not null check (account_no ~ '^[0-9]{6,16}$'),
  holder text not null check (length(holder) between 1 and 10),
  created_at timestamptz not null default now()
);
alter table public.order_refund_accounts enable row level security;
drop policy if exists order_refund_accounts_owner on public.order_refund_accounts;
create policy order_refund_accounts_owner on public.order_refund_accounts for all to authenticated
  using (buyer_id = auth.uid())
  with check (
    buyer_id = auth.uid()
    and exists (select 1 from public.market_orders m
                 where m.id = order_id and m.buyer_id = auth.uid() and m.status in ('pending', 'waiting', 'paid'))
  );
revoke all on public.order_refund_accounts from anon, authenticated;
grant select, insert, update on public.order_refund_accounts to authenticated;
grant select on public.order_refund_accounts to service_role;
