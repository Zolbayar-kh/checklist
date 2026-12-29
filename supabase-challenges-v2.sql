-- Zulo: алдааны бүртгэл + challenge v2 (тоон бүртгэл, хамтын зорилго, нотлох зураг, бооцоо, сарын нийтийн challenge).
-- supabase-group-challenges.sql-ийн ДАРАА нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.

------------------------------------------------------------------
-- 1. Алдааны бүртгэл
------------------------------------------------------------------
create table if not exists public.client_errors (
  id       bigserial primary key,
  user_id  uuid references auth.users (id) on delete set null,
  hash     text not null,
  msg      text not null,
  stack    text not null default '',
  url      text not null default '',
  ver      text not null default '',
  ua       text not null default '',
  count    integer not null default 1,
  first_at timestamptz not null default now(),
  last_at  timestamptz not null default now(),
  resolved boolean not null default false
);
create index if not exists client_errors_hash on public.client_errors (hash, last_at desc);
create index if not exists client_errors_last on public.client_errors (last_at desc);
alter table public.client_errors enable row level security;
revoke all on public.client_errors from anon, authenticated;
grant all on public.client_errors to service_role;

create or replace function public.log_error(p_msg text, p_stack text default '', p_url text default '', p_ver text default '', p_ua text default '')
returns void language plpgsql security definer set search_path = public as $$
declare v_msg text := left(coalesce(p_msg, ''), 500); v_stack text := left(coalesce(p_stack, ''), 3000);
        v_hash text; v_uid uuid := auth.uid(); v_id bigint;
begin
  if v_msg = '' then return; end if;
  v_hash := md5(v_msg || '|' || split_part(v_stack, E'\n', 1));
  select id into v_id from client_errors
   where hash = v_hash and user_id is not distinct from v_uid and last_at > now() - interval '1 day'
   order by last_at desc limit 1;
  if v_id is not null then
    update client_errors set count = count + 1, last_at = now(), resolved = false, ver = left(coalesce(p_ver, ''), 40) where id = v_id;
    return;
  end if;
  -- хамгаалалт: нэг хэрэглэгч өдөрт 50, нэвтрээгүй хэрэглэгчид нийт цагт 200 шинэ мөрөөс илүүг хадгалахгүй
  if v_uid is not null and (select count(*) from client_errors where user_id = v_uid and first_at > now() - interval '1 day') >= 50 then return; end if;
  if v_uid is null and (select count(*) from client_errors where user_id is null and first_at > now() - interval '1 hour') >= 200 then return; end if;
  insert into client_errors (user_id, hash, msg, stack, url, ver, ua)
  values (v_uid, v_hash, v_msg, v_stack, left(coalesce(p_url, ''), 300), left(coalesce(p_ver, ''), 40), left(coalesce(p_ua, ''), 300));
end $$;
revoke all on function public.log_error(text, text, text, text, text) from public;
grant execute on function public.log_error(text, text, text, text, text) to anon, authenticated;

create or replace function public.admin_errors(p_days int default 7)
returns table (hash text, msg text, stack text, url text, ver text, ua text, users bigint, total bigint, first_at timestamptz, last_at timestamptz, resolved boolean, emails text)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform admin_check();
  return query
  select e.hash, (array_agg(e.msg order by e.last_at desc))[1], (array_agg(e.stack order by e.last_at desc))[1],
         (array_agg(e.url order by e.last_at desc))[1], (array_agg(e.ver order by e.last_at desc))[1], (array_agg(e.ua order by e.last_at desc))[1],
         count(distinct e.user_id), sum(e.count)::bigint, min(e.first_at), max(e.last_at), bool_and(e.resolved),
         string_agg(distinct u.email, ', ')
  from client_errors e left join auth.users u on u.id = e.user_id
  where e.last_at > now() - make_interval(days => greatest(1, p_days))
  group by e.hash
  order by bool_and(e.resolved), max(e.last_at) desc
  limit 200;
end $$;

create or replace function public.admin_error_resolve(p_hash text, p_done boolean default true) returns void
language plpgsql security definer set search_path = public as $$
begin perform admin_check(); update client_errors set resolved = p_done where hash = p_hash; end $$;

revoke all on function public.admin_errors(int), public.admin_error_resolve(text, boolean) from public, anon;
grant execute on function public.admin_errors(int), public.admin_error_resolve(text, boolean) to authenticated;

------------------------------------------------------------------
-- 2. Challenge v2 багана
------------------------------------------------------------------
alter table public.gch add column if not exists kind         text    not null default 'check';
alter table public.gch add column if not exists unit         text    not null default '';
alter table public.gch add column if not exists daily_target numeric not null default 0;
alter table public.gch add column if not exists team_goal    numeric not null default 0;
alter table public.gch add column if not exists stake        text    not null default '';
alter table public.gch add column if not exists photo        boolean not null default false;
alter table public.gch add column if not exists is_public    boolean not null default false;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'gch_kind_chk') then
    alter table public.gch add constraint gch_kind_chk check (kind in ('check','count')); end if;
  if not exists (select 1 from pg_constraint where conname = 'gch_v2_len') then
    alter table public.gch add constraint gch_v2_len check (char_length(unit) <= 20 and char_length(stake) <= 120 and daily_target >= 0 and team_goal >= 0); end if;
end $$;
alter table public.gch_checks add column if not exists amount numeric not null default 0;
alter table public.gch_checks add column if not exists photo  text;
alter table public.gch_checks add column if not exists note   text not null default '';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'gch_checks_v2') then
    alter table public.gch_checks add constraint gch_checks_v2 check (amount >= 0 and amount < 1000000 and char_length(note) <= 200 and (photo is null or char_length(photo) <= 300)); end if;
end $$;

drop policy if exists gk_upd on public.gch_checks;
create policy gk_upd on public.gch_checks for update to authenticated
  using (user_id = auth.uid() and kind = 'done') with check (user_id = auth.uid() and kind = 'done');
grant update (amount, photo, note) on public.gch_checks to authenticated;

-- шинэ сонголттой үүсгэх (хуучин 5 параметртэй хувилбарыг орлоно)
drop function if exists public.gch_create(text, int, date, text, text);
create or replace function public.gch_create(p_title text, p_days int, p_start date, p_color text default 'coral', p_emoji text default '🔥',
  p_kind text default 'check', p_unit text default '', p_target numeric default 0, p_goal numeric default 0, p_stake text default '', p_photo boolean default false)
returns public.gch language plpgsql security definer set search_path = public as $$
declare r gch;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into gch (owner, title, days, start, color, emoji, kind, unit, daily_target, team_goal, stake, photo)
  values (auth.uid(), left(trim(p_title), 80), p_days, p_start, left(coalesce(p_color, 'coral'), 20), left(coalesce(nullif(p_emoji, ''), '🔥'), 8),
          case when p_kind = 'count' then 'count' else 'check' end, left(coalesce(p_unit, ''), 20), greatest(0, coalesce(p_target, 0)),
          greatest(0, coalesce(p_goal, 0)), left(coalesce(p_stake, ''), 120), coalesce(p_photo, false))
  returning * into r;
  insert into gch_members (gch_id, user_id, name) values (r.id, auth.uid(), gch_myname());
  return r;
end $$;
revoke all on function public.gch_create(text, int, date, text, text, text, text, numeric, numeric, text, boolean) from public, anon;
grant execute on function public.gch_create(text, int, date, text, text, text, text, numeric, numeric, text, boolean) to authenticated;

------------------------------------------------------------------
-- 3. Нотлох зураг (Storage bucket "proofs": <gch_id>/<user_id>/<файл>)
------------------------------------------------------------------
insert into storage.buckets (id, name, public) values ('proofs', 'proofs', false) on conflict (id) do nothing;
create or replace function public.try_uuid(t text) returns uuid language plpgsql immutable as $$
begin return t::uuid; exception when others then return null; end $$;
drop policy if exists proof_select on storage.objects;
create policy proof_select on storage.objects for select to authenticated
  using (bucket_id = 'proofs' and public.is_gch_member(public.try_uuid((storage.foldername(name))[1])));
drop policy if exists proof_insert on storage.objects;
create policy proof_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'proofs' and (storage.foldername(name))[2] = auth.uid()::text
              and public.is_gch_member(public.try_uuid((storage.foldername(name))[1])));
drop policy if exists proof_delete on storage.objects;
create policy proof_delete on storage.objects for delete to authenticated
  using (bucket_id = 'proofs' and (storage.foldername(name))[2] = auth.uid()::text);

------------------------------------------------------------------
-- 4. Сарын нийтийн challenge
------------------------------------------------------------------
create or replace function public.gch_public_list()
returns table (id uuid, title text, emoji text, days int, start date, kind text, unit text, daily_target numeric, team_goal numeric, color text, members bigint, joined boolean)
language sql stable security definer set search_path = public as $$
  select g.id, g.title, g.emoji, g.days, g.start, g.kind, g.unit, g.daily_target, g.team_goal, g.color,
         (select count(*) from gch_members m where m.gch_id = g.id),
         exists (select 1 from gch_members m where m.gch_id = g.id and m.user_id = auth.uid())
  from gch g
  where g.is_public and not g.archived and g.start + g.days > (now() at time zone 'Asia/Ulaanbaatar')::date
  order by g.start desc limit 5
$$;
create or replace function public.gch_join_public(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if not exists (select 1 from gch where id = p_id and is_public and not archived) then raise exception 'Challenge олдсонгүй'; end if;
  insert into gch_members (gch_id, user_id, name) values (p_id, auth.uid(), gch_myname()) on conflict do nothing;
end $$;
-- олон хүнтэй тул нийтийн challenge-д урилгын тоо хязгаарыг (30) тойрно
revoke all on function public.gch_public_list(), public.gch_join_public(uuid) from public, anon;
grant execute on function public.gch_public_list(), public.gch_join_public(uuid) to authenticated;

create or replace function public.admin_gch_create(p_title text, p_days int, p_start date, p_emoji text default '🏆', p_kind text default 'check',
  p_unit text default '', p_target numeric default 0, p_goal numeric default 0, p_color text default 'coral')
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform admin_check();
  insert into gch (owner, title, days, start, color, emoji, kind, unit, daily_target, team_goal, is_public)
  values (auth.uid(), left(trim(p_title), 80), p_days, p_start, coalesce(p_color, 'coral'), left(coalesce(nullif(p_emoji, ''), '🏆'), 8),
          case when p_kind = 'count' then 'count' else 'check' end, left(coalesce(p_unit, ''), 20), greatest(0, coalesce(p_target, 0)), greatest(0, coalesce(p_goal, 0)), true)
  returning id into v_id;
  return v_id;
end $$;
create or replace function public.admin_gch_list()
returns table (id uuid, title text, emoji text, days int, start date, kind text, unit text, daily_target numeric, team_goal numeric, archived boolean, members bigint, checks bigint, total numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  perform admin_check();
  return query select g.id, g.title, g.emoji, g.days, g.start, g.kind, g.unit, g.daily_target, g.team_goal, g.archived,
    (select count(*) from gch_members m where m.gch_id = g.id),
    (select count(*) from gch_checks k where k.gch_id = g.id and k.kind = 'done'),
    (select coalesce(sum(k.amount), 0) from gch_checks k where k.gch_id = g.id)
  from gch g where g.is_public order by g.start desc limit 50;
end $$;
create or replace function public.admin_gch_board(p_id uuid)
returns table (user_id uuid, name text, email text, days bigint, total numeric, last_d date)
language plpgsql stable security definer set search_path = public, auth as $$
declare g gch;
begin
  perform admin_check();
  select * into g from gch where id = p_id;
  return query select m.user_id, m.name, u.email::text,
    count(k.d) filter (where k.kind = 'done' and (g.kind = 'check' or k.amount >= greatest(g.daily_target, 0.000001))),
    coalesce(sum(k.amount), 0), max(k.d)
  from gch_members m join auth.users u on u.id = m.user_id
  left join gch_checks k on k.gch_id = m.gch_id and k.user_id = m.user_id
  where m.gch_id = p_id
  group by m.user_id, m.name, u.email
  order by 4 desc, 5 desc limit 200;
end $$;
create or replace function public.admin_gch_archive(p_id uuid, p_archived boolean default true) returns void
language plpgsql security definer set search_path = public as $$
begin perform admin_check(); update gch set archived = p_archived where id = p_id and is_public; end $$;
revoke all on function public.admin_gch_create(text, int, date, text, text, text, numeric, numeric, text), public.admin_gch_list(), public.admin_gch_board(uuid), public.admin_gch_archive(uuid, boolean) from public, anon;
grant execute on function public.admin_gch_create(text, int, date, text, text, text, numeric, numeric, text), public.admin_gch_list(), public.admin_gch_board(uuid), public.admin_gch_archive(uuid, boolean) to authenticated;
