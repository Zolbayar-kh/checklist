-- Zulo: QPay автомат төлбөр + админ самбар.
-- supabase-billing.sql-ийн ДАРАА Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.
-- ХАМГИЙН ДООД мөрөнд өөрийн имэйлээ админаар бүртгэнэ.

-- ===================== QPay =====================
create table if not exists public.qpay_invoices (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references auth.users (id) on delete cascade,
  amount          integer not null check (amount > 0),
  months          integer not null default 12 check (months between 1 and 36),
  qpay_invoice_id text unique,
  status          text not null default 'pending' check (status in ('pending','paid','cancelled')),
  qr_text         text,
  qr_image        text,
  short_url       text,
  urls            jsonb not null default '[]'::jsonb,
  raw             jsonb,
  created_at      timestamptz not null default now(),
  paid_at         timestamptz,
  paid_until      date
);
create index if not exists qpay_invoices_user on public.qpay_invoices (user_id, created_at desc);
alter table public.qpay_invoices enable row level security;
drop policy if exists qi_select on public.qpay_invoices;
create policy qi_select on public.qpay_invoices for select to authenticated using (user_id = auth.uid());
revoke all on public.qpay_invoices from anon, authenticated;
grant select on public.qpay_invoices to authenticated;
grant all on public.qpay_invoices to service_role;

-- Эрх сунгах (төлбөр баталгаажсан өдрөөс; идэвхтэй эрх дээр сунгавал үлдсэн хугацаан дээр нэмнэ)
create or replace function public.pay_extend(p_uid uuid, p_months int default 12)
returns date language plpgsql security definer set search_path = public as $$
declare v_today date := (now() at time zone 'Asia/Ulaanbaatar')::date; v_base date; v_until date;
begin
  select greatest(v_today, coalesce(paid_until, v_today)) into v_base from subscriptions where user_id = p_uid;
  v_base := coalesce(v_base, v_today);
  insert into subscriptions (user_id, paid_until, updated_at) values (p_uid, v_base + make_interval(months => p_months), now())
  on conflict (user_id) do update set paid_until = excluded.paid_until, updated_at = now()
  returning paid_until into v_until;
  return v_until;
end $$;
revoke all on function public.pay_extend(uuid, int) from public, anon, authenticated;
grant execute on function public.pay_extend(uuid, int) to service_role;

-- QPay төлбөр орсон: нэг нэхэмжлэлээр зөвхөн нэг удаа сунгана
create or replace function public.qpay_mark_paid(p_id uuid, p_raw jsonb default null)
returns date language plpgsql security definer set search_path = public as $$
declare v_uid uuid; v_m int; v_until date;
begin
  update qpay_invoices set status = 'paid', paid_at = now(), raw = coalesce(p_raw, raw)
   where id = p_id and status = 'pending' returning user_id, months into v_uid, v_m;
  if v_uid is null then return (select paid_until from qpay_invoices where id = p_id); end if;
  v_until := pay_extend(v_uid, v_m);
  update qpay_invoices set paid_until = v_until where id = p_id;
  update payment_requests set status = 'approved' where user_id = v_uid and status = 'pending';
  return v_until;
end $$;
revoke all on function public.qpay_mark_paid(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.qpay_mark_paid(uuid, jsonb) to service_role;
grant select on public.subscriptions to service_role;

-- ===================== Админ =====================
create table if not exists public.admins (user_id uuid primary key references auth.users (id) on delete cascade);
alter table public.admins enable row level security;
revoke all on public.admins from anon, authenticated;
alter table public.feedback add column if not exists handled boolean not null default false;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where user_id = auth.uid())
$$;
grant execute on function public.is_admin() to authenticated;

create or replace function public.admin_check() returns void
language plpgsql stable security definer set search_path = public as $$
begin if not exists (select 1 from admins where user_id = auth.uid()) then raise exception 'forbidden'; end if; end $$;
revoke all on function public.admin_check() from public, anon;
grant execute on function public.admin_check() to authenticated;

-- нэг хэрэглэгчийн эрхийн төлөв
create or replace function public.acc_state(p_created timestamptz, p_paid date) returns text
language sql immutable as $$
  select case
    when p_paid is not null and p_paid >= (now() at time zone 'Asia/Ulaanbaatar')::date then 'paid'
    when (p_created at time zone 'Asia/Ulaanbaatar')::date + 14 >= (now() at time zone 'Asia/Ulaanbaatar')::date then 'trial'
    else 'expired' end
$$;

create or replace function public.admin_stats() returns json
language plpgsql stable security definer set search_path = public, auth as $$
declare r json; t date := (now() at time zone 'Asia/Ulaanbaatar')::date;
begin
  perform admin_check();
  select json_build_object(
    'users',      (select count(*) from auth.users),
    'new_today',  (select count(*) from auth.users where (created_at at time zone 'Asia/Ulaanbaatar')::date = t),
    'new_7',      (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'new_30',     (select count(*) from auth.users where created_at > now() - interval '30 days'),
    'active_1',   (select count(*) from app_state where updated_at > now() - interval '1 day'),
    'active_7',   (select count(*) from app_state where updated_at > now() - interval '7 days'),
    'paid',       (select count(*) from auth.users u left join subscriptions s on s.user_id = u.id where acc_state(u.created_at, s.paid_until) = 'paid'),
    'trial',      (select count(*) from auth.users u left join subscriptions s on s.user_id = u.id where acc_state(u.created_at, s.paid_until) = 'trial'),
    'expired',    (select count(*) from auth.users u left join subscriptions s on s.user_id = u.id where acc_state(u.created_at, s.paid_until) = 'expired'),
    'revenue',    (select coalesce(sum(amount), 0) from qpay_invoices where status = 'paid'),
    'revenue_30', (select coalesce(sum(amount), 0) from qpay_invoices where status = 'paid' and paid_at > now() - interval '30 days'),
    'pending_manual', (select count(*) from payment_requests where status = 'pending'),
    'feedback_open',  (select count(*) from feedback where not handled),
    'push_devices',   (select count(*) from push_subs),
    'projects',   (select count(*) from projects),
    'expiring_7', (select count(*) from auth.users u left join subscriptions s on s.user_id = u.id
                    where (acc_state(u.created_at, s.paid_until) = 'trial' and (u.created_at at time zone 'Asia/Ulaanbaatar')::date + 14 <= t + 7)
                       or (acc_state(u.created_at, s.paid_until) = 'paid' and s.paid_until <= t + 7))
  ) into r;
  return r;
end $$;

create or replace function public.admin_signups(p_days int default 30)
returns table (d date, signups bigint, payments bigint)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform admin_check();
  return query
  select g::date,
    (select count(*) from auth.users u where (u.created_at at time zone 'Asia/Ulaanbaatar')::date = g::date),
    (select count(*) from qpay_invoices q where q.status = 'paid' and (q.paid_at at time zone 'Asia/Ulaanbaatar')::date = g::date)
  from generate_series((now() at time zone 'Asia/Ulaanbaatar')::date - (greatest(p_days, 1) - 1), (now() at time zone 'Asia/Ulaanbaatar')::date, interval '1 day') g;
end $$;

create or replace function public.admin_users(p_q text default '', p_state text default '', p_limit int default 100, p_offset int default 0)
returns table (id uuid, email text, created_at timestamptz, last_sign_in_at timestamptz, last_sync timestamptz,
               state text, trial_end date, paid_until date, items int, plans int, tx int, projects bigint, devices bigint, paid_total bigint)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform admin_check();
  return query
  select u.id, u.email::text, u.created_at, u.last_sign_in_at, a.updated_at,
         acc_state(u.created_at, s.paid_until), (u.created_at at time zone 'Asia/Ulaanbaatar')::date + 14, s.paid_until,
         coalesce(jsonb_array_length(case when jsonb_typeof(a.data->'items') = 'array' then a.data->'items' end), 0),
         coalesce(jsonb_array_length(case when jsonb_typeof(a.data->'plans') = 'array' then a.data->'plans' end), 0),
         coalesce(jsonb_array_length(case when jsonb_typeof(a.data->'tx') = 'array' then a.data->'tx' end), 0),
         (select count(*) from project_members m where m.user_id = u.id),
         (select count(*) from push_subs p where p.user_id = u.id),
         (select coalesce(sum(q.amount), 0) from qpay_invoices q where q.user_id = u.id and q.status = 'paid')
  from auth.users u
  left join subscriptions s on s.user_id = u.id
  left join app_state a on a.user_id = u.id
  where (coalesce(p_q, '') = '' or u.email ilike '%' || p_q || '%')
    and (coalesce(p_state, '') = '' or acc_state(u.created_at, s.paid_until) = p_state)
  order by u.created_at desc
  limit least(greatest(p_limit, 1), 500) offset greatest(p_offset, 0);
end $$;

drop function if exists public.admin_payments(int);
create or replace function public.admin_payments(p_limit int default 200)
returns table (kind text, id text, user_id uuid, email text, amount int, status text, created_at timestamptz, paid_at timestamptz, ref text, paid_until date)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform admin_check();
  return query
  select * from (
    select 'qpay'::text, q.id::text, q.user_id, u.email::text, q.amount, q.status, q.created_at, q.paid_at, q.qpay_invoice_id, q.paid_until
      from qpay_invoices q join auth.users u on u.id = q.user_id
    union all
    select 'manual'::text, r.id::text, r.user_id, coalesce(r.email, u.email)::text, r.amount, r.status, r.created_at, null::timestamptz, r.ref, null::date
      from payment_requests r join auth.users u on u.id = r.user_id
  ) x order by x.created_at desc limit least(greatest(p_limit, 1), 1000);
end $$;

create or replace function public.admin_feedback(p_limit int default 200)
returns table (id uuid, email text, kind text, body text, meta jsonb, handled boolean, created_at timestamptz)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform admin_check();
  return query select f.id, coalesce(f.email, u.email)::text, f.kind, f.body, f.meta, f.handled, f.created_at
    from feedback f left join auth.users u on u.id = f.user_id order by f.handled, f.created_at desc limit least(greatest(p_limit, 1), 1000);
end $$;

create or replace function public.admin_feedback_done(p_id uuid, p_done boolean default true) returns void
language plpgsql security definer set search_path = public as $$
begin perform admin_check(); update feedback set handled = p_done where id = p_id; end $$;

-- Гараар эрх сунгах (дансаар төлсөн, бэлэг, засвар). Сөрөг сар өгвөл хасна.
create or replace function public.admin_grant(p_user uuid, p_months int default 12) returns date
language plpgsql security definer set search_path = public as $$
declare v date;
begin
  perform admin_check();
  if p_months = 0 or abs(p_months) > 36 then raise exception 'months must be between -36 and 36'; end if;
  if p_months > 0 then v := pay_extend(p_user, p_months);
  else update subscriptions set paid_until = paid_until + make_interval(months => p_months), updated_at = now() where user_id = p_user returning paid_until into v; end if;
  update payment_requests set status = 'approved' where user_id = p_user and status = 'pending' and p_months > 0;
  return v;
end $$;

create or replace function public.admin_reject(p_request uuid) returns void
language plpgsql security definer set search_path = public as $$
begin perform admin_check(); update payment_requests set status = 'rejected' where id = p_request and status = 'pending'; end $$;

do $$ declare f text; begin
  foreach f in array array['admin_stats()','admin_signups(int)','admin_users(text,text,int,int)','admin_payments(int)','admin_feedback(int)',
                           'admin_feedback_done(uuid,boolean)','admin_grant(uuid,int)','admin_reject(uuid)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ===================== Админ болох =====================
-- Өөрийн имэйлээ энд бичнэ (шаардлагатай бол хэд хэдэн мөр нэмж болно):
insert into public.admins (user_id) select id from auth.users where lower(email) = lower('moigroup2k@gmail.com') on conflict do nothing;
