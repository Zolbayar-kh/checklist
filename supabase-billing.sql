-- Zulo: эрх (14 хоног үнэгүй, дараа нь жилийн төлбөр), төлбөрийн мэдэгдэл, санал хүсэлт.
-- Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.

-- 1) Төлбөртэй эрх. Хэрэглэгч өөрийнхөө мөрийг л харна, өөрчилж чадахгүй.
create table if not exists public.subscriptions (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  paid_until date,
  plan       text not null default 'year',
  note       text,
  updated_at timestamptz not null default now()
);
alter table public.subscriptions enable row level security;
drop policy if exists sub_select on public.subscriptions;
create policy sub_select on public.subscriptions for select to authenticated using (user_id = auth.uid());
revoke all on public.subscriptions from anon, authenticated;
grant select on public.subscriptions to authenticated;

-- 2) "Төлбөр төлсөн" гэсэн мэдэгдэл. Хэрэглэгч нэмж, өөрийнхөө мэдэгдлийг харна.
create table if not exists public.payment_requests (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  email      text,
  amount     integer not null default 29000 check (amount between 0 and 10000000),
  ref        text check (char_length(ref) <= 200),
  status     text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now()
);
alter table public.payment_requests enable row level security;
drop policy if exists pr_select on public.payment_requests;
create policy pr_select on public.payment_requests for select to authenticated using (user_id = auth.uid());
drop policy if exists pr_insert on public.payment_requests;
create policy pr_insert on public.payment_requests for insert to authenticated
  with check (user_id = auth.uid() and status = 'pending');
revoke all on public.payment_requests from anon, authenticated;
grant select, insert on public.payment_requests to authenticated;

-- 3) Санал хүсэлт, алдааны мэдээлэл.
create table if not exists public.feedback (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  email      text,
  kind       text not null default 'idea' check (kind in ('idea','bug','other')),
  body       text not null check (char_length(body) between 1 and 4000),
  meta       jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table public.feedback enable row level security;
drop policy if exists fb_insert on public.feedback;
create policy fb_insert on public.feedback for insert to authenticated with check (user_id = auth.uid());
drop policy if exists fb_select on public.feedback;
create policy fb_select on public.feedback for select to authenticated using (user_id = auth.uid());
revoke all on public.feedback from anon, authenticated;
grant select, insert on public.feedback to authenticated;

-- 4) Миний эрх. Туршилт = бүртгүүлсэн өдөр (нээлтээс өмнө бүртгүүлсэн бол нээлтийн өдөр) + 14 хоног.
create or replace function public.my_access()
returns json language sql stable security definer set search_path = public, auth as $$
  select json_build_object(
    'trial_end',  (greatest(u.created_at, timestamptz '2026-12-31 00:00:00+08') + interval '14 days')::date,
    'paid_until', s.paid_until,
    'server_today', (now() at time zone 'Asia/Ulaanbaatar')::date,
    'active', (now() at time zone 'Asia/Ulaanbaatar')::date <= (greatest(u.created_at, timestamptz '2026-12-31 00:00:00+08') + interval '14 days')::date
              or coalesce(s.paid_until >= (now() at time zone 'Asia/Ulaanbaatar')::date, false)
  )
  from auth.users u left join public.subscriptions s on s.user_id = u.id
  where u.id = auth.uid();
$$;
revoke all on function public.my_access() from public, anon;
grant execute on function public.my_access() to authenticated;

-- 5) АДМИН: төлбөр баталгаажуулах. Зөвхөн SQL Editor-оос ажиллуулна (апп-аас дуудах боломжгүй).
--    Жишээ:  select public.grant_access('user@example.com', 12);   -- 12 сар сунгана
create or replace function public.grant_access(p_email text, p_months int default 12)
returns date language plpgsql security definer set search_path = public, auth as $$
declare v_uid uuid; v_until date; v_base date; v_trial date; v_today date := (now() at time zone 'Asia/Ulaanbaatar')::date;
begin
  select id, (greatest(created_at, timestamptz '2026-12-31 00:00:00+08') + interval '14 days')::date
    into v_uid, v_trial from auth.users where lower(email) = lower(trim(p_email));
  if v_uid is null then raise exception 'Ийм имэйлтэй хэрэглэгч олдсонгүй: %', p_email; end if;
  -- үлдсэн үнэгүй өдрүүд болон өмнө төлсөн хугацаа алдагдахгүй: хамгийн сүүлийн огнооноос сунгана
  select greatest(v_today, v_trial, coalesce(paid_until, v_today)) into v_base from public.subscriptions where user_id = v_uid;
  v_base := coalesce(v_base, greatest(v_today, v_trial));
  insert into public.subscriptions (user_id, paid_until, updated_at)
  values (v_uid, v_base + make_interval(months => p_months), now())
  on conflict (user_id) do update set paid_until = excluded.paid_until, updated_at = now()
  returning paid_until into v_until;
  update public.payment_requests set status = 'approved' where user_id = v_uid and status = 'pending';
  return v_until;
end $$;
revoke all on function public.grant_access(text, int) from public, anon, authenticated;

-- 6) АДМИН: хүлээгдэж буй төлбөрүүдийг харах.
--    select * from public.payment_requests where status = 'pending' order by created_at;
--    select * from public.feedback order by created_at desc;
