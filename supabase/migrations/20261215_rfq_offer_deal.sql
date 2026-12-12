-- 설비 처분 (rfq_requests.kind = 'sell')
--   1) 매입 제안은 무료: 업체 소개가 있는 업체면 누구나, 한국시간 하루 3건 (매입 제안권 판매 중단)
--   2) 매입 거래는 안전결제로: 처분하는 분(요청 올린 분)이 받은 제안 중 하나를 골라 금액을 정하면(rfq_deals),
--      매입 업체가 /checkout?deal= 에서 결제 → 넘겨받고 구매 확정하면 정산.
--      이때 중개 수수료 5%는 처분한 판매자가 냄 (create_order_settlement: rfq_deal_id 가 있으면 사업자·개인 상관없이 5%)

-- ---------- 1) 매입 제안: 무료, 하루 3건 ----------
create or replace function public.offer_daily_limit() returns integer language sql immutable as $$ select 3 $$;

create or replace function public.plan_limit(p_tier text, p_kind text)
returns integer language sql immutable as $$
  select case when p_kind = 'sell' then offer_daily_limit()   -- 매입 제안: 플랜과 상관없이 하루 3건
    else case p_tier when 'biz' then -1 when 'pro' then 30 else 3 end end;
$$;

-- 구해요 견적은 그대로 30일 기준(플랜·견적권), 매입 제안은 오늘(한국시간) 보낸 건수로 셈
create or replace function public.rfq_quota(p_uid uuid, p_kind text default 'buy')
returns table(business_id uuid, business_name text, left_count integer, credits integer, tier text, plan_limit integer)
language sql stable security definer set search_path to 'public' as $$
  with t as (select biz_tier(p_uid) as tier),
  used as (
    select count(*)::integer as n from rfq_quotes q join rfq_requests r on r.id = q.rfq_id
     where q.seller_id = p_uid and r.kind = p_kind and q.paid_with = 'plan'
       and q.created_at >= case when p_kind = 'sell'
             then (date_trunc('day', now() at time zone 'Asia/Seoul') at time zone 'Asia/Seoul')
             else now() - interval '30 days' end)
  select b.id, b.name,
         case when plan_limit(t.tier, p_kind) < 0 then -1 else greatest(0, plan_limit(t.tier, p_kind) - used.n) end,
         case when p_kind = 'sell' then 0 else coalesce((select w.quote_credits from credit_wallets w where w.profile_id = p_uid), 0) end,
         t.tier, plan_limit(t.tier, p_kind)
    from businesses b, t, used
   where b.owner_id = p_uid and b.status = 'active'
   order by b.plan_until desc nulls last, b.premium_until desc nulls last, b.created_at
   limit 1;
$$;

update public.billing_products set active = false where code = 'offer_3';

-- ---------- 2) 매입 거래 (안전결제) ----------
create table if not exists public.rfq_deals (
  id uuid primary key default gen_random_uuid(),
  rfq_id uuid not null references public.rfq_requests(id) on delete cascade,
  quote_id uuid references public.rfq_quotes(id) on delete set null,
  seller_id uuid not null references public.profiles(id) on delete cascade,  -- 처분하는 분 (요청 올린 분)
  buyer_id uuid not null references public.profiles(id) on delete cascade,   -- 매입 업체
  amount integer not null check (amount >= 1000 and amount <= 1000000000),
  note text not null default '' check (length(note) <= 200),
  status text not null default 'offered' check (status in ('offered', 'paid', 'canceled')),
  order_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists rfq_deals_one_open on public.rfq_deals (rfq_id, buyer_id) where status = 'offered';
create index if not exists rfq_deals_buyer on public.rfq_deals (buyer_id, created_at desc);
alter table public.rfq_deals enable row level security;
drop policy if exists rfq_deals_read on public.rfq_deals;
create policy rfq_deals_read on public.rfq_deals for select to authenticated using (auth.uid() = seller_id or auth.uid() = buyer_id);

alter table public.market_orders add column if not exists rfq_deal_id uuid references public.rfq_deals(id) on delete set null;
create index if not exists market_orders_rfq_deal on public.market_orders (rfq_deal_id) where rfq_deal_id is not null;

-- 처분하는 분: 받은 매입 제안 하나를 골라 거래 금액을 정함 (같은 업체에 보낸 이전 요청은 취소)
create or replace function public.create_rfq_deal(p_quote uuid, p_amount integer, p_note text default '')
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare me uuid := auth.uid(); q rfq_quotes; r rfq_requests; v_id uuid;
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  select * into q from rfq_quotes where id = p_quote;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  select * into r from rfq_requests where id = q.rfq_id;
  if r.buyer_id <> me then return jsonb_build_object('error', 'not_found'); end if;
  if r.kind <> 'sell' then return jsonb_build_object('error', 'bad_kind'); end if;
  if p_amount is null or p_amount < 1000 or p_amount > 1000000000 then return jsonb_build_object('error', 'bad_amount'); end if;
  if is_blocked_between(me, q.seller_id) then return jsonb_build_object('error', 'blocked'); end if;
  if not exists (select 1 from seller_payout_accounts where profile_id = me) then return jsonb_build_object('error', 'need_payout'); end if;
  update rfq_deals set status = 'canceled', updated_at = now() where rfq_id = r.id and buyer_id = q.seller_id and status = 'offered';
  insert into rfq_deals (rfq_id, quote_id, seller_id, buyer_id, amount, note)
  values (r.id, q.id, me, q.seller_id, p_amount, left(coalesce(btrim(p_note), ''), 200))
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'buyer_id', q.seller_id);
end $$;

-- 거래 요청 취소 (처분하는 분이나 매입 업체, 결제 전에만)
create or replace function public.cancel_rfq_deal(p_deal uuid)
returns text language plpgsql security definer set search_path to 'public' as $$
begin
  update rfq_deals set status = 'canceled', updated_at = now()
   where id = p_deal and status = 'offered' and auth.uid() in (seller_id, buyer_id);
  return case when found then 'ok' else 'not_found' end;
end $$;

-- 결제 화면용: 거래 내용 (당사자만)
create or replace function public.rfq_deal_view(p_deal uuid)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('id', d.id, 'rfq_id', d.rfq_id, 'title', r.title, 'region', r.region, 'reason', r.reason,
           'photo', coalesce(r.photo_urls[1], r.photo_url), 'amount', d.amount, 'note', d.note, 'status', d.status,
           'seller_id', d.seller_id, 'buyer_id', d.buyer_id, 'seller_name', p.name,
           'role', case when d.buyer_id = auth.uid() then 'buyer' else 'seller' end)
    from rfq_deals d join rfq_requests r on r.id = d.rfq_id left join profiles p on p.id = d.seller_id
   where d.id = p_deal and auth.uid() in (d.seller_id, d.buyer_id);
$$;

-- 매입 업체: 거래 요청으로 주문 만들기 (금액은 서버가 정함, 배송비 없음)
create or replace function public.create_rfq_order(p_deal uuid, p_address_id bigint)
returns table(order_no text, total_amount integer, order_name text)
language plpgsql security definer set search_path to 'public' as $$
declare v_uid uuid := auth.uid(); d rfq_deals; r rfq_requests; v_a record; v_no text; v_order uuid; v_title text;
begin
  if v_uid is null then raise exception 'login required'; end if;
  select * into d from rfq_deals where id = p_deal for update;
  if not found or d.buyer_id <> v_uid then raise exception 'deal not found'; end if;
  if d.status <> 'offered' then raise exception 'deal closed'; end if;
  if is_blocked_between(d.seller_id, v_uid) then raise exception 'blocked'; end if;
  select * into r from rfq_requests where id = d.rfq_id;
  select * into v_a from addresses where id = p_address_id and profile_id = v_uid;
  if not found then raise exception 'address not found'; end if;
  v_title := left('[설비 매입] ' || r.title, 100);
  v_no := 'PS' || to_char(now() at time zone 'Asia/Seoul', 'YYMMDDHH24MISS') || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
  insert into market_orders (order_no, buyer_id, seller_id, product_id, product_title, option_name, item_amount, shipping_fee, total_amount,
                             recipient, phone, zipcode, address, seller_business, rfq_deal_id)
  values (v_no, v_uid, d.seller_id, null, v_title, null, d.amount, 0, d.amount,
          v_a.recipient, v_a.phone, v_a.zipcode, trim(v_a.addr1 || ' ' || coalesce(v_a.addr2, '')),
          seller_is_business(d.seller_id), d.id)
  returning id into v_order;
  insert into market_order_items (order_id, product_id, product_title, option_name, unit_price, qty, line_amount)
  values (v_order, null, v_title, null, d.amount, 1, d.amount);
  update rfq_deals set order_id = v_order, updated_at = now() where id = d.id;
  return query select v_no, d.amount, v_title;
end $$;

-- 결제되면 거래 완료 + 처분 요청 마감, 결제 뒤 취소되면 거래도 취소
create or replace function public.on_rfq_order_status() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare v_rfq uuid;
begin
  if new.rfq_deal_id is null or new.status is not distinct from old.status then return new; end if;
  if new.status = 'paid' then
    update rfq_deals set status = 'paid', order_id = new.id, updated_at = now() where id = new.rfq_deal_id returning rfq_id into v_rfq;
    update rfq_requests set status = 'closed' where id = v_rfq and status = 'open';
  elsif new.status = 'canceled' and old.status in ('paid', 'waiting') then
    update rfq_deals set status = 'canceled', updated_at = now() where id = new.rfq_deal_id and order_id = new.id;
  end if;
  return new;
end $$;
drop trigger if exists rfq_order_status on public.market_orders;
create trigger rfq_order_status after update of status on public.market_orders
  for each row execute function public.on_rfq_order_status();

-- 정산: 매입 거래는 처분한 판매자에게서 중개 수수료 5% (사업자·개인 상관없이, 1,000원 거래수수료 없음)
create or replace function public.create_order_settlement(p_order_id uuid, p_due timestamp with time zone)
returns void language plpgsql security definer set search_path to 'public' as $$
declare o record; v_rate numeric; v_fee integer;
begin
  select id, seller_id, item_amount, shipping_fee, seller_business, rfq_deal_id into o from market_orders where id = p_order_id;
  if o.rfq_deal_id is not null or coalesce(o.seller_business, seller_is_business(o.seller_id)) then
    v_rate := settlement_fee_rate();
    v_fee := floor(o.item_amount * v_rate);
  else
    v_rate := 0;
    v_fee := least(individual_trade_fee(), o.item_amount);
  end if;
  insert into order_settlements (order_id, seller_id, item_amount, shipping_fee, fee_rate, fee_amount, net_amount, due_at)
  values (o.id, o.seller_id, o.item_amount, o.shipping_fee, v_rate, v_fee, o.item_amount - v_fee + o.shipping_fee, p_due)
  on conflict (order_id) do nothing;
end $$;

-- 상세 화면: 처분하는 분에게는 제안마다 거래 상태, 매입 업체에게는 받은 거래 요청
create or replace function public.rfq_view(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare me uuid := auth.uid(); r rfq_requests; role text; quotes jsonb := '[]'::jsonb; mine jsonb; my_deal jsonb;
  q_biz uuid; q_name text; q_left integer; q_credits integer; q_tier text; q_limit integer;
begin
  select * into r from rfq_requests where id = p_id;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  if me is not null and r.buyer_id = me then
    role := 'buyer';
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'seller_id', x.seller_id, 'business_id', x.business_id, 'business_name', b.name,
             'premium', coalesce(b.premium_until > now(), false), 'price', x.price, 'message', x.message, 'lead_time', x.lead_time, 'created_at', x.created_at,
             'deal', (select jsonb_build_object('id', d.id, 'amount', d.amount, 'status', d.status) from rfq_deals d
                       where d.rfq_id = p_id and d.buyer_id = x.seller_id and d.status <> 'canceled' order by d.created_at desc limit 1))
             order by x.created_at), '[]'::jsonb)
      into quotes
      from rfq_quotes x left join businesses b on b.id = x.business_id
     where x.rfq_id = p_id;
  elsif me is not null then
    select jsonb_build_object('price', x.price, 'message', x.message, 'lead_time', x.lead_time, 'created_at', x.created_at) into mine
      from rfq_quotes x where x.rfq_id = p_id and x.seller_id = me;
    select jsonb_build_object('id', d.id, 'amount', d.amount, 'note', d.note, 'status', d.status) into my_deal
      from rfq_deals d where d.rfq_id = p_id and d.buyer_id = me and d.status <> 'canceled' order by d.created_at desc limit 1;
    select x.business_id, x.business_name, x.left_count, x.credits, x.tier, x.plan_limit into q_biz, q_name, q_left, q_credits, q_tier, q_limit
      from rfq_quota(me, r.kind) x;
    role := case when mine is not null then 'quoted' when q_biz is null then 'need_biz' else 'seller' end;
  else
    role := 'guest';
  end if;
  return jsonb_build_object(
    'rfq', jsonb_build_object('id', r.id, 'kind', r.kind, 'title', r.title, 'detail', r.detail, 'category', r.category, 'region', r.region, 'quantity', r.quantity,
      'budget', r.budget, 'photo_url', r.photo_url, 'photo_urls', r.photo_urls, 'reason', r.reason, 'timeline', r.timeline,
      'status', case when r.status = 'open' and r.expires_at <= now() then 'expired' else r.status end,
      'quote_count', r.quote_count, 'expires_at', r.expires_at, 'created_at', r.created_at),
    'role', role, 'quotes', quotes, 'my_quote', mine, 'my_deal', my_deal,
    'has_payout', case when role = 'buyer' then exists (select 1 from seller_payout_accounts where profile_id = me) end,
    'quota', case when q_biz is null then null else jsonb_build_object('business_id', q_biz, 'business_name', q_name,
      'left', q_left, 'credits', q_credits, 'tier', q_tier, 'limit', q_limit) end);
end $$;

-- 업체 주인 요약 (마이·업체 관리): 최근 7일 새 요청(분야 상관없이 전체), 남은 견적·견적권, 오늘 남은 매입 제안
create or replace function public.biz_rfq_summary()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare me uuid := auth.uid(); qb record; qs record; cats text[];
begin
  if me is null then return null; end if;
  select * into qb from rfq_quota(me, 'buy');
  if qb.business_id is null then return null; end if;
  select * into qs from rfq_quota(me, 'sell');
  select array_agg(distinct c.name) into cats from businesses b join categories c on c.id = b.category_id where b.owner_id = me and b.status = 'active';
  return jsonb_build_object('business_id', qb.business_id, 'business_name', qb.business_name, 'tier', qb.tier,
    'quote_left', qb.left_count, 'quote_limit', qb.plan_limit, 'quote_credits', qb.credits,
    'offer_left', qs.left_count, 'offer_limit', qs.plan_limit, 'cats', to_jsonb(coalesce(cats, '{}')),
    'new_buy', (select count(*) from rfq_requests r where r.kind = 'buy' and r.status = 'open' and r.expires_at > now() and r.buyer_id <> me
                  and r.created_at > now() - interval '7 days'),
    'new_sell', (select count(*) from rfq_requests r where r.kind = 'sell' and r.status = 'open' and r.expires_at > now() and r.buyer_id <> me
                  and r.created_at > now() - interval '7 days'));
end $$;

revoke all on function public.create_rfq_deal(uuid, integer, text), public.cancel_rfq_deal(uuid), public.rfq_deal_view(uuid),
  public.create_rfq_order(uuid, bigint), public.biz_rfq_summary() from public, anon;
grant execute on function public.create_rfq_deal(uuid, integer, text), public.cancel_rfq_deal(uuid), public.rfq_deal_view(uuid),
  public.create_rfq_order(uuid, bigint), public.biz_rfq_summary() to authenticated;
revoke all on function public.on_rfq_order_status() from public, anon, authenticated;
