-- Zulo: найз урих урамшуулал. Урьсан найз анх төлбөр төлөхөд хоёулаа +1 сар авна.
-- supabase-billing.sql, supabase-qpay-admin.sql, supabase-rewards.sql-ийн ДАРАА нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.

create table if not exists public.ref_codes (
  user_id uuid primary key references auth.users (id) on delete cascade,
  code    text not null unique,
  created_at timestamptz not null default now()
);
create table if not exists public.referrals (
  referee     uuid primary key references auth.users (id) on delete cascade,
  referrer    uuid not null references auth.users (id) on delete cascade,
  status      text not null default 'pending' check (status in ('pending','rewarded')),
  created_at  timestamptz not null default now(),
  rewarded_at timestamptz
);
create index if not exists referrals_referrer on public.referrals (referrer);
alter table public.ref_codes enable row level security;
alter table public.referrals enable row level security;
drop policy if exists rc_sel on public.ref_codes;  create policy rc_sel on public.ref_codes for select to authenticated using (user_id = auth.uid());
drop policy if exists rf_sel on public.referrals;  create policy rf_sel on public.referrals for select to authenticated using (referrer = auth.uid() or referee = auth.uid());
revoke all on public.ref_codes, public.referrals from anon, authenticated;
grant select on public.ref_codes, public.referrals to authenticated;
grant all on public.ref_codes, public.referrals to service_role;

-- Миний урилгын код ба дүн
create or replace function public.ref_my() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_code text; i int := 0;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select code into v_code from ref_codes where user_id = auth.uid();
  while v_code is null and i < 8 loop
    i := i + 1;
    begin
      insert into ref_codes (user_id, code) values (auth.uid(), lower(substr(replace(gen_random_uuid()::text, '-', ''), 1, 7))) returning code into v_code;
    exception when unique_violation then
      select code into v_code from ref_codes where user_id = auth.uid();
    end;
  end loop;
  return jsonb_build_object(
    'code', v_code,
    'invited', (select count(*) from referrals where referrer = auth.uid()),
    'paid', (select count(*) from referrals where referrer = auth.uid() and status = 'rewarded'),
    'referred', exists (select 1 from referrals where referee = auth.uid()),
    'referred_pending', exists (select 1 from referrals where referee = auth.uid() and status = 'pending'));
end $$;

-- Шинэ хэрэглэгч урилгын кодоор бүртгүүлсэн: ok | self | old | used | bad
create or replace function public.ref_claim(p_code text) returns text
language plpgsql security definer set search_path = public, auth as $$
declare v_ref uuid; v_created timestamptz;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select user_id into v_ref from ref_codes where code = lower(trim(p_code));
  if v_ref is null then return 'bad'; end if;
  if v_ref = auth.uid() then return 'self'; end if;
  if exists (select 1 from referrals where referee = auth.uid()) then return 'used'; end if;
  select created_at into v_created from auth.users where id = auth.uid();
  if v_created < now() - interval '14 days' or exists (select 1 from subscriptions where user_id = auth.uid() and paid_until is not null) then return 'old'; end if;
  insert into referrals (referee, referrer) values (auth.uid(), v_ref) on conflict do nothing;
  return 'ok';
end $$;

-- +N сар: үнэгүй хугацаа, төлсөн хугацааны аль хожуу өдрөөс нэмнэ (үлдсэн өдөр алдагдахгүй)
create or replace function public.ref_extend(p_uid uuid, p_months int) returns date
language plpgsql security definer set search_path = public, auth as $$
declare v_today date := (now() at time zone 'Asia/Ulaanbaatar')::date; v_trial date; v_paid date; v_until date;
begin
  select ((created_at at time zone 'Asia/Ulaanbaatar')::date + 14) into v_trial from auth.users where id = p_uid;
  select paid_until into v_paid from subscriptions where user_id = p_uid;
  v_until := greatest(v_today, coalesce(v_paid, v_today), coalesce(v_trial, v_today)) + make_interval(months => p_months);
  insert into subscriptions (user_id, paid_until, updated_at) values (p_uid, v_until, now())
  on conflict (user_id) do update set paid_until = excluded.paid_until, updated_at = now();
  return v_until;
end $$;

-- Төлбөр баталгаажмагц (гүйлгээ дуусахад, төлбөрийн сунгалтын ДАРАА) нэг удаа шагнана (найз жилд дээд тал нь 12 сар авна)
create or replace function public.ref_on_paid(p_uid uuid) returns void
language plpgsql security definer set search_path = public, auth as $$
declare r referrals; v1 date; v2 date; v_name text; v_cnt int;
begin
  update referrals set status = 'rewarded', rewarded_at = now() where referee = p_uid and status = 'pending' returning * into r;
  if r.referee is null then return; end if;
  select coalesce(nullif(p.display_name, ''), split_part(u.email, '@', 1)) into v_name from auth.users u left join profiles p on p.id = u.id where u.id = p_uid;
  v2 := ref_extend(p_uid, 1);
  insert into user_messages (user_id, kind, title, body, months, paid_until)
  values (p_uid, 'reward', '🎁 Урилгын бэлэг: +1 сар', 'Найзынхаа урилгаар нэгдсэн тул таны эрх 1 сараар нэмэгдлээ.', 1, v2);
  select count(*) into v_cnt from referrals where referrer = r.referrer and status = 'rewarded' and rewarded_at > now() - interval '1 year';
  if v_cnt <= 12 then
    v1 := ref_extend(r.referrer, 1);
    insert into user_messages (user_id, kind, title, body, months, paid_until)
    values (r.referrer, 'reward', '🎁 ' || coalesce(v_name, 'Найз') || ' нэгдлээ: +1 сар', 'Таны урьсан найз Zulo-гийн эрх авлаа. Баярлалаа! Таны эрх 1 сараар нэмэгдлээ.', 1, v1);
    if to_regclass('public.push_queue') is not null then
      insert into push_queue (user_id, title, body, url) values (r.referrer, '🎁 +1 сар бэлэг', coalesce(v_name, 'Найз') || ' таны урилгаар Zulo-д нэгдлээ', '?n=home');
    end if;
  end if;
end $$;

create or replace function public.ref_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (tg_table_name = 'qpay_invoices' and new.status = 'paid' and old.status is distinct from 'paid')
  or (tg_table_name = 'payment_requests' and new.status = 'approved' and old.status is distinct from 'approved') then
    perform ref_on_paid(new.user_id);
  end if;
  return new;
end $$;
drop trigger if exists ref_paid on public.qpay_invoices;
create constraint trigger ref_paid after update of status on public.qpay_invoices deferrable initially deferred for each row execute function public.ref_trg();
drop trigger if exists ref_paid on public.payment_requests;
create constraint trigger ref_paid after update of status on public.payment_requests deferrable initially deferred for each row execute function public.ref_trg();

revoke all on function public.ref_extend(uuid, int), public.ref_on_paid(uuid), public.ref_trg() from public, anon, authenticated;
revoke all on function public.ref_my(), public.ref_claim(text) from public, anon;
grant execute on function public.ref_my(), public.ref_claim(text) to authenticated;
grant execute on function public.ref_extend(uuid, int), public.ref_on_paid(uuid) to service_role;
