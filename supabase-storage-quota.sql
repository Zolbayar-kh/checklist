-- 💾 Хадгалалтын хязгаар: туршилт 1 GB, төлбөртэй 10 GB, нэмж худалдаж авсан GB (1 жилийн хугацаатай).
-- supabase-billing.sql, supabase-qpay-admin.sql-ийн дараа ажиллуулна. Дахин ажиллуулахад аюулгүй.

create table if not exists public.storage_extra (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users (id) on delete cascade,
  gb         int not null check (gb > 0 and gb <= 1000),
  until      date not null,
  source     text not null default 'qpay',
  created_at timestamptz not null default now()
);
create index if not exists storage_extra_user on public.storage_extra (user_id);
alter table public.storage_extra enable row level security;
drop policy if exists se_sel on public.storage_extra;
create policy se_sel on public.storage_extra for select to authenticated using (user_id = auth.uid());
revoke all on public.storage_extra from anon, authenticated;
grant select on public.storage_extra to authenticated;
grant all on public.storage_extra to service_role;

-- Хэрэглэгчийн ашигласан хэмжээ: бүх bucket дээрх өөрийн хуулсан файлууд
create or replace function public.storage_used(p_uid uuid) returns bigint
language sql stable security definer set search_path = public, storage as $$
  select coalesce(sum(coalesce((o.metadata ->> 'size')::bigint, 0)), 0)::bigint from storage.objects o
  where (o.bucket_id in ('memories','avatars','gifts') and (storage.foldername(o.name))[1] = p_uid::text)
     or (o.bucket_id in ('family','proofs') and (storage.foldername(o.name))[2] = p_uid::text)
$$;
revoke all on function public.storage_used(uuid) from public, anon, authenticated;

create or replace function public.my_storage() returns json
language plpgsql stable security definer set search_path = public, auth as $$
declare v_today date := (now() at time zone 'Asia/Ulaanbaatar')::date; v_paid boolean; v_extra int; v_base int;
begin
  if auth.uid() is null then return null; end if;
  select coalesce(paid_until >= v_today, false) into v_paid from subscriptions where user_id = auth.uid();
  v_base := case when coalesce(v_paid, false) then 10 else 1 end;
  select coalesce(sum(gb), 0) into v_extra from storage_extra where user_id = auth.uid() and until >= v_today;
  return json_build_object('used', storage_used(auth.uid()), 'base_gb', v_base, 'extra_gb', v_extra,
    'quota', (v_base + v_extra)::bigint * 1073741824,
    'extra', (select coalesce(json_agg(json_build_object('gb', gb, 'until', until) order by until), '[]'::json) from storage_extra where user_id = auth.uid() and until >= v_today));
end $$;
revoke all on function public.my_storage() from public, anon;
grant execute on function public.my_storage() to authenticated;

-- QPay: багцын төрөл (жилийн эрх эсвэл хадгалалт)
alter table public.qpay_invoices add column if not exists kind text not null default 'plan';
alter table public.qpay_invoices add column if not exists gb int not null default 0;

create or replace function public.qpay_mark_paid(p_id uuid, p_raw jsonb default null)
returns date language plpgsql security definer set search_path = public as $$
declare v_uid uuid; v_m int; v_kind text; v_gb int; v_until date; v_today date := (now() at time zone 'Asia/Ulaanbaatar')::date;
begin
  update qpay_invoices set status = 'paid', paid_at = now(), raw = coalesce(p_raw, raw)
   where id = p_id and status = 'pending' returning user_id, months, kind, gb into v_uid, v_m, v_kind, v_gb;
  if v_uid is null then return (select paid_until from qpay_invoices where id = p_id); end if;
  if v_kind = 'storage' then
    v_until := v_today + make_interval(months => v_m);
    insert into storage_extra (user_id, gb, until, source) values (v_uid, v_gb, v_until, 'qpay');
  else
    v_until := pay_extend(v_uid, v_m);
    update payment_requests set status = 'approved' where user_id = v_uid and status = 'pending';
  end if;
  update qpay_invoices set paid_until = v_until where id = p_id;
  return v_until;
end $$;
revoke all on function public.qpay_mark_paid(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.qpay_mark_paid(uuid, jsonb) to service_role;

-- АДМИН: гараар хадгалалт нэмэх (дансаар төлсөн үед)
create or replace function public.admin_grant_storage(p_user uuid, p_gb int, p_months int default 12) returns date
language plpgsql security definer set search_path = public as $$
declare v_until date := (now() at time zone 'Asia/Ulaanbaatar')::date + make_interval(months => p_months);
begin
  perform admin_check();
  insert into storage_extra (user_id, gb, until, source) values (p_user, p_gb, v_until, 'admin');
  return v_until;
end $$;
revoke all on function public.admin_grant_storage(uuid, int, int) from public, anon;
grant execute on function public.admin_grant_storage(uuid, int, int) to authenticated;
