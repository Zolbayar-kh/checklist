-- Zulo: найзуудтайгаа хамт хийх challenge (урилга, самбар, урам, сануулга, хөлдөөх эрх).
-- Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.

create table if not exists public.gch (
  id          uuid primary key default gen_random_uuid(),
  owner       uuid not null references auth.users (id) on delete cascade,
  title       text not null check (char_length(title) between 1 and 80),
  emoji       text not null default '🔥' check (char_length(emoji) <= 8),
  days        integer not null check (days between 3 and 365),
  start       date not null,
  color       text not null default 'coral' check (char_length(color) <= 20),
  invite_code text not null unique default lower(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10)),
  archived    boolean not null default false,
  created_at  timestamptz not null default now()
);
create table if not exists public.gch_members (
  gch_id       uuid not null references public.gch (id) on delete cascade,
  user_id      uuid not null references auth.users (id) on delete cascade,
  name         text not null default '',
  freezes_used integer not null default 0,
  joined_at    timestamptz not null default now(),
  primary key (gch_id, user_id)
);
create table if not exists public.gch_checks (
  gch_id     uuid not null references public.gch (id) on delete cascade,
  user_id    uuid not null references auth.users (id) on delete cascade,
  d          date not null,
  kind       text not null default 'done' check (kind in ('done','freeze')),
  created_at timestamptz not null default now(),
  primary key (gch_id, user_id, d)
);
create table if not exists public.gch_cheers (
  id         uuid primary key default gen_random_uuid(),
  gch_id     uuid not null references public.gch (id) on delete cascade,
  from_user  uuid not null references auth.users (id) on delete cascade,
  to_user    uuid not null references auth.users (id) on delete cascade,
  kind       text not null check (kind in ('clap','fire','nudge')),
  d          date not null,
  seen       boolean not null default false,
  created_at timestamptz not null default now(),
  unique (gch_id, from_user, to_user, d, kind)
);
create table if not exists public.gch_invites (
  id         uuid primary key default gen_random_uuid(),
  gch_id     uuid not null references public.gch (id) on delete cascade,
  email      text not null,
  invited_by uuid not null references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (gch_id, email)
);
create index if not exists gch_checks_g on public.gch_checks (gch_id, d);
create index if not exists gch_cheers_to on public.gch_cheers (to_user, d);
create index if not exists gch_invites_email on public.gch_invites (lower(email));

create or replace function public.is_gch_member(p_gch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from gch_members where gch_id = p_gch and user_id = auth.uid())
$$;
grant execute on function public.is_gch_member(uuid) to authenticated;

alter table public.gch enable row level security;
alter table public.gch_members enable row level security;
alter table public.gch_checks enable row level security;
alter table public.gch_cheers enable row level security;
alter table public.gch_invites enable row level security;

drop policy if exists g_sel on public.gch;          create policy g_sel on public.gch for select to authenticated using (is_gch_member(id));
drop policy if exists g_upd on public.gch;          create policy g_upd on public.gch for update to authenticated using (owner = auth.uid()) with check (owner = auth.uid());
drop policy if exists g_del on public.gch;          create policy g_del on public.gch for delete to authenticated using (owner = auth.uid());
drop policy if exists gm_sel on public.gch_members; create policy gm_sel on public.gch_members for select to authenticated using (is_gch_member(gch_id));
drop policy if exists gm_del on public.gch_members; create policy gm_del on public.gch_members for delete to authenticated using (user_id = auth.uid());
drop policy if exists gk_sel on public.gch_checks;  create policy gk_sel on public.gch_checks for select to authenticated using (is_gch_member(gch_id));
drop policy if exists gk_ins on public.gch_checks;  create policy gk_ins on public.gch_checks for insert to authenticated
  with check (user_id = auth.uid() and kind = 'done' and is_gch_member(gch_id) and d <= (now() at time zone 'Asia/Ulaanbaatar')::date + 1);
drop policy if exists gk_del on public.gch_checks;  create policy gk_del on public.gch_checks for delete to authenticated using (user_id = auth.uid() and kind = 'done');
drop policy if exists gc_sel on public.gch_cheers;  create policy gc_sel on public.gch_cheers for select to authenticated using (to_user = auth.uid() or from_user = auth.uid());
drop policy if exists gc_upd on public.gch_cheers;  create policy gc_upd on public.gch_cheers for update to authenticated using (to_user = auth.uid()) with check (to_user = auth.uid());
drop policy if exists gi_sel on public.gch_invites; create policy gi_sel on public.gch_invites for select to authenticated
  using (is_gch_member(gch_id) or lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')));

revoke all on public.gch, public.gch_members, public.gch_checks, public.gch_cheers, public.gch_invites from anon;
grant select, update, delete on public.gch to authenticated;
grant select, delete on public.gch_members to authenticated;
grant select, insert, delete on public.gch_checks to authenticated;
grant select, update (seen) on public.gch_cheers to authenticated;
grant select on public.gch_invites to authenticated;
grant all on public.gch, public.gch_members, public.gch_checks, public.gch_cheers, public.gch_invites to service_role;

-- миний харагдах нэр
create or replace function public.gch_myname() returns text
language sql stable security definer set search_path = public, auth as $$
  select coalesce(
    (select nullif(display_name, '') from profiles where id = auth.uid()),
    split_part((select email from auth.users where id = auth.uid()), '@', 1), 'Найз')
$$;

create or replace function public.gch_create(p_title text, p_days int, p_start date, p_color text default 'coral', p_emoji text default '🔥')
returns public.gch language plpgsql security definer set search_path = public as $$
declare r gch;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into gch (owner, title, days, start, color, emoji) values (auth.uid(), left(trim(p_title), 80), p_days, p_start, left(coalesce(p_color, 'coral'), 20), left(coalesce(nullif(p_emoji, ''), '🔥'), 8))
  returning * into r;
  insert into gch_members (gch_id, user_id, name) values (r.id, auth.uid(), gch_myname());
  return r;
end $$;

create or replace function public.gch_join(p_code text)
returns public.gch language plpgsql security definer set search_path = public as $$
declare r gch;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into r from gch where invite_code = lower(trim(p_code)) and not archived;
  if r.id is null then raise exception 'Урилгын холбоос хүчингүй байна'; end if;
  if (select count(*) from gch_members where gch_id = r.id) >= 30 then raise exception 'Энэ challenge дүүрсэн байна (30 хүн)'; end if;
  insert into gch_members (gch_id, user_id, name) values (r.id, auth.uid(), gch_myname()) on conflict do nothing;
  delete from gch_invites where gch_id = r.id and lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''));
  return r;
end $$;

-- урилгын код харах (нэгдэхээс өмнө нэр, хүний тоог харуулна)
create or replace function public.gch_peek(p_code text)
returns table (id uuid, title text, emoji text, days int, start date, members bigint, owner_name text)
language sql stable security definer set search_path = public as $$
  select g.id, g.title, g.emoji, g.days, g.start, (select count(*) from gch_members m where m.gch_id = g.id),
         (select m.name from gch_members m where m.gch_id = g.id and m.user_id = g.owner)
  from gch g where g.invite_code = lower(trim(p_code)) and not g.archived
$$;

create or replace function public.gch_invite_email(p_gch uuid, p_email text) returns void
language plpgsql security definer set search_path = public as $$
declare v_to uuid; v_title text;
begin
  if not is_gch_member(p_gch) then raise exception 'forbidden'; end if;
  if p_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Имэйл буруу байна'; end if;
  insert into gch_invites (gch_id, email, invited_by) values (p_gch, lower(trim(p_email)), auth.uid()) on conflict do nothing;
  select id into v_to from auth.users where lower(email) = lower(trim(p_email));
  select title into v_title from gch where id = p_gch;
  if v_to is not null and to_regclass('public.push_queue') is not null then
    insert into push_queue (user_id, title, body, url) values (v_to, gch_myname() || ' таныг challenge-д урьлаа', v_title, '?n=ch');
  end if;
end $$;

create or replace function public.gch_my_invites()
returns table (id uuid, gch_id uuid, title text, emoji text, days int, start date, members bigint, inviter text)
language sql stable security definer set search_path = public as $$
  select i.id, g.id, g.title, g.emoji, g.days, g.start, (select count(*) from gch_members m where m.gch_id = g.id),
         coalesce((select m.name from gch_members m where m.gch_id = g.id and m.user_id = i.invited_by), 'Найз')
  from gch_invites i join gch g on g.id = i.gch_id
  where lower(i.email) = lower(coalesce(auth.jwt() ->> 'email', '')) and not g.archived
    and not exists (select 1 from gch_members m where m.gch_id = g.id and m.user_id = auth.uid())
$$;

create or replace function public.gch_respond(p_invite uuid, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_g uuid;
begin
  select gch_id into v_g from gch_invites where id = p_invite and lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''));
  if v_g is null then raise exception 'Урилга олдсонгүй'; end if;
  if p_accept then insert into gch_members (gch_id, user_id, name) values (v_g, auth.uid(), gch_myname()) on conflict do nothing; end if;
  delete from gch_invites where id = p_invite;
end $$;

-- урам (👏 🔥) эсвэл сануулга (🔔), өдөрт нэг удаа
create or replace function public.gch_cheer(p_gch uuid, p_to uuid, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
declare v_d date := (now() at time zone 'Asia/Ulaanbaatar')::date; v_title text; v_from text := gch_myname();
begin
  if not is_gch_member(p_gch) or not exists (select 1 from gch_members where gch_id = p_gch and user_id = p_to) then raise exception 'forbidden'; end if;
  if p_to = auth.uid() then raise exception 'Өөртөө илгээх боломжгүй'; end if;
  insert into gch_cheers (gch_id, from_user, to_user, kind, d) values (p_gch, auth.uid(), p_to, p_kind, v_d) on conflict do nothing;
  if found and to_regclass('public.push_queue') is not null then
    select title into v_title from gch where id = p_gch;
    insert into push_queue (user_id, title, body, url) values (p_to,
      case p_kind when 'nudge' then '🔔 ' || v_from || ' сануулж байна' when 'fire' then '🔥 ' || v_from || ' танд урам өглөө' else '👏 ' || v_from || ' алга ташлаа' end,
      case p_kind when 'nudge' then '«' || v_title || '» — өнөөдөр хийх цаг боллоо!' else '«' || v_title || '» — үргэлжлүүлээрэй!' end, '?n=ch');
  end if;
end $$;

-- цуваа хамгаалах: өчигдрийн тасалсан өдрийг 30 хоног тутамд 1 удаа хөлдөөнө
create or replace function public.gch_freeze(p_gch uuid) returns date
language plpgsql security definer set search_path = public as $$
declare v_d date := (now() at time zone 'Asia/Ulaanbaatar')::date - 1; g gch; v_used int; v_allow int;
begin
  select * into g from gch where id = p_gch;
  if g.id is null or not is_gch_member(p_gch) then raise exception 'forbidden'; end if;
  if v_d < g.start or v_d >= g.start + g.days then raise exception 'Өчигдөр challenge-ийн хугацаанд ороогүй'; end if;
  if exists (select 1 from gch_checks where gch_id = p_gch and user_id = auth.uid() and d = v_d) then raise exception 'Өчигдөр аль хэдийн тэмдэглэгдсэн'; end if;
  select freezes_used into v_used from gch_members where gch_id = p_gch and user_id = auth.uid();
  v_allow := greatest(1, g.days / 30);
  if v_used >= v_allow then raise exception 'Хөлдөөх эрх дууссан'; end if;
  insert into gch_checks (gch_id, user_id, d, kind) values (p_gch, auth.uid(), v_d, 'freeze');
  update gch_members set freezes_used = freezes_used + 1 where gch_id = p_gch and user_id = auth.uid();
  return v_d;
end $$;

do $$ declare f text; begin
  foreach f in array array['gch_myname()','gch_create(text,int,date,text,text)','gch_join(text)','gch_peek(text)','gch_invite_email(uuid,text)',
                           'gch_my_invites()','gch_respond(uuid,boolean)','gch_cheer(uuid,uuid,text)','gch_freeze(uuid)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'gch_checks') then
      alter publication supabase_realtime add table public.gch_checks; end if;
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'gch_cheers') then
      alter publication supabase_realtime add table public.gch_cheers; end if;
  end if;
end $$;
