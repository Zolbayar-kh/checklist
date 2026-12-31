-- 👨‍👩‍👧 Гэр бүлийн цомог ба 🎙 ахмадын түүх. Дахин ажиллуулахад аюулгүй.
create table if not exists public.fam_albums (
  id          uuid primary key default gen_random_uuid(),
  owner       uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 60),
  emoji       text not null default '👨‍👩‍👧',
  invite_code text not null unique default substr(md5(random()::text || clock_timestamp()::text), 1, 10),
  created_at  timestamptz not null default now()
);
create table if not exists public.fam_members (
  album_id  uuid not null references public.fam_albums (id) on delete cascade,
  user_id   uuid not null references auth.users (id) on delete cascade,
  name      text not null default '',
  role      text not null default 'member' check (role in ('owner','member')),
  joined_at timestamptz not null default now(),
  primary key (album_id, user_id)
);
create index if not exists fam_members_user on public.fam_members (user_id);
create table if not exists public.fam_items (
  id          uuid primary key default gen_random_uuid(),
  album_id    uuid not null references public.fam_albums (id) on delete cascade,
  author      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  author_name text not null default '',
  kind        text not null default 'mem' check (kind in ('mem','story')),
  subject     text not null default '',
  q           text not null default '',
  d           date not null default current_date,
  t           text not null default '',
  x           text not null default '',
  media       jsonb not null default '[]'::jsonb,
  created_at  timestamptz not null default now()
);
create index if not exists fam_items_album on public.fam_items (album_id, created_at desc);

create or replace function public.is_fam_member(a uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from fam_members where album_id = a and user_id = auth.uid())
$$;
create or replace function public.is_fam_owner(a uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from fam_albums where id = a and owner = auth.uid())
$$;
create or replace function public.try_uuid(t text) returns uuid
language plpgsql immutable as $$ begin return t::uuid; exception when others then return null; end $$;

-- Цомог үүсгэсэн хүн автоматаар гишүүн болно
create or replace function public.fam_add_owner() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into fam_members (album_id, user_id, name, role)
  values (new.id, new.owner, coalesce((select display_name from profiles where id = new.owner), ''), 'owner')
  on conflict do nothing;
  return new;
end $$;
drop trigger if exists fam_owner_member on public.fam_albums;
create trigger fam_owner_member after insert on public.fam_albums for each row execute function public.fam_add_owner();

create or replace function public.fam_peek(p_code text) returns table (id uuid, name text, emoji text, members int, owner_name text)
language sql stable security definer set search_path = public as $$
  select a.id, a.name, a.emoji, (select count(*)::int from fam_members m where m.album_id = a.id),
         coalesce((select m.name from fam_members m where m.album_id = a.id and m.role = 'owner' limit 1), '')
  from fam_albums a where a.invite_code = p_code
$$;
create or replace function public.fam_join(p_code text, p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select id into v from fam_albums where invite_code = p_code;
  if v is null then raise exception 'Урилгын холбоос хүчингүй байна'; end if;
  insert into fam_members (album_id, user_id, name) values (v, auth.uid(), left(coalesce(p_name, ''), 40))
    on conflict (album_id, user_id) do update set name = excluded.name;
  return v;
end $$;
revoke execute on function public.fam_peek(text), public.fam_join(text, text) from anon;
grant execute on function public.fam_peek(text), public.fam_join(text, text), public.is_fam_member(uuid), public.is_fam_owner(uuid) to authenticated;

alter table public.fam_albums  enable row level security;
alter table public.fam_members enable row level security;
alter table public.fam_items   enable row level security;

drop policy if exists fa_sel on public.fam_albums;
create policy fa_sel on public.fam_albums for select to authenticated using (owner = auth.uid() or public.is_fam_member(id));
drop policy if exists fa_ins on public.fam_albums;
create policy fa_ins on public.fam_albums for insert to authenticated with check (owner = auth.uid());
drop policy if exists fa_upd on public.fam_albums;
create policy fa_upd on public.fam_albums for update to authenticated using (owner = auth.uid()) with check (owner = auth.uid());
drop policy if exists fa_del on public.fam_albums;
create policy fa_del on public.fam_albums for delete to authenticated using (owner = auth.uid());

drop policy if exists fm_sel on public.fam_members;
create policy fm_sel on public.fam_members for select to authenticated using (public.is_fam_member(album_id));
drop policy if exists fm_upd on public.fam_members;
create policy fm_upd on public.fam_members for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists fm_del on public.fam_members;
create policy fm_del on public.fam_members for delete to authenticated
  using ((user_id = auth.uid() and role <> 'owner') or (public.is_fam_owner(album_id) and user_id <> auth.uid()));

drop policy if exists fi_sel on public.fam_items;
create policy fi_sel on public.fam_items for select to authenticated using (public.is_fam_member(album_id));
drop policy if exists fi_ins on public.fam_items;
create policy fi_ins on public.fam_items for insert to authenticated
  with check (author = auth.uid() and public.is_fam_member(album_id) and jsonb_array_length(media) <= 20 and char_length(x) <= 20000);
drop policy if exists fi_upd on public.fam_items;
create policy fi_upd on public.fam_items for update to authenticated using (author = auth.uid()) with check (author = auth.uid());
drop policy if exists fi_del on public.fam_items;
create policy fi_del on public.fam_items for delete to authenticated using (author = auth.uid() or public.is_fam_owner(album_id));

grant select, insert, update, delete on public.fam_albums, public.fam_members, public.fam_items to authenticated;

-- Файлууд: "family" bucket, <album_id>/<user_id>/<файл>
insert into storage.buckets (id, name, public, file_size_limit) values ('family', 'family', false, 52428800)
on conflict (id) do update set public = false, file_size_limit = greatest(coalesce(storage.buckets.file_size_limit, 0), excluded.file_size_limit);
drop policy if exists fam_obj_read on storage.objects;
create policy fam_obj_read on storage.objects for select to authenticated
  using (bucket_id = 'family' and public.is_fam_member(public.try_uuid((storage.foldername(name))[1])));
drop policy if exists fam_obj_ins on storage.objects;
create policy fam_obj_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'family' and (storage.foldername(name))[2] = auth.uid()::text
              and public.is_fam_member(public.try_uuid((storage.foldername(name))[1])));
drop policy if exists fam_obj_del on storage.objects;
create policy fam_obj_del on storage.objects for delete to authenticated
  using (bucket_id = 'family' and ((storage.foldername(name))[2] = auth.uid()::text
         or public.is_fam_owner(public.try_uuid((storage.foldername(name))[1]))));

do $$ begin
  begin alter publication supabase_realtime add table public.fam_items; exception when duplicate_object then null; when undefined_object then null; end;
end $$;

-- Цомог үүсгэх (эзнийг нэртэй нь гишүүн болгоно)
create or replace function public.fam_create(p_name text, p_emoji text, p_owner_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if (select count(*) from fam_albums where owner = auth.uid()) >= 10 then raise exception 'Хамгийн ихдээ 10 цомог'; end if;
  insert into fam_albums (owner, name, emoji) values (auth.uid(), left(trim(p_name), 60), left(coalesce(nullif(p_emoji, ''), '👨‍👩‍👧'), 8)) returning id into v;
  update fam_members set name = left(coalesce(p_owner_name, ''), 40) where album_id = v and user_id = auth.uid();
  return v;
end $$;
revoke execute on function public.fam_create(text, text, text) from anon;
grant execute on function public.fam_create(text, text, text) to authenticated;

-- Бүртгэлтэй имэйлээр гишүүн нэмэх (зөвхөн цомгийн гишүүд урьж чадна)
create or replace function public.fam_add_by_email(p_album uuid, p_email text) returns text
language plpgsql security definer set search_path = public as $$
declare v_user uuid; v_name text; v_email text := lower(trim(coalesce(p_email, '')));
begin
  if not public.is_fam_member(p_album) then raise exception 'not a member'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return 'invalid'; end if;
  select id, coalesce(nullif(display_name, ''), split_part(email, '@', 1)) into v_user, v_name
    from profiles where lower(email) = v_email;
  if v_user is null then return 'notfound'; end if;
  if exists (select 1 from fam_members where album_id = p_album and user_id = v_user) then return 'already'; end if;
  if (select count(*) from fam_members where album_id = p_album) >= 50 then return 'full'; end if;
  insert into fam_members (album_id, user_id, name) values (p_album, v_user, left(v_name, 40));
  if to_regclass('public.push_queue') is not null then
    insert into push_queue (user_id, title, body, url)
    select v_user,
           coalesce(nullif((select m.name from fam_members m where m.album_id = p_album and m.user_id = auth.uid()), ''),
                    (select split_part(email, '@', 1) from profiles where id = auth.uid()), 'Гэр бүлийн гишүүн')
             || ' таныг гэр бүлийн цомогт нэмлээ',
           a.emoji || ' ' || a.name || ' · Хамтдаа дурсамжаа хадгалъя', '?n=fam:' || a.id
      from fam_albums a where a.id = p_album;
  end if;
  return 'added';
end $$;
revoke execute on function public.fam_add_by_email(uuid, text) from public, anon;
grant execute on function public.fam_add_by_email(uuid, text) to authenticated;
