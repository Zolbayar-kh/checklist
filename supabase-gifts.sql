-- «Хайртай хүндээ дурсамж илгээх»: зөвхөн хүлээн авагч (тэр имэйлээр нэвтэрсэн хүн) тухайн өдрөөс хойш нээнэ.
-- Нууц үгтэй бол агуулга, файлууд илгээгчийн утсан дээр шифрлэгдэж ирдэг тул сервер ч уншиж чадахгүй.
-- Дахин ажиллуулахад аюулгүй.

create table if not exists public.mem_gifts (
  id          uuid primary key default gen_random_uuid(),
  sender      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  sender_name text not null default '',
  to_email    text not null check (position('@' in to_email) > 1),
  to_name     text not null default '',
  deliver_on  date,
  body        text not null default '',
  media       jsonb not null default '[]'::jsonb,
  mood        int not null default 0,
  mem_date    date,
  enc         boolean not null default false,
  kdf         jsonb,
  hint        text not null default '',
  created_at  timestamptz not null default now(),
  opened_at   timestamptz
);
create index if not exists mem_gifts_to on public.mem_gifts (lower(to_email));
create index if not exists mem_gifts_sender on public.mem_gifts (sender);

create or replace function public.my_email() returns text
language sql stable as $$ select lower(coalesce(auth.jwt() ->> 'email', '')) $$;

create or replace function public.gift_due(g public.mem_gifts) returns boolean
language sql stable as $$ select g.deliver_on is null or g.deliver_on <= (now() at time zone 'Asia/Ulaanbaatar')::date $$;

alter table public.mem_gifts enable row level security;
drop policy if exists gifts_sender on public.mem_gifts;
create policy gifts_sender on public.mem_gifts for all to authenticated
  using (sender = auth.uid()) with check (sender = auth.uid() and pg_column_size(body) < 300000 and jsonb_array_length(media) <= 20);
drop policy if exists gifts_recipient on public.mem_gifts;
create policy gifts_recipient on public.mem_gifts for select to authenticated
  using (lower(to_email) = public.my_email() and public.gift_due(mem_gifts));

-- Хүлээгдэж буй (хараахан нээгдэх болоогүй) дурсамжийн мэдээлэл: агуулгагүй
create or replace function public.gift_upcoming() returns table (id uuid, sender_name text, deliver_on date)
language sql stable security definer set search_path = public as $$
  select g.id, g.sender_name, g.deliver_on from mem_gifts g
  where lower(g.to_email) = public.my_email() and not public.gift_due(g)
  order by g.deliver_on
$$;
-- Хүлээн авагч нээсэн гэж тэмдэглэх
create or replace function public.gift_open(p_id uuid) returns void
language sql security definer set search_path = public as $$
  update mem_gifts g set opened_at = coalesce(g.opened_at, now())
  where g.id = p_id and lower(g.to_email) = public.my_email() and public.gift_due(g)
$$;
-- Файл унших эрх: илгээгч, эсвэл хугацаа нь болсон хүлээн авагч
create or replace function public.can_read_gift(p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from mem_gifts g where g.id = p_id
    and (g.sender = auth.uid() or (lower(g.to_email) = public.my_email() and public.gift_due(g))))
$$;
create or replace function public.try_uuid(t text) returns uuid
language plpgsql immutable as $$ begin return t::uuid; exception when others then return null; end $$;

revoke execute on function public.gift_upcoming(), public.gift_open(uuid), public.can_read_gift(uuid) from anon;
grant execute on function public.gift_upcoming(), public.gift_open(uuid), public.can_read_gift(uuid), public.my_email() to authenticated;
grant select, insert, update, delete on public.mem_gifts to authenticated;

-- Файлууд: "gifts" bucket, <илгээгч>/<gift_id>/<файл>
insert into storage.buckets (id, name, public, file_size_limit)
values ('gifts', 'gifts', false, 52428800)
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit;

drop policy if exists gifts_obj_read on storage.objects;
create policy gifts_obj_read on storage.objects for select to authenticated
  using (bucket_id = 'gifts' and public.can_read_gift(public.try_uuid((storage.foldername(name))[2])));
drop policy if exists gifts_obj_ins on storage.objects;
create policy gifts_obj_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'gifts' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists gifts_obj_del on storage.objects;
create policy gifts_obj_del on storage.objects for delete to authenticated
  using (bucket_id = 'gifts' and (storage.foldername(name))[1] = auth.uid()::text);
