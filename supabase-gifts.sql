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

-- ===== Мэдэгдэл: дурсамж ирэхэд хүлээн авагчид имэйл + push очно =====
-- «Одоо» илгээвэл шууд, «Тодорхой өдөр» бол тэр өдрийн 09:05-д (Улаанбаатар). legacy_outbox (supabase-legacy.sql), push_queue (supabase-push.sql) шаардлагатай.
alter table public.mem_gifts add column if not exists notified_at timestamptz;

create or replace function public.gift_notify(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g mem_gifts; v_user uuid; v_from text;
begin
  select * into g from mem_gifts where id = p_id and notified_at is null for update skip locked;
  if not found or not public.gift_due(g) then return; end if;
  v_from := coalesce(nullif(trim(g.sender_name), ''), 'Таны хайртай хүн');
  begin
    insert into legacy_outbox (to_email, subject, title, body, cta)
    values (lower(g.to_email),
            'Oddo — ' || v_from || ' танд дурсамж илгээлээ 💌',
            (case when g.to_name <> '' then g.to_name || ', ' else '' end) || v_from || ' танд дурсамж илгээлээ',
            v_from || ' танд зориулж дурсамж үлдээсэн байна. Oddo апп-д энэ имэйл хаягаараа ('
              || lower(g.to_email) || ') нэвтэрч нээгээрэй.'
              || case when g.enc then E'\n\nЭнэ дурсамж нууц үгтэй. Нууц үгийг ' || v_from || '-аас асуугаарай.' else '' end,
            'Дурсамжаа нээх');
  exception when undefined_table then null; end;
  select id into v_user from auth.users where lower(email) = lower(g.to_email) limit 1;
  if v_user is not null then
    begin
      insert into push_queue (user_id, title, body, url)
      values (v_user, '💌 ' || v_from || ' танд дурсамж илгээлээ', 'Нээж үзээрэй', '?n=gift:' || g.id);
    exception when undefined_table then null; end;
  end if;
  update mem_gifts set notified_at = now() where id = g.id;
end $$;
revoke all on function public.gift_notify(uuid) from public, anon, authenticated;

create or replace function public.gift_after_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.gift_due(new) then
    perform public.gift_notify(new.id);
    begin  -- имэйлийг 15 минут хүлээлгүй шууд илгээх
      perform net.http_post(
        url := 'https://ywiwvssodziuxmpssdnt.supabase.co/functions/v1/legacy-mail',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron', (select cron_token from public.push_keys where id = 1)),
        body := '{"run":true}'::jsonb);
    exception when others then null; end;
  end if;
  return new;
end $$;
drop trigger if exists mem_gifts_notify on public.mem_gifts;
create trigger mem_gifts_notify after insert on public.mem_gifts for each row execute function public.gift_after_insert();

create or replace function public.gift_notify_due() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0;
begin
  for r in select id from mem_gifts where notified_at is null and public.gift_due(mem_gifts) and created_at > now() - interval '400 days' loop
    perform public.gift_notify(r.id); n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.gift_notify_due() from public, anon, authenticated;

-- Өмнө илгээгдсэн (нээгдсэн эсвэл хугацаа нь болсон) дурсамжийн мэдэгдлийг дахин явуулахгүй
update public.mem_gifts set notified_at = coalesce(opened_at, now()) where notified_at is null and (opened_at is not null or deliver_on is null or deliver_on < (now() at time zone 'Asia/Ulaanbaatar')::date);

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('oddo-gift-notify', '5 1 * * *', 'select public.gift_notify_due()');
  end if;
exception when others then null; end $$;
