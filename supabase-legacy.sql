-- Oddo: «Дурсамжаа өвлүүлэх»
-- Эзэн нь итгэдэг хүмүүсээ (өвлөгч) сонгож, «Өвлүүлэх» гэж тэмдэглэсэн дурсамжууд нь зөвхөн дараах үед тэдэнд нээгдэнэ:
--   1) өвлөгч «нээлгэх хүсэлт» гаргаад, эзэн нь өөрөө тогтоосон хоногийн дотор апп руу ороогүй бол;
--   2) эзэн нь өөрөө тогтоосон хугацаанд (жишээ нь 12 сар) апп руу огт ороогүй бол.
-- Эзэн апп руу орох бүрд (legacy_ping) хүлээгдэж буй хүсэлтүүд цуцлагдаж, дахин түгжигдэнэ.
-- Нууцлал: өвлөгч нээгдэхээс өмнө өв байгаа эсэхийг огт мэдэхгүй. «Өв нээлгэх» хүсэлтийг эзний имэйлээр гаргах бөгөөд
--   хариу нь өв байсан ч, байгаагүй ч ижилхэн (legacy_request).
-- Тохируулах нь зөвхөн жилийн эрхтэй хэрэглэгчдэд. Харин эрх нь дууссан ч өмнө нь тохируулсан өв хэвээр ажиллана.
-- Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.
-- Шаардлага: supabase-billing.sql, supabase-memories.sql, supabase-gifts.sql (my_email функц) өмнө нь ажилласан байх.

create table if not exists public.legacy_cfg (
  owner        uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  owner_name   text not null default '',
  wait_days    int  not null default 30  check (wait_days between 3 and 365),
  idle_days    int  not null default 365 check (idle_days between 30 and 1825),
  note         text not null default '' check (char_length(note) <= 5000),
  last_seen    timestamptz not null default now(),
  reminded_at  timestamptz,
  released_mail_at timestamptz,
  updated_at   timestamptz not null default now()
);
alter table public.legacy_cfg add column if not exists note_media jsonb not null default '[]'::jsonb;
alter table public.legacy_cfg add column if not exists note_paths jsonb not null default '[]'::jsonb;

create table if not exists public.legacy_reqlog (
  id   bigserial primary key,
  heir uuid not null default auth.uid() references auth.users (id) on delete cascade,
  at   timestamptz not null default now()
);
alter table public.legacy_reqlog enable row level security;
revoke all on public.legacy_reqlog from anon, authenticated;

create table if not exists public.legacy_heirs (
  id         uuid primary key default gen_random_uuid(),
  owner      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  email      text not null check (position('@' in email) > 1),
  name       text not null default '' check (char_length(name) <= 60),
  created_at timestamptz not null default now()
);
-- Нэг хэрэглэгч хэд хэдэн «өв» (захидал + өвлөгчид + дурсамжууд) үүсгэж болно
create table if not exists public.legacy_packs (
  id         uuid primary key default gen_random_uuid(),
  owner      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title      text not null default '' check (char_length(title) <= 80),
  note       text not null default '' check (char_length(note) <= 5000),
  note_media jsonb not null default '[]'::jsonb,
  note_paths jsonb not null default '[]'::jsonb,
  mids       jsonb not null default '[]'::jsonb,
  all_mems   boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists legacy_packs_owner on public.legacy_packs (owner);
alter table public.legacy_heirs add column if not exists pack_id uuid references public.legacy_packs (id) on delete cascade;
drop index if exists public.legacy_heirs_uq;
create unique index if not exists legacy_heirs_uq2 on public.legacy_heirs (owner, coalesce(pack_id, '00000000-0000-0000-0000-000000000000'::uuid), lower(email));
create index if not exists legacy_heirs_email on public.legacy_heirs (lower(email));

create table if not exists public.legacy_items (
  owner      uuid not null default auth.uid() references auth.users (id) on delete cascade,
  mid        text not null check (char_length(mid) <= 80),
  data       jsonb not null default '{}'::jsonb,
  paths      jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (owner, mid)
);

create table if not exists public.legacy_claims (
  id           uuid primary key default gen_random_uuid(),
  owner        uuid not null references auth.users (id) on delete cascade,
  heir         uuid not null default auth.uid() references auth.users (id) on delete cascade,
  heir_name    text not null default '',
  created_at   timestamptz not null default now(),
  release_at   timestamptz not null,
  cancelled_at timestamptz,
  cancel_by    text,
  notified_at  timestamptz,
  late_mail_at timestamptz,
  released_mail_at timestamptz
);
alter table public.legacy_claims add column if not exists late_mail_at timestamptz;

-- Илгээх имэйлийн дараалал (legacy-mail серверийн функц 15 минут тутам илгээнэ)
create table if not exists public.legacy_outbox (
  id         bigserial primary key,
  to_email   text not null,
  subject    text not null,
  title      text not null,
  body       text not null,
  cta        text not null default 'Oddo нээх',
  created_at timestamptz not null default now(),
  sent_at    timestamptz,
  tries      int not null default 0,
  err        text
);
alter table public.legacy_outbox enable row level security;
revoke all on public.legacy_outbox from anon, authenticated;
grant all on public.legacy_outbox to service_role;
grant usage, select on sequence public.legacy_outbox_id_seq to service_role;
create index if not exists legacy_claims_owner on public.legacy_claims (owner) where cancelled_at is null;

-- Жилийн эрхтэй эсэх
create or replace function public.is_paid(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from subscriptions s where s.user_id = p
    and s.paid_until >= (now() at time zone 'Asia/Ulaanbaatar')::date)
$$;

-- Тухайн эзний өвлөгч мөн эсэх (нэвтэрсэн имэйлээр)
create or replace function public.legacy_is_heir(p_owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from legacy_heirs h where h.owner = p_owner and lower(h.email) = public.my_email() and public.my_email() <> '')
$$;

-- Тухайн өвийн өвлөгч мөн эсэх
create or replace function public.legacy_in_pack(p_pack uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from legacy_heirs h where h.pack_id = p_pack and lower(h.email) = public.my_email() and public.my_email() <> '')
$$;

-- Нээгдсэн эсэх (өвлөгч шалгахгүй, зөвхөн нөхцөл)
create or replace function public.legacy_released(p_owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from legacy_cfg c where c.owner = p_owner and (
    c.last_seen < now() - make_interval(days => c.idle_days)
    or exists (select 1 from legacy_claims k where k.owner = p_owner and k.cancelled_at is null and k.release_at <= now())))
$$;

-- Өвлөгч энэ дурсамжийг харж болох эсэх
create or replace function public.legacy_item_ok(p_owner uuid, p_mid text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.legacy_released(p_owner) and exists (select 1 from legacy_packs p
    where p.owner = p_owner and public.legacy_in_pack(p.id) and (p.all_mems or p.mids ? p_mid))
$$;

-- Миний хувьд нээлттэй эсэх
create or replace function public.legacy_open(p_owner uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.legacy_is_heir(p_owner) and public.legacy_released(p_owner)
$$;

-- Санах ойн файл унших эрх (memories bucket)
create or replace function public.legacy_can_read(p_name text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.legacy_released(public.try_uuid(split_part(p_name, '/', 1))) and (
    exists (select 1 from legacy_items li join legacy_packs p on p.owner = li.owner
      where li.owner::text = split_part(p_name, '/', 1) and li.paths ? p_name
        and public.legacy_in_pack(p.id) and (p.all_mems or p.mids ? li.mid))
    or exists (select 1 from legacy_packs p
      where p.owner::text = split_part(p_name, '/', 1) and p.note_paths ? p_name and public.legacy_in_pack(p.id)))
$$;

-- RLS
alter table public.legacy_cfg    enable row level security;
alter table public.legacy_heirs  enable row level security;
alter table public.legacy_items  enable row level security;
alter table public.legacy_claims enable row level security;
alter table public.legacy_packs  enable row level security;
drop policy if exists lpack_sel on public.legacy_packs;
create policy lpack_sel on public.legacy_packs for select to authenticated using (owner = auth.uid());
drop policy if exists lpack_ins on public.legacy_packs;
create policy lpack_ins on public.legacy_packs for insert to authenticated
  with check (owner = auth.uid() and public.is_paid(auth.uid()) and jsonb_array_length(mids) <= 5000 and jsonb_array_length(note_media) <= 30
    and (select count(*) from public.legacy_packs x where x.owner = auth.uid()) < 10);
drop policy if exists lpack_upd on public.legacy_packs;
create policy lpack_upd on public.legacy_packs for update to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid() and jsonb_array_length(mids) <= 5000 and jsonb_array_length(note_media) <= 30);
drop policy if exists lpack_del on public.legacy_packs;
create policy lpack_del on public.legacy_packs for delete to authenticated using (owner = auth.uid());
grant select, insert, update, delete on public.legacy_packs to authenticated;

drop policy if exists lcfg_own on public.legacy_cfg;
create policy lcfg_own on public.legacy_cfg for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());

drop policy if exists lheir_sel on public.legacy_heirs;
create policy lheir_sel on public.legacy_heirs for select to authenticated using (owner = auth.uid());
drop policy if exists lheir_ins on public.legacy_heirs;
create policy lheir_ins on public.legacy_heirs for insert to authenticated
  with check (owner = auth.uid() and public.is_paid(auth.uid())
    and lower(email) <> public.my_email()
    and (select count(*) from public.legacy_heirs x where x.owner = auth.uid()) < 30);
drop policy if exists lheir_upd on public.legacy_heirs;
create policy lheir_upd on public.legacy_heirs for update to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
drop policy if exists lheir_del on public.legacy_heirs;
create policy lheir_del on public.legacy_heirs for delete to authenticated using (owner = auth.uid());

drop policy if exists litem_own_sel on public.legacy_items;
create policy litem_own_sel on public.legacy_items for select to authenticated
  using (owner = auth.uid() or public.legacy_item_ok(owner, mid));
drop policy if exists litem_ins on public.legacy_items;
create policy litem_ins on public.legacy_items for insert to authenticated
  with check (owner = auth.uid() and public.is_paid(auth.uid()) and pg_column_size(data) < 200000 and jsonb_array_length(paths) <= 60);
drop policy if exists litem_upd on public.legacy_items;
create policy litem_upd on public.legacy_items for update to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid() and pg_column_size(data) < 200000 and jsonb_array_length(paths) <= 60);
drop policy if exists litem_del on public.legacy_items;
create policy litem_del on public.legacy_items for delete to authenticated using (owner = auth.uid());

drop policy if exists lclaim_sel on public.legacy_claims;
create policy lclaim_sel on public.legacy_claims for select to authenticated using (heir = auth.uid() or owner = auth.uid());

revoke all on public.legacy_cfg, public.legacy_heirs, public.legacy_items, public.legacy_claims from anon;
grant select, insert, update, delete on public.legacy_cfg, public.legacy_heirs, public.legacy_items to authenticated;
grant select on public.legacy_claims to authenticated;

-- Эзэн апп руу орох бүрд: "амьд байна" гэж тэмдэглэж, хүлээгдэж буй хүсэлтүүдийг цуцална.
-- Цуцлагдсан хүсэлт гаргагчдын нэрийг буцаана (апп мэдэгдэл харуулна).
create or replace function public.legacy_ping() returns table (heir_name text)
language plpgsql security definer set search_path = public as $$
begin
  update legacy_cfg set last_seen = now(), reminded_at = null, released_mail_at = null where owner = auth.uid();
  return query
    update legacy_claims k set cancelled_at = now(), cancel_by = 'owner'
    where k.owner = auth.uid() and k.cancelled_at is null
    returning k.heir_name;
end $$;

-- Өвлөгчийн харах жагсаалт: намайг өвлөгчөөр нэрлэсэн хүмүүс
drop function if exists public.legacy_status();
create or replace function public.legacy_status()
returns table (pack uuid, owner uuid, owner_name text, title text, released boolean, items int, note text, note_media jsonb, mids jsonb, all_mems boolean)
language sql stable security definer set search_path = public as $$
  -- зөвхөн нээгдсэн өвүүд: түүнээс өмнө өвлөгч юу ч харахгүй
  select p.id, c.owner, c.owner_name, p.title, true,
         (select count(*)::int from legacy_items li where li.owner = c.owner and (p.all_mems or p.mids ? li.mid)),
         p.note, p.note_media, p.mids, p.all_mems
  from legacy_packs p join legacy_cfg c on c.owner = p.owner
  where public.legacy_in_pack(p.id) and public.legacy_released(c.owner)
  order by c.owner_name, p.created_at
$$;

-- Мэдэгдэл: имэйл (дараалалд) + push (supabase-push.sql байгаа бол)
create or replace function public.legacy_notify(p_user uuid, p_email text, p_subject text, p_title text, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare em text := p_email;
begin
  if em is null and p_user is not null then select email into em from auth.users where id = p_user; end if;
  if em is not null and position('@' in em) > 1 then
    insert into legacy_outbox (to_email, subject, title, body) values (lower(em), p_subject, p_title, p_body);
  end if;
  if p_user is not null and to_regclass('public.push_queue') is not null then
    execute 'insert into public.push_queue (user_id, title, body, url) values ($1, $2, left($3, 180), ''?n=mem'')' using p_user, p_title, p_body;
  end if;
end $$;
revoke execute on function public.legacy_notify(uuid, text, text, text, text) from public, anon, authenticated;

create or replace function public.legacy_ymd(t timestamptz) returns text
language sql immutable as $$ select to_char(t at time zone 'Asia/Ulaanbaatar', 'YYYY.MM.DD') $$;

-- Нээлгэх хүсэлт гаргах
create or replace function public.legacy_claim(p_owner uuid, p_name text default '') returns timestamptz
language plpgsql security definer set search_path = public as $$
declare c legacy_cfg; r timestamptz;
begin
  if not public.legacy_is_heir(p_owner) then raise exception 'not an heir'; end if;
  select * into c from legacy_cfg where owner = p_owner;
  if not found then raise exception 'no legacy'; end if;
  select release_at into r from legacy_claims where owner = p_owner and cancelled_at is null limit 1;
  if r is not null then return r; end if;
  if exists (select 1 from legacy_claims where owner = p_owner and heir = auth.uid() and created_at > now() - interval '24 hours') then
    raise exception 'too many requests';
  end if;
  insert into legacy_claims (owner, heir, heir_name, release_at)
  values (p_owner, auth.uid(), left(coalesce(nullif(p_name, ''), public.my_email()), 60), now() + make_interval(days => c.wait_days))
  returning release_at into r;
  perform public.legacy_notify(p_owner, null, 'Oddo — таны дурсамжийн өвийг нээлгэх хүсэлт ирлээ',
    'Дурсамжийн өвийг нээлгэх хүсэлт',
    left(coalesce(nullif(p_name, ''), public.my_email()), 60) || ' таны өвлүүлсэн дурсамжуудыг нээлгэх хүсэлт гаргалаа. ' ||
    'Хэрэв та ' || public.legacy_ymd(r) || ' хүртэл Oddo апп руу орохгүй бол дурсамжууд тань нээгдэнэ. ' ||
    'Та зүгээр л апп-аа нэг удаа нээхэд хүсэлт автоматаар цуцлагдана.');
  return r;
end $$;

-- «Өв нээлгэх» хүсэлт: эзний имэйлээр. Өв байгаа эсэхийг илчлэхгүйн тулд үр дүн үргэлж ижил (void).
create or replace function public.legacy_request(p_email text, p_name text default '') returns void
language plpgsql security definer set search_path = public as $$
declare o uuid;
begin
  if auth.uid() is null then raise exception 'sign in'; end if;
  if (select count(*) from legacy_reqlog where heir = auth.uid() and at > now() - interval '24 hours') >= 3 then
    raise exception 'rate limit';
  end if;
  insert into legacy_reqlog (heir) values (auth.uid());
  select id into o from auth.users where lower(email) = lower(trim(p_email)) limit 1;
  if o is null or o = auth.uid() or not public.legacy_is_heir(o) then return; end if;
  if not exists (select 1 from legacy_cfg where owner = o) then return; end if;
  if exists (select 1 from legacy_claims where owner = o and cancelled_at is null) then return; end if;
  perform public.legacy_claim(o, p_name);
exception when others then
  if sqlerrm in ('rate limit', 'sign in') then raise; end if;
end $$;

-- Өвлөгч өөрийн хүсэлтээ цуцлах
create or replace function public.legacy_cancel(p_owner uuid) returns void
language sql security definer set search_path = public as $$
  update legacy_claims set cancelled_at = now(), cancel_by = 'heir'
  where owner = p_owner and heir = auth.uid() and cancelled_at is null and release_at > now()
$$;

revoke execute on function public.legacy_request(text, text) from anon;
grant execute on function public.legacy_request(text, text) to authenticated;
revoke execute on function public.legacy_ping(), public.legacy_status(), public.legacy_claim(uuid, text), public.legacy_cancel(uuid),
  public.legacy_open(uuid), public.legacy_released(uuid), public.legacy_is_heir(uuid), public.legacy_can_read(text), public.is_paid(uuid) from anon;
revoke execute on function public.legacy_claim(uuid, text) from public, anon, authenticated;
grant execute on function public.legacy_ping(), public.legacy_status(), public.legacy_cancel(uuid),
  public.legacy_open(uuid), public.legacy_released(uuid), public.legacy_is_heir(uuid), public.legacy_can_read(text), public.is_paid(uuid) to authenticated;

-- «Надад өв байгаа эсэхийг шалгах»: эзэн нь 30+ хоног апп-аа нээгээгүй үед л өвлөгчид нэр нь харагдана.
-- Эзэн идэвхтэй байх үед өвлөгч юу ч харахгүй (урьдчилан нэхэх, дарамт үүсэхээс сэргийлнэ).
create or replace function public.legacy_check()
returns table (owner uuid, owner_name text, wait_days int, release_at timestamptz)
language sql stable security definer set search_path = public as $$
  select c.owner, c.owner_name, c.wait_days,
         (select k.release_at from legacy_claims k where k.owner = c.owner and k.cancelled_at is null order by k.created_at limit 1)
  from legacy_cfg c
  where public.legacy_is_heir(c.owner) and not public.legacy_released(c.owner)
    and c.last_seen < now() - interval '30 days'
    and exists (select 1 from legacy_packs p where p.owner = c.owner)
  order by c.owner_name
$$;
create or replace function public.legacy_request_owner(p_owner uuid, p_name text default '') returns timestamptz
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from legacy_cfg c where c.owner = p_owner and public.legacy_is_heir(c.owner)
                 and c.last_seen < now() - interval '30 days') then
    raise exception 'not available';
  end if;
  return public.legacy_claim(p_owner, p_name);
end $$;
revoke execute on function public.legacy_check(), public.legacy_request_owner(uuid, text) from public, anon;
grant execute on function public.legacy_check(), public.legacy_request_owner(uuid, text) to authenticated;

-- Файлууд: нээгдсэн бол өвлөгч тухайн дурсамжийн файлуудыг уншиж болно
drop policy if exists mem_legacy_read on storage.objects;
create policy mem_legacy_read on storage.objects for select to authenticated
  using (bucket_id = 'memories' and public.legacy_can_read(name));

-- Өдөр бүр: сануулга, нээгдсэн тухай мэдэгдэл
create or replace function public.legacy_tick() returns int
language plpgsql security definer set search_path = public as $$
declare c record; k record; h record; n int := 0; lead_days int; rel timestamptz;
begin
  -- 1) удаан ороогүй эзэнд сануулга (нээгдэхээс ~30 хоногийн өмнөөс 7 хоног тутам)
  for c in select * from legacy_cfg x where exists (select 1 from legacy_items i where i.owner = x.owner)
             and exists (select 1 from legacy_heirs hh where hh.owner = x.owner) loop
    lead_days := least(30, c.idle_days / 2);
    rel := c.last_seen + make_interval(days => c.idle_days);
    if rel > now() and rel - make_interval(days => lead_days) <= now()
       and (c.reminded_at is null or c.reminded_at < now() - interval '7 days') then
      perform public.legacy_notify(c.owner, null, 'Oddo — таныг санаж байна',
        'Та сайн байна уу?',
        'Та Oddo апп руу удаан ороогүй байна. ' || public.legacy_ymd(rel) || ' хүртэл орохгүй бол таны өвлүүлсэн дурсамжууд сонгосон хүмүүст тань нээгдэнэ. Апп-аа нэг удаа нээхэд хангалттай.');
      update legacy_cfg set reminded_at = now() where owner = c.owner; n := n + 1;
    end if;
    -- удаан ороогүйн улмаас нээгдсэн: өвлөгчдөд мэдэгдэх
    if rel <= now() and c.released_mail_at is null then
      for h in select distinct on (lower(email)) * from legacy_heirs where owner = c.owner loop
        perform public.legacy_notify((select id from auth.users u where lower(u.email) = lower(h.email) limit 1), h.email,
          'Oddo — ' || coalesce(nullif(c.owner_name, ''), 'хайртай хүн') || '-ийн дурсамжууд танд нээгдлээ',
          coalesce(nullif(c.owner_name, ''), 'Хайртай хүн') || ' танд дурсамжаа үлдээжээ',
          coalesce(nullif(c.owner_name, ''), 'Хайртай хүн') || ' таныг итгэлтэй хүнээ гэж сонгоод дурсамжуудаа танд өвлүүлсэн байна. ' || h.email || ' хаягаараа Oddo-д нэвтэрч «Миний дурсамж» хэсгээс үзээрэй.');
        n := n + 1;
      end loop;
      update legacy_cfg set released_mail_at = now() where owner = c.owner;
    end if;
  end loop;
  -- 2) хүсэлтээр нээгдэхэд 3 хоног үлдсэн: эзэнд дахин сануулах
  for k in select kk.*, cc.owner_name from legacy_claims kk join legacy_cfg cc on cc.owner = kk.owner
           where kk.cancelled_at is null and kk.late_mail_at is null and kk.release_at > now() and kk.release_at <= now() + interval '3 days' loop
    perform public.legacy_notify(k.owner, null, 'Oddo — дурсамжийн өв удахгүй нээгдэнэ',
      'Дурсамжийн өв удахгүй нээгдэнэ',
      k.heir_name || '-ийн гаргасан хүсэлтээр таны дурсамжууд ' || public.legacy_ymd(k.release_at) || '-нд нээгдэнэ. Цуцлах бол Oddo апп-аа нээгээрэй.');
    update legacy_claims set late_mail_at = now() where id = k.id; n := n + 1;
  end loop;
  -- 3) хүсэлтээр нээгдсэн: өвлөгчдөд мэдэгдэх
  for k in select kk.*, cc.owner_name from legacy_claims kk join legacy_cfg cc on cc.owner = kk.owner
           where kk.cancelled_at is null and kk.released_mail_at is null and kk.release_at <= now() loop
    for h in select distinct on (lower(email)) * from legacy_heirs where owner = k.owner loop
      perform public.legacy_notify((select id from auth.users u where lower(u.email) = lower(h.email) limit 1), h.email,
        'Oddo — ' || coalesce(nullif(k.owner_name, ''), 'хайртай хүн') || '-ийн дурсамжууд танд нээгдлээ',
        coalesce(nullif(k.owner_name, ''), 'Хайртай хүн') || ' танд дурсамжаа үлдээжээ',
        coalesce(nullif(k.owner_name, ''), 'Хайртай хүн') || '-ийн өвлүүлсэн дурсамжууд нээгдлээ. ' || h.email || ' хаягаараа Oddo-д нэвтэрч «Миний дурсамж» хэсгээс үзээрэй.');
      n := n + 1;
    end loop;
    update legacy_claims set released_mail_at = now() where id = k.id;
  end loop;
  return n;
end $$;
revoke execute on function public.legacy_tick() from public, anon, authenticated;

-- Хуваарь: өдөр бүр шалгаж, 15 минут тутам имэйл илгээнэ (pg_cron, pg_net шаардлагатай; supabase-push.sql-д асаагдсан)
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (select 1 from cron.job where jobname = 'oddo-legacy-tick') then perform cron.unschedule('oddo-legacy-tick'); end if;
    perform cron.schedule('oddo-legacy-tick', '13 1 * * *', 'select public.legacy_tick()');
    if to_regclass('public.push_keys') is not null and exists (select 1 from pg_extension where extname = 'pg_net') then
      if exists (select 1 from cron.job where jobname = 'oddo-legacy-mail') then perform cron.unschedule('oddo-legacy-mail'); end if;
      perform cron.schedule('oddo-legacy-mail', '*/15 * * * *', $c$
        select net.http_post(
          url := 'https://ywiwvssodziuxmpssdnt.supabase.co/functions/v1/legacy-mail',
          headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron', (select cron_token from public.push_keys where id = 1)),
          body := '{"run":true}'::jsonb,
          timeout_milliseconds := 25000)
      $c$);
    end if;
  end if;
end $$;

-- Хуучин (нэг өвтэй) тохиргоог «өв» болгон шилжүүлэх
do $$ declare c record; pid uuid; begin
  for c in select * from public.legacy_cfg x where exists (select 1 from public.legacy_heirs h where h.owner = x.owner and h.pack_id is null) loop
    insert into public.legacy_packs (owner, title, note, note_media, note_paths, mids)
    values (c.owner, '', c.note, c.note_media, c.note_paths, coalesce((select jsonb_agg(mid) from public.legacy_items i where i.owner = c.owner), '[]'::jsonb))
    returning id into pid;
    update public.legacy_heirs set pack_id = pid where owner = c.owner and pack_id is null;
  end loop;
end $$;
revoke execute on function public.legacy_in_pack(uuid) from anon;
grant execute on function public.legacy_in_pack(uuid), public.legacy_item_ok(uuid, text) to authenticated;

-- Дурсамжид файл (PDF, баримт бичиг гэх мэт) хавсаргах: memories bucket-ийн файлын төрлийн хязгаарыг авна
update storage.buckets set allowed_mime_types = null where id = 'memories';

-- Админ: имэйл илгээлтийг шалгах (тест имэйл дараалалд оруулаад шууд илгээгчийг дуудна)
alter table public.legacy_outbox add column if not exists req_id bigint;  -- pg_net хүсэлтийн дугаар (админы шалгалтад функцийн хариуг харуулна)

create or replace function public.admin_mail_test(p_to text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_req bigint; v_to text := lower(trim(coalesce(p_to, '')));
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  if v_to !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad email'; end if;
  insert into legacy_outbox (to_email, subject, title, body, cta)
  values (v_to, 'Oddo имэйл шалгалт', 'Имэйл ажиллаж байна ✓',
          'Энэ бол Oddo-ийн имэйл илгээлтийн туршилт. Та үүнийг уншиж байгаа бол өвлөгчдөд мэдэгдэл зөв очно.', 'Oddo нээх')
  returning id into v_id;
  begin
    select net.http_post(
      url := 'https://ywiwvssodziuxmpssdnt.supabase.co/functions/v1/legacy-mail',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron', (select cron_token from public.push_keys where id = 1)),
      body := '{"run":true}'::jsonb,
      timeout_milliseconds := 30000) into v_req;
    update legacy_outbox set req_id = v_req where id = v_id;
  exception when others then null; -- pg_net байхгүй бол 15 минутын cron илгээнэ
  end;
  return v_id;
end $$;

create or replace function public.admin_mail_status() returns json
language plpgsql security definer set search_path = public as $$
declare v_fn json;
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  -- legacy-mail функцийн сүүлийн хариу (403 = x-cron токен, 404 = функц байхгүй, 503 = SMTP нууц утга дутуу)
  begin
    execute $q$select json_agg(json_build_object('req', h.id, 'code', h.status_code, 'body', left(h.content::text, 400), 'err', h.error_msg, 'at', h.created) order by h.id desc)
      from net._http_response h where h.id in (select req_id from legacy_outbox where req_id is not null order by id desc limit 5)$q$ into v_fn;
  exception when others then v_fn := null; end;
  return json_build_object(
    'fn', coalesce(v_fn, '[]'::json),
    'pending', (select count(*) from legacy_outbox where sent_at is null and tries < 5),
    'failed',  (select count(*) from legacy_outbox where sent_at is null and tries >= 5),
    'sent_7',  (select count(*) from legacy_outbox where sent_at > now() - interval '7 days'),
    'recent',  coalesce((select json_agg(r) from (select id, to_email, subject, created_at, sent_at, tries, err, req_id
                 from legacy_outbox order by id desc limit 15) r), '[]'::json));
end $$;
revoke execute on function public.admin_mail_test(text), public.admin_mail_status() from public, anon;
grant execute on function public.admin_mail_test(text), public.admin_mail_status() to authenticated;

-- ===== Имэйлээр Oddo хэрэглэгчийг таних (өвлөгч, дурсамж илгээх үед нэрийг нь харуулж, буруу имэйлээс сэргийлнэ) =====
create or replace function public.user_lookup(p_email text) returns json
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then null else (
    select json_build_object('name', coalesce(nullif(display_name, ''), split_part(email, '@', 1)))
      from profiles where lower(email) = lower(trim(coalesce(p_email, ''))) limit 1) end
$$;
revoke all on function public.user_lookup(text) from public, anon;
grant execute on function public.user_lookup(text) to authenticated;
