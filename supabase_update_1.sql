-- 모두의 겨울 마을 · 업데이트 1: 연락처·이메일 차단
-- SQL Editor에 붙여넣고 Run을 누르세요.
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
  if (new.text || ' ' || new.name) ~ '[0-9]{2,4}[-. ]?[0-9]{3,4}[-. ]?[0-9]{4}'
     or (new.text || ' ' || new.name) ~ '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z.]+' then raise exception 'no_contact'; end if;
  if exists (select 1 from wish_meta where who = me and created_at > now() - interval '30 seconds') then raise exception 'too_fast'; end if;
  if (select count(*) from wish_meta where who = me and created_at > now() - interval '1 day') >= 5 then raise exception 'too_many'; end if;
  return new;
end $$;
