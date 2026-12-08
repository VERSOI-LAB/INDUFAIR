-- 채팅 없애기 + 상품 문의(Q&A) + 안전결제(결제하기) 다시 켜기 (2026-12, 토스페이먼츠 입점 보완)
--   토스페이먼츠: 회원 간 채팅이 있는 서비스는 입점 불가, 상품은 정찰제로 '결제하기'·결제창이 보여야 함
--   1) 채팅: 회원 화면에서 읽기·쓰기 모두 막음 (chats/messages 는 회사만 분쟁 확인용으로 보관하다가 2027-06-08 에 자동 삭제)
--   2) 상품 문의: 물건마다 게시판형 Q&A. 구매자가 묻고 판매자가 답함. 비밀 문의 가능
--      연락처·메신저 아이디·계좌·직거래·가격 흥정 문구는 저장하지 않음 (거래는 물건에 적힌 가격으로 '결제하기')
--   3) 안전결제: 20261124_safe_pay_off.sql 로 막아 둔 두 함수를 20261112_pay_sellers.sql 그대로 되돌림
--   알림: 새 문의 → 판매자, 답변 → 문의한 사람. Edge Function qna-push (Verify JWT 끔, 채팅 알림과 같은 VAPID 비밀값)

-- 1) 채팅 끄기 ------------------------------------------------------------------
revoke all on public.chats, public.messages from anon, authenticated;
drop policy if exists chats_select_member on public.chats;
drop policy if exists chats_insert_buyer on public.chats;
drop policy if exists chats_insert_member on public.chats;
drop policy if exists messages_select_member on public.messages;
drop policy if exists messages_insert_member on public.messages;
drop trigger if exists messages_push on public.messages;
do $$ begin
  begin alter publication supabase_realtime drop table public.messages; exception when others then null; end;
  begin alter publication supabase_realtime drop table public.chats; exception when others then null; end;
end $$;
drop function if exists public.start_direct_chat(uuid);
drop function if exists public.leave_chat(uuid);
drop function if exists public.mark_chat_read(uuid);
drop function if exists public.on_message_push();

-- 남은 채팅 기록은 2027-06-08 이후 첫 새벽에 지움 (개인정보처리방침에 적은 날짜)
create or replace function public.purge_old_chats()
returns void language plpgsql security definer set search_path = public as $$
begin
  if now() >= timestamptz '2027-06-08 00:00+09' then
    delete from public.messages;
    delete from public.chats;
    perform cron.unschedule('purge-old-chats');
  end if;
end $$;
revoke execute on function public.purge_old_chats() from public, anon, authenticated;
do $$ begin perform cron.unschedule('purge-old-chats'); exception when others then null; end $$;
select cron.schedule('purge-old-chats', '30 18 * * *', $$ select public.purge_old_chats(); $$);

-- 2) 상품 문의 ------------------------------------------------------------------
create table if not exists public.product_questions (
  id bigint generated always as identity primary key,
  product_id uuid not null references public.products(id) on delete cascade,
  asker_id uuid not null references public.profiles(id) on delete cascade,
  seller_id uuid not null references public.profiles(id) on delete cascade,
  question text not null check (length(question) between 2 and 500),
  is_secret boolean not null default false,
  answer text check (answer is null or length(answer) between 1 and 1000),
  answered_at timestamptz,
  answer_seen_at timestamptz,      -- 문의한 사람이 답변을 본 때 (알림 배지)
  hidden boolean not null default false, -- 운영자 숨김
  push_q_at timestamptz,           -- 판매자에게 새 문의 알림 보낸 때
  push_a_at timestamptz,           -- 문의한 사람에게 답변 알림 보낸 때
  created_at timestamptz not null default now(),
  check (asker_id <> seller_id)
);
create index if not exists product_questions_product_idx on public.product_questions (product_id, created_at desc);
create index if not exists product_questions_seller_idx on public.product_questions (seller_id, created_at desc);
create index if not exists product_questions_asker_idx on public.product_questions (asker_id, created_at desc);
alter table public.product_questions enable row level security;
-- 화면은 아래 함수로만 읽고 씀 (비밀 문의를 가리기 위해)
revoke all on public.product_questions from anon, authenticated;
grant select, update on public.product_questions to service_role;

-- 문의 수 = 상품의 inquiry_count (예전 채팅 수 자리)
create or replace function public.on_new_product_question()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  update public.products set inquiry_count = inquiry_count + 1 where id = new.product_id;
  return null;
end $$;
drop trigger if exists product_questions_after_insert on public.product_questions;
create trigger product_questions_after_insert after insert on public.product_questions
  for each row execute function public.on_new_product_question();

-- 연락처·외부 거래 유도 문구 검사: null 이면 통과, 아니면 이유 코드
create or replace function public.qna_text_problem(p text)
returns text language sql immutable as $$
  select case
    when p ~ '0\s*1\s*[016789][\s.\-]*\d{3,4}[\s.\-]*\d{4}' or p ~ '0\d{1,2}[\s.\-)]+\d{3,4}[\s.\-]+\d{4}' then 'contact'
    when p ~* '[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}' or p ~* '(https?://|www\.|open\.kakao|\.com|\.co\.kr)' then 'contact'
    when p ~* '(카톡|카카오톡|오픈채팅|오픈톡|텔레그램|라인\s*아이디|문자\s*(주|줘|보내)|연락처|전화번호|번호\s*(주|남겨|알려))' then 'contact'
    when p ~ '\d{2,6}\s*-\s*\d{2,6}\s*-\s*\d{2,8}' or p ~* '(계좌|입금|송금|무통장)' then 'offsite'
    when p ~* '(직거래|네고|에누리|깎아|할인\s*(해|가능|되)|싸게\s*(해|안|되|주))' then 'offsite'
    else null end;
$$;

-- 물건의 문의 목록 (비밀 문의는 문의한 사람·판매자에게만 내용이 보임)
create or replace function public.get_product_questions(p_product uuid)
returns table (id bigint, asker_id uuid, asker_name text, question text, is_secret boolean, answer text,
               answered_at timestamptz, created_at timestamptz, mine boolean, can_answer boolean)
language sql stable security definer set search_path = public as $$
  select q.id, q.asker_id,
         case when q.is_secret and auth.uid() is distinct from q.asker_id and auth.uid() is distinct from q.seller_id then null else pr.name end,
         case when q.is_secret and auth.uid() is distinct from q.asker_id and auth.uid() is distinct from q.seller_id then null else q.question end,
         q.is_secret,
         case when q.is_secret and auth.uid() is distinct from q.asker_id and auth.uid() is distinct from q.seller_id then null else q.answer end,
         q.answered_at, q.created_at,
         auth.uid() is not distinct from q.asker_id,
         auth.uid() is not distinct from q.seller_id
    from product_questions q left join profiles pr on pr.id = q.asker_id
   where q.product_id = p_product and not q.hidden
   order by q.created_at desc
   limit 100;
$$;
grant execute on function public.get_product_questions(uuid) to anon, authenticated;

-- 묻기. 결과: 'ok' | 'login_required' | 'not_found' | 'own_product' | 'blocked' | 'bad_input' | 'contact' | 'offsite' | 'too_many'
create or replace function public.ask_product_question(p_product uuid, p_question text, p_secret boolean)
returns text language plpgsql security definer set search_path = public as $$
declare v record; v_q text := btrim(coalesce(p_question, '')); v_bad text;
begin
  if auth.uid() is null then return 'login_required'; end if;
  select id, seller_profile_id, status into v from products where id = p_product;
  if not found or v.status = 'deleted' then return 'not_found'; end if;
  if v.seller_profile_id = auth.uid() then return 'own_product'; end if;
  if public.is_blocked_between(auth.uid(), v.seller_profile_id) then return 'blocked'; end if;
  if length(v_q) < 2 or length(v_q) > 500 then return 'bad_input'; end if;
  v_bad := public.qna_text_problem(v_q);
  if v_bad is not null then return v_bad; end if;
  if (select count(*) from product_questions where asker_id = auth.uid() and created_at > now() - interval '1 day') >= 20 then return 'too_many'; end if;
  insert into product_questions (product_id, asker_id, seller_id, question, is_secret)
  values (p_product, auth.uid(), v.seller_profile_id, v_q, coalesce(p_secret, false));
  return 'ok';
end $$;
revoke execute on function public.ask_product_question(uuid, text, boolean) from anon, public;
grant execute on function public.ask_product_question(uuid, text, boolean) to authenticated;

-- 판매자 답변(고쳐 쓰기 포함). 결과: 'ok' | 'login_required' | 'not_found' | 'bad_input' | 'contact' | 'offsite'
create or replace function public.answer_product_question(p_id bigint, p_answer text)
returns text language plpgsql security definer set search_path = public as $$
declare v_a text := btrim(coalesce(p_answer, '')); v_bad text;
begin
  if auth.uid() is null then return 'login_required'; end if;
  if length(v_a) < 1 or length(v_a) > 1000 then return 'bad_input'; end if;
  v_bad := public.qna_text_problem(v_a);
  if v_bad is not null then return v_bad; end if;
  update product_questions set answer = v_a, answered_at = now(), answer_seen_at = null
   where id = p_id and seller_id = auth.uid() and not hidden;
  return case when found then 'ok' else 'not_found' end;
end $$;
revoke execute on function public.answer_product_question(bigint, text) from anon, public;
grant execute on function public.answer_product_question(bigint, text) to authenticated;

-- 문의 지우기: 문의한 사람(답변 전까지)
create or replace function public.delete_product_question(p_id bigint)
returns text language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return 'login_required'; end if;
  delete from product_questions where id = p_id and asker_id = auth.uid() and answer is null;
  return case when found then 'ok' else 'not_found' end;
end $$;
revoke execute on function public.delete_product_question(bigint) from anon, public;
grant execute on function public.delete_product_question(bigint) to authenticated;

-- 내 문의함: p_box = 'received'(내 물건에 온 문의) | 'sent'(내가 한 문의)
create or replace function public.my_product_questions(p_box text)
returns table (id bigint, product_id uuid, product_title text, product_image text, product_status text,
               other_id uuid, other_name text, question text, is_secret boolean, answer text,
               answered_at timestamptz, answer_seen_at timestamptz, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select q.id, q.product_id, p.title,
         (select i.url from product_images i where i.product_id = p.id order by i.sort_order limit 1),
         p.status,
         case when p_box = 'received' then q.asker_id else q.seller_id end,
         (select name from profiles where id = case when p_box = 'received' then q.asker_id else q.seller_id end),
         q.question, q.is_secret, q.answer, q.answered_at, q.answer_seen_at, q.created_at
    from product_questions q join products p on p.id = q.product_id
   where auth.uid() is not null and not q.hidden
     and ((p_box = 'received' and q.seller_id = auth.uid()) or (p_box = 'sent' and q.asker_id = auth.uid()))
   order by (p_box = 'received' and q.answer is null) desc, q.created_at desc
   limit 200;
$$;
revoke execute on function public.my_product_questions(text) from anon, public;
grant execute on function public.my_product_questions(text) to authenticated;

-- 탭바 배지: 답하지 않은 받은 문의 + 아직 안 본 답변
create or replace function public.qna_badge()
returns integer language sql stable security definer set search_path = public as $$
  select (select count(*) from product_questions q join products p on p.id = q.product_id
           where q.seller_id = auth.uid() and q.answer is null and not q.hidden and p.status <> 'deleted')::int
       + (select count(*) from product_questions
           where asker_id = auth.uid() and answer is not null and answer_seen_at is null and not hidden)::int;
$$;
revoke execute on function public.qna_badge() from anon, public;
grant execute on function public.qna_badge() to authenticated;

-- 내가 한 문의의 답변을 봤음
create or replace function public.mark_answers_seen()
returns void language sql security definer set search_path = public as $$
  update product_questions set answer_seen_at = now()
   where asker_id = auth.uid() and answer is not null and answer_seen_at is null;
$$;
revoke execute on function public.mark_answers_seen() from anon, public;
grant execute on function public.mark_answers_seen() to authenticated;

-- 새 문의·답변 → qna-push (pg_net, 실패해도 저장은 그대로)
create or replace function public.on_product_question_push()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or (new.answer is not null and new.answer is distinct from old.answer) then
    perform net.http_post(
      url := 'https://rqjfergjfhcrcuvfuhkm.supabase.co/functions/v1/qna-push',
      headers := '{"Content-Type": "application/json"}'::jsonb,
      body := jsonb_build_object('question_id', new.id, 'kind', case when tg_op = 'INSERT' then 'question' else 'answer' end)
    );
  end if;
  return null;
exception when others then
  return null;
end $$;
drop trigger if exists product_questions_push on public.product_questions;
create trigger product_questions_push after insert or update of answer on public.product_questions
  for each row execute function public.on_product_question_push();

-- 3) 안전결제 다시 켜기 (20261112_pay_sellers.sql 과 같음) -----------------------
create or replace function public.get_pay_sellers(p_ids uuid[])
returns table (id uuid)
language sql stable security definer set search_path = public as $$
  select bv.profile_id from business_verifications bv
   where bv.profile_id = any(p_ids) and bv.pay_status = 'approved' and bv.nts_status = 'active';
$$;
grant execute on function public.get_pay_sellers(uuid[]) to anon, authenticated;

create or replace function public.market_orders_pay_seller_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not pay_seller_ok(new.seller_id) then raise exception 'seller not payable'; end if;
  return new;
end $$;
