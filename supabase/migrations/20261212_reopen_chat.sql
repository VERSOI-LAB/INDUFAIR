-- 채팅 다시 열기
-- 운영 DB에서 chats·messages 권한과 정책, 채팅 함수가 빠져 있어 상품 '문의하기'가 동작하지 않았음.
-- 이전 마이그레이션(20261002_*, 20261112_chat_push, 20261115_*)에서 정한 그대로 되살리고,
-- 채팅을 모두 지우도록 걸려 있던 예약 작업(purge-old-chats)은 끔.

-- 1) 권한 ---------------------------------------------------------------------
grant select, insert on public.chats, public.messages to authenticated;
grant all on public.chats, public.messages to service_role;

-- 2) 정책 ---------------------------------------------------------------------
drop policy if exists chats_select_member on public.chats;
create policy chats_select_member on public.chats for select to authenticated
  using (auth.uid() in (buyer_id, seller_id));

drop policy if exists chats_insert_buyer on public.chats;
create policy chats_insert_buyer on public.chats for insert to authenticated
  with check (
    buyer_id = auth.uid() and (
      (product_id is not null and exists (select 1 from public.products p where p.id = product_id and p.seller_profile_id = seller_id and p.status <> 'deleted'))
      or (business_id is not null and exists (select 1 from public.businesses b where b.id = business_id and b.owner_id = seller_id and b.status = 'active'))
    )
  );

drop policy if exists messages_select_member on public.messages;
create policy messages_select_member on public.messages for select to authenticated
  using (exists (select 1 from public.chats c where c.id = chat_id and auth.uid() in (c.buyer_id, c.seller_id)));

drop policy if exists messages_insert_member on public.messages;
create policy messages_insert_member on public.messages for insert to authenticated
  with check (
    sender_id = auth.uid()
    and read_at is null
    and exists (
      select 1 from public.chats c
      where c.id = chat_id and auth.uid() in (c.buyer_id, c.seller_id)
        and not public.is_blocked_between(c.buyer_id, c.seller_id)
    )
  );

-- 3) 읽음 처리 ----------------------------------------------------------------
create or replace function public.mark_chat_read(p_chat_id uuid)
returns void language sql security definer set search_path = public as $$
  update public.messages m set read_at = now()
  from public.chats c
  where m.chat_id = p_chat_id and c.id = m.chat_id
    and auth.uid() in (c.buyer_id, c.seller_id)
    and m.sender_id <> auth.uid() and m.read_at is null;
$$;
revoke execute on function public.mark_chat_read(uuid) from anon, public;
grant execute on function public.mark_chat_read(uuid) to authenticated;

-- 4) 채팅방 나가기 ------------------------------------------------------------
alter table public.chats add column if not exists buyer_left_at timestamptz;
alter table public.chats add column if not exists seller_left_at timestamptz;

create or replace function public.leave_chat(p_chat_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); c record;
begin
  if me is null then return 'login'; end if;
  select id, buyer_id, seller_id into c from chats where id = p_chat_id;
  if c.id is null or me not in (c.buyer_id, c.seller_id) then return 'not_found'; end if;
  if me = c.buyer_id then update chats set buyer_left_at = now() where id = c.id;
  else update chats set seller_left_at = now() where id = c.id; end if;
  update messages set read_at = now() where chat_id = c.id and sender_id <> me and read_at is null;
  return 'ok';
end $$;
revoke execute on function public.leave_chat(uuid) from anon, public;
grant execute on function public.leave_chat(uuid) to authenticated;

-- 5) 바로 채팅 시작 -----------------------------------------------------------
create or replace function public.start_direct_chat(p_other uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  cid uuid;
begin
  if me is null then return jsonb_build_object('error', 'login'); end if;
  if p_other is null or p_other = me then return jsonb_build_object('error', 'self'); end if;
  if not exists (select 1 from profiles where id = p_other) then return jsonb_build_object('error', 'not_found'); end if;
  if is_blocked_between(me, p_other) then return jsonb_build_object('error', 'blocked'); end if;

  select id into cid from chats
  where product_id is null and business_id is null
    and least(buyer_id, seller_id) = least(me, p_other) and greatest(buyer_id, seller_id) = greatest(me, p_other);
  if cid is null then
    insert into chats (buyer_id, seller_id) values (me, p_other)
    on conflict do nothing returning id into cid;
    if cid is null then
      select id into cid from chats
      where product_id is null and business_id is null
        and least(buyer_id, seller_id) = least(me, p_other) and greatest(buyer_id, seller_id) = greatest(me, p_other);
    end if;
  end if;
  return jsonb_build_object('id', cid);
end $$;
revoke execute on function public.start_direct_chat(uuid) from anon, public;
grant execute on function public.start_direct_chat(uuid) to authenticated;

-- 6) 새 메시지 알림 -----------------------------------------------------------
create or replace function public.on_message_push()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform net.http_post(
    url := 'https://rqjfergjfhcrcuvfuhkm.supabase.co/functions/v1/chat-push',
    headers := '{"Content-Type": "application/json"}'::jsonb,
    body := jsonb_build_object('message_id', new.id)
  );
  return null;
exception when others then
  return null; -- 알림이 실패해도 메시지는 저장
end $$;
drop trigger if exists messages_push on public.messages;
create trigger messages_push after insert on public.messages
  for each row execute function public.on_message_push();

-- 7) 실시간 -------------------------------------------------------------------
do $$ begin
  begin alter publication supabase_realtime add table public.messages; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.chats; exception when duplicate_object then null; end;
end $$;
alter table public.messages replica identity full;

-- 8) 채팅 전체 삭제 예약 끄기 -------------------------------------------------
do $$ begin
  if exists (select 1 from cron.job where jobname = 'purge-old-chats') then
    perform cron.unschedule('purge-old-chats');
  end if;
end $$;
drop function if exists public.purge_old_chats();
