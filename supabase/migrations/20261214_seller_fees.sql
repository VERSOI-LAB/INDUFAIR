-- 판매자 종류별 안전결제 수수료
--   사업자 판매자(사업자 인증 완료): 물품 금액의 5% 중개 수수료 (정산 때 판매자 부담)
--   개인 판매자: 거래당 1,000원 거래수수료 (정산 때 판매자 부담, 물품 금액보다 크면 물품 금액까지)
--     개인 판매자 물건은 가상계좌(무통장 입금)로만 결제 (nicepay-return 이 확인)
-- 주문할 때의 판매자 종류를 주문에 남겨, 나중에 인증 상태가 바뀌어도 그 주문의 수수료는 그대로

alter table public.market_orders add column if not exists seller_business boolean;
comment on column public.market_orders.seller_business is '주문할 때 판매자가 사업자 인증을 마쳤는지 (true: 5% 중개 수수료, false: 1,000원 거래수수료·가상계좌만)';

-- 사업자 판매자인지 (사업자 인증 완료). 주문서·결제 서버가 씀
create or replace function public.seller_is_business(p_seller uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from business_verifications where profile_id = p_seller and verified_at is not null);
$$;
revoke all on function public.seller_is_business(uuid) from public;
grant execute on function public.seller_is_business(uuid) to anon, authenticated, service_role;

-- 개인 판매자 거래수수료 (원). 바꿀 때 js/app.js PS.INDIVIDUAL_FEE 와 약관도 같이
create or replace function public.individual_trade_fee()
returns integer language sql immutable as $$ select 1000 $$;

create or replace function public.create_order_settlement(p_order_id uuid, p_due timestamptz)
returns void language plpgsql security definer set search_path = public as $$
declare o record; v_rate numeric; v_fee integer;
begin
  select id, seller_id, item_amount, shipping_fee, seller_business into o from market_orders where id = p_order_id;
  if coalesce(o.seller_business, seller_is_business(o.seller_id)) then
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

create or replace function public.create_market_order_cart(p_items jsonb, p_address_id bigint)
returns table(order_no text, total_amount integer, order_name text)
language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_it jsonb;
  v_p record;
  v_a record;
  v_seller uuid;
  v_price integer;
  v_qty integer;
  v_opt integer;
  v_opt_name text;
  v_sub integer := 0;
  v_fee integer := 0;
  v_min integer;
  v_no text;
  v_order uuid;
  v_first_title text;
  v_first_opt text;
  v_first_pid uuid;
  v_n integer := 0;
  v_lines jsonb := '[]'::jsonb;
begin
  if v_uid is null then raise exception 'login required'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 50 then raise exception 'no items'; end if;

  for v_it in select * from jsonb_array_elements(p_items) loop
    select id, title, price, status, seller_profile_id, options, shipping_fee into v_p from products where id = (v_it ->> 'product_id')::uuid;
    if not found then raise exception 'product not found'; end if;
    if v_p.status <> 'selling' then raise exception 'not for sale'; end if;
    if v_p.seller_profile_id = v_uid then raise exception 'own product'; end if;
    if v_seller is null then v_seller := v_p.seller_profile_id;
    elsif v_seller <> v_p.seller_profile_id then raise exception 'one seller per order'; end if;

    v_qty := coalesce((v_it ->> 'qty')::integer, 1);
    if v_qty < 1 or v_qty > 999 then raise exception 'bad qty'; end if;
    v_price := v_p.price; v_opt_name := null;
    if jsonb_typeof(v_p.options) = 'array' and jsonb_array_length(v_p.options) > 1 then
      v_opt := (v_it ->> 'option')::integer;
      if v_opt is null or v_opt < 0 or v_opt >= jsonb_array_length(v_p.options) then raise exception 'option required'; end if;
      v_opt_name := v_p.options -> v_opt ->> 'name';
      v_price := coalesce(nullif((v_p.options -> v_opt ->> 'price')::integer, 0), v_p.price);
    end if;
    if v_price is null or v_price <= 0 then raise exception 'price required'; end if;

    v_sub := v_sub + v_price * v_qty;
    v_fee := greatest(v_fee, coalesce(v_p.shipping_fee, 0));
    v_n := v_n + 1;
    if v_n = 1 then v_first_title := v_p.title; v_first_opt := v_opt_name; v_first_pid := v_p.id; end if;
    v_lines := v_lines || jsonb_build_object('pid', v_p.id, 'title', v_p.title, 'opt', v_opt_name, 'price', v_price, 'qty', v_qty);
  end loop;

  select free_ship_min into v_min from profiles where id = v_seller;
  if coalesce(v_min, 0) > 0 and v_sub >= v_min then v_fee := 0; end if;

  select * into v_a from addresses where id = p_address_id and profile_id = v_uid;
  if not found then raise exception 'address not found'; end if;

  v_no := 'PS' || to_char(now() at time zone 'Asia/Seoul', 'YYMMDDHH24MISS') || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10);
  insert into market_orders (order_no, buyer_id, seller_id, product_id, product_title, option_name, item_amount, shipping_fee, total_amount,
                             recipient, phone, zipcode, address, seller_business)
  values (v_no, v_uid, v_seller, case when v_n = 1 then v_first_pid end,
          v_first_title || case when v_n > 1 then ' 외 ' || (v_n - 1) || '건' else '' end,
          case when v_n = 1 then v_first_opt end, v_sub, v_fee, v_sub + v_fee,
          v_a.recipient, v_a.phone, v_a.zipcode, trim(v_a.addr1 || ' ' || coalesce(v_a.addr2, '')),
          seller_is_business(v_seller))
  returning id into v_order;

  insert into market_order_items (order_id, product_id, product_title, option_name, unit_price, qty, line_amount)
  select v_order, (l ->> 'pid')::uuid, l ->> 'title', l ->> 'opt', (l ->> 'price')::integer, (l ->> 'qty')::integer,
         (l ->> 'price')::integer * (l ->> 'qty')::integer
  from jsonb_array_elements(v_lines) l;

  return query select v_no, v_sub + v_fee, left(v_first_title || case when v_n > 1 then ' 외 ' || (v_n - 1) || '건' else '' end, 100);
end $$;
