-- 회원 간 결제 종료 + 사업자 구독 (월 3만 원, 부가세 별도, 계좌이체만)
--   1) 회원 간 거래는 채팅으로 정하고 당사자끼리 직접 거래. PG(나이스페이먼츠)는 더 이상 쓰지 않음
--   2) 사업자 인증을 한 회원이 물건을 팔려면 구독 필요. 첫 달 무료(처음 올린 날부터 30일), 개인은 무료로 5개까지
--      약관의 '불리한 변경 30일 전 공지' 때문에 billing_settings.seller_plan_from(2027-02-01) 전에는 모두 무료
--   3) 물건마다 부가세 포함/별도, 세금계산서 발행 가능 여부 (사업자만)
--   4) 구독 하나로: 구해요 견적 무제한. 비즈 플랜은 새로 팔지 않음
--   20261215_rfq_offer_deal.sql 다음에 실행. 여러 번 실행해도 안전

-- 1) 회원 간 결제 끄기 ---------------------------------------------------------------------
create or replace function public.pay_seller_ok(p_seller uuid)
returns boolean language sql stable security definer set search_path = public as $$ select false; $$;
revoke execute on function public.pay_seller_ok(uuid) from anon, authenticated, public;
grant execute on function public.pay_seller_ok(uuid) to service_role;

create or replace function public.get_pay_sellers(p_ids uuid[])
returns table (id uuid) language sql stable security definer set search_path = public as $$ select null::uuid where false; $$;
grant execute on function public.get_pay_sellers(uuid[]) to anon, authenticated;

-- 결제하지 않고 남은 주문서만 취소 (돈이 오간 주문이나 입금 대기 가상계좌는 건드리지 않음)
update public.market_orders set status = 'canceled' where status = 'pending' and paid_at is null and vbank_number is null;

-- 2) 사업자 구독 (회원 단위) ------------------------------------------------------------------
alter table public.billing_settings add column if not exists seller_plan_from timestamptz not null default '2027-02-01 00:00+09';
comment on column public.billing_settings.seller_plan_from is '이 시각 전에 시작한 무료 기간은 최소한 이때까지 이어짐';

create table if not exists public.seller_plans (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  trial_until timestamptz,     -- 첫 달 무료가 끝나는 시각 (한 번만)
  paid_until timestamptz,      -- 돈을 낸 구독이 끝나는 시각
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.seller_plans enable row level security;
drop policy if exists seller_plans_own on public.seller_plans;
create policy seller_plans_own on public.seller_plans for select to authenticated using (profile_id = auth.uid());
revoke all on public.seller_plans from anon, authenticated;
grant select on public.seller_plans to authenticated;
grant all on public.seller_plans to service_role;

create or replace function public.start_seller_trial(p_uid uuid)
returns void language sql security definer set search_path = public as $$
  insert into seller_plans (profile_id, trial_until)
  values (p_uid, greatest(now() + interval '30 days', (select seller_plan_from from billing_settings where id = 1)))
  on conflict (profile_id) do update set trial_until = excluded.trial_until, updated_at = now() where seller_plans.trial_until is null;
$$;
revoke execute on function public.start_seller_trial(uuid) from anon, authenticated, public;

create or replace function public.trial_until(p_uid uuid)
returns timestamptz language sql stable security definer set search_path = public as $$
  select trial_until from seller_plans where profile_id = p_uid;
$$;
revoke execute on function public.trial_until(uuid) from anon, authenticated, public;

-- 구독 혜택이 끝나는 시각: 무료 기간, 구독, 친구 초대 보상 중 가장 늦은 것
create or replace function public.seller_until(p_uid uuid)
returns timestamptz language sql stable security definer set search_path = public as $$
  select greatest((select greatest(trial_until, paid_until) from seller_plans where profile_id = p_uid),
                  (select max(greatest(premium_until, plan_until)) from businesses where owner_id = p_uid and status = 'active'));
$$;
revoke execute on function public.seller_until(uuid) from anon, authenticated, public;

create or replace function public.biz_tier(p_uid uuid)
returns text language sql stable security definer set search_path = public as $$
  select case when seller_until(p_uid) > now() then 'pro' else 'free' end;
$$;
revoke execute on function public.biz_tier(uuid) from anon, authenticated, public;

create or replace function public.plan_limit(p_tier text, p_kind text)
returns integer language sql immutable as $$
  select case when p_kind = 'sell' then offer_daily_limit()   -- 매입 제안: 플랜과 상관없이 하루 3건
    when p_tier in ('pro', 'biz') then -1 else 3 end;          -- 견적: 구독이면 무제한, 아니면 30일 3건
$$;

update public.billing_products set name = replace(name, '프로 플랜', '사업자 구독') where tier = 'pro';
update public.billing_products set active = false where tier = 'biz';

-- 3) 물건: 판매자 구분·부가세·세금계산서 ---------------------------------------------------------
alter table public.products add column if not exists seller_type text;
alter table public.products add column if not exists price_vat text;
alter table public.products add column if not exists tax_invoice boolean;
alter table public.products add column if not exists plan_hidden boolean not null default false;
alter table public.products drop constraint if exists products_seller_type_check;
alter table public.products add constraint products_seller_type_check check (seller_type is null or seller_type in ('personal', 'business'));
alter table public.products drop constraint if exists products_price_vat_check;
alter table public.products add constraint products_price_vat_check check (price_vat is null or price_vat in ('included', 'excluded'));
comment on column public.products.price_vat is 'included 부가세 포함 | excluded 부가세 별도 (사업자 물건만, 모르면 null)';
comment on column public.products.plan_hidden is '사업자 구독이 끝나 잠시 숨긴 물건 (서버만 바꿈)';

create or replace function public.personal_sell_limit()
returns integer language sql immutable as $$ select 5; $$;

create or replace function public.products_plan_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare biz boolean; opening boolean;
begin
  if current_setting('ps.internal', true) = '1' then return new; end if;
  new.plan_hidden := case when tg_op = 'UPDATE' then old.plan_hidden else false end;
  biz := exists (select 1 from business_verifications where profile_id = new.seller_profile_id);
  if not biz and new.seller_type = 'business' and (tg_op = 'INSERT' or old.seller_type is distinct from 'business') then
    raise exception 'need_verify';
  end if;
  -- 사업자 인증을 한 회원의 물건은 항상 사업자 물건
  if new.status = 'sold' then new.plan_hidden := false; end if;
  new.seller_type := case when biz then 'business' else 'personal' end;
  if not biz then new.price_vat := null; new.tax_invoice := null; end if;

  opening := new.status in ('selling', 'reserved') and (tg_op = 'INSERT' or old.status not in ('selling', 'reserved'));
  if opening and auth.uid() = new.seller_profile_id then
    if biz then
      perform start_seller_trial(new.seller_profile_id);
      if coalesce(seller_until(new.seller_profile_id), '-infinity') <= now() then raise exception 'need_plan'; end if;
      new.plan_hidden := false;
    else
      perform pg_advisory_xact_lock(hashtext('sell:' || new.seller_profile_id::text));
      if (select count(*) from products where seller_profile_id = new.seller_profile_id and status in ('selling', 'reserved') and id <> new.id) >= personal_sell_limit() then
        raise exception 'personal_limit';
      end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists products_plan_guard on public.products;
create trigger products_plan_guard before insert or update of status, seller_type, price_vat, tax_invoice, plan_hidden, seller_profile_id on public.products
  for each row execute function public.products_plan_guard();

-- 숨긴 물건은 주인과 운영자만 봄
drop policy if exists products_select_public on public.products;
create policy products_select_public on public.products for select using (
  (status <> 'deleted' and not plan_hidden) or seller_profile_id = auth.uid() or (company_id is not null and is_company_member(company_id)));

-- 구독 상태에 맞춰 물건 숨기기/다시 보이기 (p_uid null = 모두, 1시간마다)
create or replace function public.refresh_seller_products(p_uid uuid default null)
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  -- 인증 전에 올린 물건이 있는 사업자도 첫 달 무료부터
  perform start_seller_trial(v.profile_id) from business_verifications v
   where (p_uid is null or v.profile_id = p_uid)
     and not exists (select 1 from seller_plans s where s.profile_id = v.profile_id and s.trial_until is not null)
     and exists (select 1 from products p where p.seller_profile_id = v.profile_id and p.status in ('selling', 'reserved'));
  perform set_config('ps.internal', '1', true);
  update products p set seller_type = 'business', plan_hidden = (x.hide and p.status in ('selling', 'reserved'))
    from (select v.profile_id, coalesce(seller_until(v.profile_id), '-infinity') <= now() as hide from business_verifications v
           where p_uid is null or v.profile_id = p_uid) x
   where p.seller_profile_id = x.profile_id and p.status <> 'deleted'
     and (p.plan_hidden is distinct from (x.hide and p.status in ('selling', 'reserved')) or p.seller_type is distinct from 'business');
  get diagnostics n = row_count;
  perform set_config('ps.internal', '', true);
  return n;
end $$;
revoke execute on function public.refresh_seller_products(uuid) from anon, authenticated, public;
grant execute on function public.refresh_seller_products(uuid) to service_role;

-- 구독 기간을 업체 소개의 노출 혜택과 물건에 반영
create or replace function public.sync_seller_plan(p_uid uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s seller_plans;
begin
  select * into s from seller_plans where profile_id = p_uid;
  if not found then return; end if;
  perform set_config('ps.internal', '1', true);
  update businesses set plan_tier = case when s.paid_until > now() then 'pro' end,
         plan_until = case when s.paid_until > now() then s.paid_until end,
         premium_until = greatest(premium_until, s.trial_until, s.paid_until)
   where owner_id = p_uid and status = 'active';
  perform set_config('ps.internal', '', true);
  perform refresh_seller_products(p_uid);
end $$;
revoke execute on function public.sync_seller_plan(uuid) from anon, authenticated, public;

-- 4) 화면용: 내가 지금 물건을 올릴 수 있는지 ------------------------------------------------------
create or replace function public.my_seller()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); biz boolean; u timestamptz; s seller_plans; n integer;
begin
  if me is null then return null; end if;
  biz := exists (select 1 from business_verifications where profile_id = me);
  select * into s from seller_plans where profile_id = me;
  u := seller_until(me);
  select count(*) into n from products where seller_profile_id = me and status in ('selling', 'reserved');
  return jsonb_build_object('business', biz, 'selling', n, 'limit', case when biz then null else personal_sell_limit() end,
    'until', case when u > now() then u end, 'paid', coalesce(s.paid_until > now(), false),
    'can_sell', case when biz then s.trial_until is null or coalesce(u > now(), false) else n < personal_sell_limit() end);
end $$;
revoke execute on function public.my_seller() from anon, public;
grant execute on function public.my_seller() to authenticated;

-- 5) 업체 소개·주문·환불·알림: 회원 단위 구독에 맞춤 (20261127_billing.sql 의 함수를 고침) ---------------------
create or replace function public.businesses_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare s seller_plans;
begin
  if current_setting('ps.internal', true) is distinct from '1' then
    if tg_op = 'INSERT' then
      new.like_count := 0; new.view_count := 0; new.report_count := 0;
      new.status := 'active'; new.hidden_reason := null; new.bumped_at := now(); new.created_at := now();
      -- 첫 달 무료는 처음 물건이나 업체 소개를 올린 날부터. 구독 중이면 그 혜택을 이어받음
      perform start_seller_trial(new.owner_id);
      select * into s from seller_plans where profile_id = new.owner_id;
      new.premium_until := case when greatest(s.trial_until, s.paid_until) > now() then greatest(s.trial_until, s.paid_until) end;
      new.plan_tier := case when s.paid_until > now() then 'pro' end;
      new.plan_until := case when s.paid_until > now() then s.paid_until end;
    else
      new.like_count := old.like_count; new.view_count := old.view_count; new.report_count := old.report_count;
      new.bumped_at := old.bumped_at; new.created_at := old.created_at; new.owner_id := old.owner_id;
      new.hidden_reason := old.hidden_reason;
      new.premium_until := old.premium_until;
      new.plan_tier := old.plan_tier; new.plan_until := old.plan_until;
      if old.status = 'hidden' and new.status = 'active' then new.status := 'hidden'; end if;
    end if;
  end if;
  return new;
end $$;

create or replace function public.create_billing_order(p_product text, p_business_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare me uuid := auth.uid(); p billing_products; v business_verifications; b businesses; o billing_orders; em text; days integer;
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  select * into p from billing_products where code = p_product and active and kind in ('plan', 'pack') and supply_amount > 0;
  if not found then return jsonb_build_object('error', 'bad_product'); end if;
  -- 세금계산서를 받을 사업자 정보
  select * into v from business_verifications where profile_id = me;
  if not found then return jsonb_build_object('error', 'need_verify'); end if;
  -- 구독은 회원(사업자) 단위라 업체 소개가 없어도 살 수 있음
  select * into b from businesses where owner_id = me and status = 'active'
   order by (id = p_business_id) desc nulls last, premium_until desc nulls last, created_at limit 1;
  -- 같은 상품을 이미 주문하고 입금 기다리는 중이면 그 주문을 그대로
  select * into o from billing_orders
   where profile_id = me and product_code = p.code and status = 'pending' and expires_at > now()
   order by created_at desc limit 1;
  if found then return jsonb_build_object('order', order_json(o), 'existing', true); end if;
  if (select count(*) from billing_orders where profile_id = me and status = 'pending' and expires_at > now()) >= 3 then
    return jsonb_build_object('error', 'too_many');
  end if;
  select email into em from auth.users where id = me;
  select pay_days into days from billing_settings where id = 1;
  insert into billing_orders (order_no, profile_id, business_id, product_code, item_name, supply_amount, vat_amount, total_amount, depositor_code, expires_at,
    buyer_corp_num, buyer_corp_name, buyer_ceo, buyer_addr, buyer_biz_type, buyer_biz_item, buyer_email)
  values (new_order_no(), me, b.id, p.code, p.name,
    p.supply_amount, p.supply_amount / 10, p.supply_amount + p.supply_amount / 10, new_depositor_code(), now() + make_interval(days => coalesce(days, 3)),
    regexp_replace(v.biz_reg_no, '[^0-9]', '', 'g'), v.company_name, coalesce(v.ceo_name, ''), coalesce(v.address, ''), coalesce(v.biz_type, ''), coalesce(v.biz_item, ''), coalesce(em, ''))
  returning * into o;
  return jsonb_build_object('order', order_json(o));
end $$;
revoke execute on function public.create_billing_order(text, uuid) from anon, public;
grant execute on function public.create_billing_order(text, uuid) to authenticated;

create or replace function public.apply_billing_order(p_order uuid, p_deposit bigint)
returns text language plpgsql security definer set search_path = public as $$
declare o billing_orders; p billing_products; s seller_plans; base timestamptz; till timestamptz; ap jsonb := '{}'::jsonb;
begin
  select * into o from billing_orders where id = p_order for update;
  if not found then return 'not_found'; end if;
  if o.status not in ('pending', 'expired') then return 'already'; end if;
  select * into p from billing_products where code = o.product_code;
  if p.kind = 'plan' then
    if o.profile_id is not null then
      insert into seller_plans (profile_id) values (o.profile_id) on conflict (profile_id) do nothing;
      select * into s from seller_plans where profile_id = o.profile_id for update;
      -- 무료 기간이나 구독이 남았으면 그 끝에서 이어짐
      base := greatest(now(), s.trial_until, s.paid_until);
      till := base + make_interval(months => p.months);
      update seller_plans set paid_until = till, updated_at = now() where profile_id = o.profile_id;
      perform sync_seller_plan(o.profile_id);
      ap := jsonb_build_object('tier', p.tier, 'months', p.months, 'from', base, 'until', till);
    end if;
  elsif p.kind = 'pack' and o.profile_id is not null then
    if p.quote_credits > 0 then perform add_credits(o.profile_id, 'quote', p.quote_credits, 'purchase', o.id, null); end if;
    if p.offer_credits > 0 then perform add_credits(o.profile_id, 'offer', p.offer_credits, 'purchase', o.id, null); end if;
    ap := jsonb_build_object('quote', p.quote_credits, 'offer', p.offer_credits);
  elsif p.kind = 'ad' and o.ad_campaign_id is not null then
    update ad_campaigns set status = 'active' where id = o.ad_campaign_id and status in ('draft', 'paused');
    ap := jsonb_build_object('ad_campaign_id', o.ad_campaign_id);
  end if;
  update billing_orders set status = 'paid', paid_at = now(), deposit_id = p_deposit, applied = ap, invoice_status = 'pending', updated_at = now()
   where id = o.id;
  if p_deposit is not null then
    update bank_deposits set status = 'matched', order_id = o.id where id = p_deposit;
  end if;
  return 'ok';
end $$;
revoke execute on function public.apply_billing_order(uuid, bigint) from anon, authenticated, public;

create or replace function public.admin_refund_order(p_order uuid, p_supply integer)
returns text language plpgsql security definer set search_path = public as $$
declare old_until timestamptz; new_until timestamptz; o billing_orders; p billing_products; till timestamptz; frm timestamptz; cut integer; monthly integer;
begin
  if not is_app_admin() then return 'forbidden'; end if;
  select * into o from billing_orders where id = p_order for update;
  if not found or o.status <> 'paid' then return 'not_paid'; end if;
  if p_supply is null or p_supply <= 0 or p_supply > o.supply_amount then return 'bad_amount'; end if;
  select * into p from billing_products where code = o.product_code;
  if p.kind = 'plan' and o.profile_id is not null then
    frm := (o.applied->>'from')::timestamptz; till := (o.applied->>'until')::timestamptz;
    if p_supply >= o.supply_amount then
      cut := p.months;
    else
      select supply_amount into monthly from billing_products where code = p.tier || '_1';
      cut := least(p.months, floor(p_supply::numeric / greatest(coalesce(monthly, 1), 1))::integer);
    end if;
    select paid_until into old_until from seller_plans where profile_id = o.profile_id for update;
    update seller_plans set paid_until = greatest(now(), paid_until - make_interval(months => cut)), updated_at = now()
     where profile_id = o.profile_id and paid_until is not null returning paid_until into new_until;
    -- 구독으로 늘어난 노출 혜택도 같이 줄임 (친구 초대 보상으로 더 길어진 것은 그대로)
    perform set_config('ps.internal', '1', true);
    update businesses set premium_until = greatest(new_until, (select trial_until from seller_plans where profile_id = o.profile_id))
     where owner_id = o.profile_id and premium_until = old_until;
    perform set_config('ps.internal', '', true);
    perform sync_seller_plan(o.profile_id);
  elsif p.kind = 'pack' and o.profile_id is not null then
    cut := ceil(greatest(p.quote_credits, p.offer_credits) * p_supply::numeric / o.supply_amount)::integer;
    if p.quote_credits > 0 then perform add_credits(o.profile_id, 'quote', -cut, 'refund', o.id, null); end if;
    if p.offer_credits > 0 then perform add_credits(o.profile_id, 'offer', -cut, 'refund', o.id, null); end if;
  elsif p.kind = 'ad' and o.ad_campaign_id is not null and p_supply >= o.supply_amount then
    update ad_campaigns set status = 'ended' where id = o.ad_campaign_id;
  end if;
  -- 세금계산서: 이미 발행했으면 수정세금계산서(환불분)를 발행 대기로. 발행 전이면 전액 환불은 발행 안 함, 일부 환불은 남은 금액으로 발행
  update billing_orders set status = 'refunded', refund_supply = p_supply, refund_amount = p_supply + p_supply / 10, refunded_at = now(),
    refund_invoice_status = case when invoice_status = 'issued' then 'pending' else null end,
    invoice_status = case when invoice_status <> 'issued' and p_supply >= supply_amount then 'canceled' else invoice_status end,
    updated_at = now()
   where id = o.id;
  return 'ok';
end $$;

create or replace function public.my_billing()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); tier text; tu timestamptz; qb record; qs record;
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  tier := biz_tier(me);
  tu := trial_until(me);
  select * into qb from rfq_quota(me, 'buy');
  select * into qs from rfq_quota(me, 'sell');
  return jsonb_build_object(
    'tier', tier,
    'trial_until', case when tu > now() then tu end,
    'trial_used', exists (select 1 from seller_plans where profile_id = me and trial_until is not null),
    'paid_until', (select paid_until from seller_plans where profile_id = me and paid_until > now()),
    'seller_until', case when seller_until(me) > now() then seller_until(me) end,
    'verified', exists (select 1 from business_verifications where profile_id = me),
    'credits', jsonb_build_object(
      'quote', coalesce((select quote_credits from credit_wallets where profile_id = me), 0),
      'offer', coalesce((select offer_credits from credit_wallets where profile_id = me), 0)),
    'usage', jsonb_build_object(
      'buy', case when qb.business_id is null then null else jsonb_build_object('left', qb.left_count, 'limit', qb.plan_limit) end,
      'sell', case when qs.business_id is null then null else jsonb_build_object('left', qs.left_count, 'limit', qs.plan_limit) end),
    'businesses', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'plan_tier', case when b.plan_until > now() then b.plan_tier end,
        'plan_until', case when b.plan_until > now() then b.plan_until end, 'premium_until', case when b.premium_until > now() then b.premium_until end) order by b.created_at)
      from businesses b where b.owner_id = me and b.status = 'active'), '[]'::jsonb),
    'orders', coalesce((select jsonb_agg(order_json(o) order by o.created_at desc) from billing_orders o
      where o.id in (select x.id from billing_orders x where x.profile_id = me order by x.created_at desc limit 30)), '[]'::jsonb));
end $$;

create or replace function public.journey_candidates(p_journey text)
returns table (profile_id uuid, ref text, email text, ads_push boolean, ads_email boolean, info_email boolean, data jsonb)
language sql stable security definer set search_path = public, auth as $$
  with c as (
    -- 가입 다음 날, 아직 진단·지원사업 알림을 안 했으면: 30초 진단 안내 (정보성: 서비스 이용 안내)
    select u.id as pid, 'signup' as ref, '{}'::jsonb as data
      from auth.users u
     where p_journey = 'welcome_diagnose'
       and u.created_at between now() - interval '48 hours' and now() - interval '24 hours'
       and not exists (select 1 from company_profiles cp where cp.profile_id = u.id)
       and not exists (select 1 from support_alerts sa where sa.profile_id = u.id)
    union all
    -- 물건 올리고 3일 / 7일 동안 채팅 0건 (정보성: 내 물건)
    select p.seller_profile_id, p.id::text,
           jsonb_build_object('product_id', p.id, 'title', p.title, 'price', p.price, 'days', case when p_journey = 'product_stale_3' then 3 else 7 end)
      from products p
     where p_journey in ('product_stale_3', 'product_stale_7')
       and p.status = 'selling' and coalesce(p.inquiry_count, 0) = 0
       and p.created_at between now() - make_interval(days => case when p_journey = 'product_stale_3' then 3 else 7 end) - interval '1 day'
                            and now() - make_interval(days => case when p_journey = 'product_stale_3' then 3 else 7 end)
    union all
    -- 업체 주간 리포트 (월요일만, 서버가 요일을 봄): 지난 기록 대비 조회수 (정보성: 내 업체)
    select b.owner_id, b.id::text || ':' || to_char(now() at time zone 'Asia/Seoul', 'IYYY-IW'),
           jsonb_build_object('business_id', b.id, 'name', b.name, 'views_total', b.view_count,
             'views_week', b.view_count - s.view_count,
             'premium', coalesce(b.premium_until > now(), false))
      from businesses b
      left join lateral (select view_count from biz_view_snapshots x where x.business_id = b.id
                          and x.taken_on < (now() at time zone 'Asia/Seoul')::date order by taken_on desc limit 1) s on true
     where p_journey = 'biz_weekly' and b.status = 'active' and s.view_count is not null
    union all
    -- 플랜·무료 혜택이 3일 안에 끝남 (정보성: 내가 쓰는 유료 서비스). 이미 연장 주문을 넣었으면 보내지 않음
    select b.owner_id, b.id::text || ':' || to_char(b.premium_until, 'YYYY-MM-DD'),
           jsonb_build_object('business_id', b.id, 'name', b.name, 'until', to_char(b.premium_until at time zone 'Asia/Seoul', 'FMMM월 FMDD일'),
             'paid', coalesce(b.plan_until >= b.premium_until, false),
             'tier', case when b.plan_until >= b.premium_until then b.plan_tier end)
      from businesses b
     where p_journey = 'premium_expiring' and b.status = 'active'
       and b.premium_until between now() and now() + interval '3 days'
       and not exists (select 1 from billing_orders o where o.profile_id = b.owner_id and o.status = 'pending' and o.expires_at > now())
    union all
    -- 업체 소개 없이 물건만 파는 사업자: 무료 기간·구독이 3일 안에 끝남
    select s.profile_id, 'seller:' || to_char(e.until, 'YYYY-MM-DD'),
           jsonb_build_object('name', v.company_name, 'until', to_char(e.until at time zone 'Asia/Seoul', 'FMMM월 FMDD일'),
             'paid', coalesce(s.paid_until >= e.until, false), 'tier', 'pro')
      from seller_plans s
      join business_verifications v on v.profile_id = s.profile_id
      cross join lateral (select greatest(s.trial_until, s.paid_until) as until) e
     where p_journey = 'premium_expiring' and e.until between now() and now() + interval '3 days'
       and not exists (select 1 from businesses b where b.owner_id = s.profile_id and b.status = 'active')
       and not exists (select 1 from billing_orders o where o.profile_id = s.profile_id and o.status = 'pending' and o.expires_at > now())
    union all
    -- 플랜이 없는 업체가 조회 30회 넘음, 등록 7일 지남: 플랜 권유 (광고성, 30일에 한 번)
    select b.owner_id, b.id::text || ':' || to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM'),
           jsonb_build_object('business_id', b.id, 'name', b.name, 'views_total', b.view_count)
      from businesses b
     where p_journey = 'biz_upsell' and b.status = 'active'
       and coalesce(b.premium_until, '-infinity') < now() and b.view_count >= 30
       and b.created_at < now() - interval '7 days'
       and not exists (select 1 from journey_sends j where j.profile_id = b.owner_id and j.journey = 'biz_upsell' and j.sent_at > now() - interval '30 days')
    union all
    -- 마지막 방문이 30~37일 전: 그동안 새 지원사업 수 (광고성, 그 달 한 번)
    select e.pid, to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM'),
           jsonb_build_object('new_programs', (select count(*) from support_programs sp where sp.posted_at > e.last_at))
      from (select me.profile_id as pid, max(me.created_at) as last_at
              from marketing_events me where me.profile_id is not null group by me.profile_id) e
     where p_journey = 'dormant_30' and e.last_at between now() - interval '37 days' and now() - interval '30 days'
    union all
    -- 광고 수신 동의 2년 재확인 (정보통신망법 제50조 제8항, 23개월째에 알림)
    select mc.profile_id, to_char(mc.agreed_at, 'YYYY-MM-DD'),
           jsonb_build_object('agreed_on', to_char(mc.agreed_at at time zone 'Asia/Seoul', 'YYYY년 FMMM월 FMDD일'),
             'push', mc.ads_push, 'email', mc.ads_email)
      from marketing_consents mc
     where p_journey = 'consent_reconfirm' and (mc.ads_push or mc.ads_email)
       and mc.agreed_at < now() - interval '23 months' and mc.reconfirmed_at is null
    union all
    -- 매주 월요일 지원사업 브리핑 (서버가 요일을 봄): 마감 알림을 켰거나 진단을 한 사람에게, 그 사람 지역(+전국) 기준 이번 주 마감 공고 (정보성: 본인이 요청한 알림)
    select w.pid, to_char(now() at time zone 'Asia/Seoul', 'IYYY-IW'),
           jsonb_build_object('count', s.cnt, 'top', s.top, 'region', case when cardinality(w.regions) = 1 then w.regions[1] else null end)
      from (select sa.profile_id as pid, sa.regions from support_alerts sa
            union all
            select cp.profile_id, array[cp.region] from company_profiles cp
             where not exists (select 1 from support_alerts sa2 where sa2.profile_id = cp.profile_id)) w
      cross join lateral (
        select count(*)::integer as cnt, (array_agg(sp.title order by sp.apply_end, sp.posted_at desc))[1] as top
          from support_programs sp
         where sp.apply_end between (now() at time zone 'Asia/Seoul')::date and (now() at time zone 'Asia/Seoul')::date + 7
           and (cardinality(w.regions) = 0 or sp.region = '전국' or sp.region = any(w.regions))) s
     where p_journey = 'weekly_briefing' and s.cnt > 0
  )
  select c.pid, c.ref, u.email, coalesce(mc.ads_push, false), coalesce(mc.ads_email, false), coalesce(mc.info_email, true), c.data
    from c
    join auth.users u on u.id = c.pid
    join profiles pr on pr.id = c.pid
    left join marketing_consents mc on mc.profile_id = c.pid
   limit 5000;
$$;
revoke execute on function public.journey_candidates(text) from anon, authenticated, public;
grant execute on function public.journey_candidates(text) to service_role;

-- 6) 지금 회원 옮기기 ------------------------------------------------------------------------
-- 이미 돈을 낸 플랜이 있으면 구독으로
insert into public.seller_plans (profile_id, paid_until)
select owner_id, max(plan_until) from public.businesses where plan_until > now() group by owner_id
on conflict (profile_id) do nothing;
-- 업체 소개나 판매 중인 물건이 있는 사업자는 무료 기간 시작 (2027-02-01 까지)
select public.start_seller_trial(v.profile_id) from public.business_verifications v
 where exists (select 1 from public.businesses b where b.owner_id = v.profile_id and b.status = 'active')
    or exists (select 1 from public.products p where p.seller_profile_id = v.profile_id and p.status in ('selling', 'reserved'));
select public.sync_seller_plan(profile_id) from public.seller_plans;
select public.refresh_seller_products();

select cron.unschedule('seller-plan-refresh') where exists (select 1 from cron.job where jobname = 'seller-plan-refresh');
select cron.schedule('seller-plan-refresh', '7 * * * *', 'select public.refresh_seller_products()');
