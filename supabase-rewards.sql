-- Zulo: урамшуулал, шагнал, зурвас (админ самбараас).
-- supabase-qpay-admin.sql-ийн ДАРАА Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.

-- Хэрэглэгчид ирэх зурвас (шагнал, мэдээлэл)
create table if not exists public.user_messages (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users (id) on delete cascade,
  kind       text not null default 'info' check (kind in ('info','reward')),
  title      text not null check (char_length(title) between 1 and 120),
  body       text not null default '' check (char_length(body) <= 2000),
  months     integer not null default 0 check (months between 0 and 36),
  paid_until date,
  batch      uuid,
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index if not exists user_messages_user on public.user_messages (user_id, created_at desc);
-- зурвасын төрөл: info = мэдээлэл/зар, greet = мэнд хүргэх, reward = бэлэгтэй; cta = товчны бичиг (хоосон бол төрлөөс хамаарна)
alter table public.user_messages drop constraint if exists user_messages_kind_check;
alter table public.user_messages add constraint user_messages_kind_check check (kind in ('info','greet','reward'));
alter table public.user_messages add column if not exists cta text check (char_length(cta) <= 40);
alter table public.user_messages enable row level security;
drop policy if exists um_select on public.user_messages;
create policy um_select on public.user_messages for select to authenticated using (user_id = auth.uid());
revoke all on public.user_messages from anon, authenticated;
grant select on public.user_messages to authenticated;
grant all on public.user_messages to service_role;

-- Хэрэглэгч зурвасаа уншсан гэж тэмдэглэнэ
create or replace function public.msg_read(p_id uuid) returns void
language sql security definer set search_path = public as $$
  update user_messages set read_at = now() where id = p_id and user_id = auth.uid() and read_at is null
$$;
revoke all on function public.msg_read(uuid) from public, anon;
grant execute on function public.msg_read(uuid) to authenticated;

-- Хамгийн идэвхтэй хэрэглэгчид (сүүлийн N хоног): дууссан ажил, өдрийн дүгнэлт, challenge тэмдэглэгээ
create or replace function public.admin_leaders(p_days int default 30, p_limit int default 30)
returns table (id uuid, email text, state text, done bigint, reviews bigint, checks bigint, score bigint, last_sync timestamptz, rewards bigint)
language plpgsql stable security definer set search_path = public, auth as $$
declare v_from_ms bigint := (extract(epoch from now()) * 1000)::bigint - greatest(p_days, 1)::bigint * 86400000;
        v_from_d text := to_char((now() at time zone 'Asia/Ulaanbaatar')::date - greatest(p_days, 1), 'YYYY-MM-DD');
begin
  perform admin_check();
  return query
  with x as (
    select u.id, u.email::text as email, acc_state(u.created_at, s.paid_until) as state, a.updated_at,
      (select count(*) from jsonb_array_elements(case when jsonb_typeof(a.data->'items') = 'array' then a.data->'items' else '[]'::jsonb end) i
        where i->>'status' = 'done' and coalesce((i->>'sample')::boolean, false) = false
          and coalesce(nullif(i->>'doneAt', '')::numeric, 0) >= v_from_ms) as done,
      (select count(*) from jsonb_each(case when jsonb_typeof(a.data->'days') = 'object' then a.data->'days' else '{}'::jsonb end) d
        where d.key >= v_from_d and coalesce(nullif(d.value->>'mood', '')::int, 0) > 0) as reviews,
      (select count(*) from jsonb_array_elements(case when jsonb_typeof(a.data->'challenges') = 'array' then a.data->'challenges' else '[]'::jsonb end) c,
              jsonb_array_elements_text(case when jsonb_typeof(c->'checks') = 'array' then c->'checks' else '[]'::jsonb end) k
        where k >= v_from_d and coalesce((c->>'sample')::boolean, false) = false) as checks,
      (select count(*) from user_messages m where m.user_id = u.id and m.kind = 'reward') as rewards
    from auth.users u
    join app_state a on a.user_id = u.id
    left join subscriptions s on s.user_id = u.id
  )
  select x.id, x.email, x.state, x.done, x.reviews, x.checks, x.done + x.reviews * 2 + x.checks, x.updated_at, x.rewards
  from x where x.done + x.reviews + x.checks > 0
  order by x.done + x.reviews * 2 + x.checks desc, x.updated_at desc
  limit least(greatest(p_limit, 1), 200);
end $$;

-- Нэг хэрэглэгчид шагнал/зурвас илгээх (сар өгвөл эрх сунгана)
drop function if exists public.admin_reward(uuid,int,text,text);
create or replace function public.admin_reward(p_user uuid, p_months int, p_title text, p_body text default '', p_kind text default null, p_cta text default null)
returns date language plpgsql security definer set search_path = public as $$
declare v date;
begin
  perform admin_check();
  if p_months < 0 or p_months > 36 then raise exception 'months must be 0..36'; end if;
  if p_months > 0 then v := pay_extend(p_user, p_months); end if;
  insert into user_messages (user_id, kind, title, body, months, paid_until, cta)
  values (p_user, case when p_months > 0 then 'reward' when p_kind in ('info','greet') then p_kind else 'info' end, left(p_title, 120), left(coalesce(p_body, ''), 2000), p_months, v, nullif(left(trim(coalesce(p_cta, '')), 40), ''));
  if to_regclass('public.push_queue') is not null then
    insert into push_queue (user_id, title, body, url) values (p_user, left(p_title, 120), left(coalesce(nullif(p_body, ''), 'Zulo-д танд зурвас ирлээ'), 160), '?n=home');
  end if;
  return v;
end $$;

-- Олон хэрэглэгчид зурвас (сегментээр: '', 'trial', 'paid', 'expired'). Сар өгвөл бүгдэд нь сунгана.
drop function if exists public.admin_broadcast(text,int,text,text);
create or replace function public.admin_broadcast(p_state text, p_months int, p_title text, p_body text default '', p_kind text default null, p_cta text default null)
returns int language plpgsql security definer set search_path = public, auth as $$
declare r record; n int := 0; v date; b uuid := gen_random_uuid();
begin
  perform admin_check();
  if p_months < 0 or p_months > 12 then raise exception 'months must be 0..12'; end if;
  for r in select u.id from auth.users u left join subscriptions s on s.user_id = u.id
           where coalesce(p_state, '') = '' or acc_state(u.created_at, s.paid_until) = p_state loop
    v := null;
    if p_months > 0 then v := pay_extend(r.id, p_months); end if;
    insert into user_messages (user_id, kind, title, body, months, paid_until, batch, cta)
    values (r.id, case when p_months > 0 then 'reward' when p_kind in ('info','greet') then p_kind else 'info' end, left(p_title, 120), left(coalesce(p_body, ''), 2000), p_months, v, b, nullif(left(trim(coalesce(p_cta, '')), 40), ''));
    if to_regclass('public.push_queue') is not null then
      insert into push_queue (user_id, title, body, url) values (r.id, left(p_title, 120), left(coalesce(nullif(p_body, ''), 'Zulo-д танд зурвас ирлээ'), 160), '?n=home');
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Илгээсэн зурвасуудын түүх (олноор илгээснийг нэгтгэж харуулна)
create or replace function public.admin_messages(p_limit int default 100)
returns table (batch text, email text, kind text, title text, body text, months int, recipients bigint, read bigint, created_at timestamptz)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform admin_check();
  return query
  select coalesce(m.batch::text, m.id::text), case when count(*) > 1 then null else min(u.email)::text end,
         min(m.kind), min(m.title), min(m.body), min(m.months), count(*), count(m.read_at), min(m.created_at)
  from user_messages m join auth.users u on u.id = m.user_id
  group by coalesce(m.batch::text, m.id::text)
  order by min(m.created_at) desc limit least(greatest(p_limit, 1), 500);
end $$;

do $$ declare f text; begin
  foreach f in array array['admin_leaders(int,int)','admin_reward(uuid,int,text,text,text,text)','admin_broadcast(text,int,text,text,text,text)','admin_messages(int)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
