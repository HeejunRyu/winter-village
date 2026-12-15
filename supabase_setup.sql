-- 모두의 겨울 마을 · Supabase 설정
-- SQL Editor에 이 파일 내용 전체를 붙여넣고 Run을 누르세요. 여러 번 실행해도 괜찮아요.

create extension if not exists pgcrypto with schema extensions;

-- 1. 소원 테이블 (글자 수·색·소품 범위를 서버에서도 검사)
create table if not exists public.wishes (
  id uuid primary key default gen_random_uuid(),
  slot int not null unique check (slot between 0 and 99999),
  text text not null check (char_length(btrim(text)) between 1 and 40),
  name text not null default '' check (char_length(name) <= 8),
  color smallint not null default 0 check (color between 0 and 3),
  deco smallint not null default 0 check (deco between 0 and 5),
  reports int not null default 0,
  created_at timestamptz not null default now()
);

-- 2. 도배 방지용 기록 (IP는 그대로 저장하지 않고 알아볼 수 없는 값으로 바꿔 저장)
create table if not exists public.wish_meta (
  wish_id uuid primary key references public.wishes(id) on delete cascade,
  who text not null,
  created_at timestamptz not null default now()
);
create index if not exists wish_meta_who_idx on public.wish_meta (who, created_at desc);

-- 3. 신고 기록 (한 사람이 같은 소원을 여러 번 신고해도 1번으로)
create table if not exists public.wish_reports (
  wish_id uuid references public.wishes(id) on delete cascade,
  who text not null,
  primary key (wish_id, who)
);

alter table public.wishes enable row level security;
alter table public.wish_meta enable row level security;
alter table public.wish_reports enable row level security;

-- 4. 권한: 방문자는 숨겨지지 않은 소원 읽기, 새 소원 쓰기만 가능 (고치기·지우기 불가)
revoke all on public.wishes, public.wish_meta, public.wish_reports from anon, authenticated;
grant select on public.wishes to anon, authenticated;
grant insert (slot, text, name, color, deco) on public.wishes to anon, authenticated;

drop policy if exists "read visible" on public.wishes;
create policy "read visible" on public.wishes for select to anon, authenticated using (reports < 3);
drop policy if exists "anyone can add" on public.wishes;
create policy "anyone can add" on public.wishes for insert to anon, authenticated with check (true);

-- 5. 요청한 사람을 구분하는 값
create or replace function public.requester() returns text
language sql stable set search_path = public, extensions as $$
  select encode(extensions.digest(
    coalesce(split_part(nullif(current_setting('request.headers', true), '')::json->>'x-forwarded-for', ',', 1), 'unknown')
    || ':winter-village', 'sha256'), 'hex')
$$;

-- 6. 욕설 검사 (띄어쓰기·기호를 빼고 검사)
create or replace function public.has_bad_word(t text) returns boolean
language sql immutable as $$
  select exists (
    select 1 from unnest(array[
      '시발','씨발','씨팔','시팔','쓰발','ㅅㅂ','ㅆㅂ','병신','븅신','ㅂㅅ','좆','존나','졸라','개새','새끼',
      '미친놈','미친년','닥쳐','꺼져','지랄','ㅈㄹ','썅','엿먹','니미','느금','애미','애비',
      'fuck','shit','bitch','asshole','fck','sex','섹스'
    ]) w
    where regexp_replace(lower(coalesce(t, '')), '[^a-z가-힣ㄱ-ㅎㅏ-ㅣ]', '', 'g') like '%' || w || '%'
  )
$$;

-- 7. 새 소원이 들어올 때 검사: 욕설, 링크, 30초에 1개, 하루 5개까지
create or replace function public.check_wish() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare me text := public.requester();
begin
  new.text := btrim(new.text);
  new.name := btrim(coalesce(new.name, ''));
  new.reports := 0;
  new.created_at := now();
  if public.has_bad_word(new.text) or public.has_bad_word(new.name) then raise exception 'bad_word'; end if;
  if new.text ~* '(https?:|www\.|\.com|\.kr|\.net)' then raise exception 'no_link'; end if;
  if exists (select 1 from wish_meta where who = me and created_at > now() - interval '30 seconds') then raise exception 'too_fast'; end if;
  if (select count(*) from wish_meta where who = me and created_at > now() - interval '1 day') >= 5 then raise exception 'too_many'; end if;
  return new;
end $$;

create or replace function public.log_wish() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  insert into wish_meta (wish_id, who) values (new.id, public.requester());
  return new;
end $$;

drop trigger if exists wishes_check on public.wishes;
create trigger wishes_check before insert on public.wishes for each row execute function public.check_wish();
drop trigger if exists wishes_log on public.wishes;
create trigger wishes_log after insert on public.wishes for each row execute function public.log_wish();

-- 8. 신고: 서로 다른 사람 3명이 신고하면 자동으로 숨김
create or replace function public.report_wish(wid uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  insert into wish_reports (wish_id, who) values (wid, public.requester()) on conflict do nothing;
  update wishes set reports = (select count(*) from wish_reports where wish_id = wid) where id = wid;
end $$;
revoke all on function public.report_wish(uuid) from public;
grant execute on function public.report_wish(uuid) to anon, authenticated;

-- 9. 실시간: 다른 사람이 불을 켜면 바로 보이게
do $$ begin
  alter publication supabase_realtime add table public.wishes;
exception when duplicate_object then null; end $$;
