-- Zulo: утсан дээр ирэх push мэдэгдэл (Web Push).
-- 1) Эхлээд "push" Edge Function-ийг байршуулна (README-г үзнэ үү).
-- 2) Дараа нь энэ файлыг Supabase → SQL Editor дээр нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.
-- Нууц түлхүүрүүд (VAPID) серверт автоматаар үүсч, зөвхөн серверийн функц уншина.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Төхөөрөмж бүрийн push хаяг
create table if not exists public.push_subs (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users (id) on delete cascade,
  endpoint   text not null unique,
  p256dh     text not null,
  auth       text not null,
  tz         text not null default 'Asia/Ulaanbaatar',
  ua         text not null default '',
  created_at timestamptz not null default now(),
  last_ok    timestamptz
);
create index if not exists push_subs_user on public.push_subs (user_id);
alter table public.push_subs enable row level security;
drop policy if exists ps_select on public.push_subs;
create policy ps_select on public.push_subs for select to authenticated using (user_id = auth.uid());
drop policy if exists ps_delete on public.push_subs;
create policy ps_delete on public.push_subs for delete to authenticated using (user_id = auth.uid());
grant select, delete on public.push_subs to authenticated;

-- Нэг төхөөрөмж өөр бүртгэлээр нэвтэрвэл хуучин бүртгэлийн мэдэгдэл тэр төхөөрөмжид очихгүй
create or replace function public.push_register(p_endpoint text, p_p256dh text, p_auth text, p_tz text default 'Asia/Ulaanbaatar', p_ua text default '')
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_endpoint !~ '^https://' or length(p_endpoint) > 1000 then raise exception 'bad endpoint'; end if;
  delete from push_subs where endpoint = p_endpoint and user_id <> auth.uid();
  insert into push_subs (user_id, endpoint, p256dh, auth, tz, ua)
  values (auth.uid(), p_endpoint, left(p_p256dh, 200), left(p_auth, 100), coalesce(nullif(left(p_tz, 60), ''), 'Asia/Ulaanbaatar'), left(coalesce(p_ua, ''), 300))
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, tz = excluded.tz, ua = excluded.ua;
end $$;
revoke all on function public.push_register(text, text, text, text, text) from public, anon;
grant execute on function public.push_register(text, text, text, text, text) to authenticated;

-- Илгээсэн мэдэгдлийн тэмдэглэл (нэг зүйлийг хоёр удаа илгээхгүй)
create table if not exists public.push_log (
  user_id uuid not null,
  key     text not null,
  sent_at timestamptz not null default now(),
  primary key (user_id, key)
);
alter table public.push_log enable row level security;

-- Шууд илгээх мэдэгдлийн дараалал (ажил оноогдох, сэтгэгдэл)
create table if not exists public.push_queue (
  id         bigserial primary key,
  user_id    uuid not null,
  title      text not null,
  body       text not null default '',
  url        text not null default '',
  created_at timestamptz not null default now()
);
alter table public.push_queue enable row level security;

-- Серверийн түлхүүр. Хэрэглэгчид уншиж чадахгүй (policy байхгүй).
create table if not exists public.push_keys (
  id            int primary key default 1 check (id = 1),
  vapid_private jsonb,
  vapid_public  text,
  cron_token    text not null default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
);
insert into public.push_keys (id) values (1) on conflict (id) do nothing;
alter table public.push_keys enable row level security;
revoke all on public.push_keys, public.push_log, public.push_queue from anon, authenticated;
-- серверийн функц (service_role) бүх push хүснэгт болон апп-ийн өгөгдлийг унших эрхтэй байх
grant all on public.push_keys, public.push_log, public.push_queue, public.push_subs to service_role;
grant usage, select on sequence public.push_queue_id_seq to service_role;
grant select on public.app_state, public.project_tasks to service_role;

-- Багийн ажил оноогдоход мэдэгдэх
create or replace function public.push_on_assign() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.assignee is not null and new.assignee is distinct from auth.uid()
     and (tg_op = 'INSERT' or new.assignee is distinct from old.assignee) then
    insert into push_queue (user_id, title, body, url)
    select new.assignee, 'Танд шинэ ажил оноогдлоо', new.title || ' · ' || p.name, '?n=pj:' || new.project_id
    from projects p where p.id = new.project_id;
  end if;
  return new;
end $$;
drop trigger if exists push_assign on public.project_tasks;
create trigger push_assign after insert or update of assignee on public.project_tasks
  for each row execute function public.push_on_assign();

-- Миний ажил дээр сэтгэгдэл бичигдэхэд мэдэгдэх (сэтгэгдлийн хүснэгт байгаа бол)
do $$ begin
  if to_regclass('public.project_comments') is not null then
    create or replace function public.push_on_comment() returns trigger
    language plpgsql security definer set search_path = public as $f$
    declare t record; who text;
    begin
      select id, title, assignee, project_id into t from project_tasks where id = new.task_id;
      if t.assignee is not null and t.assignee is distinct from new.author then
        select coalesce(nullif(display_name, ''), split_part(email, '@', 1)) into who from profiles where id = new.author;
        insert into push_queue (user_id, title, body, url)
        values (t.assignee, coalesce(who, 'Гишүүн') || ' сэтгэгдэл бичлээ', t.title || ': ' || left(new.body, 120), '?n=pj:' || t.project_id);
      end if;
      return new;
    end $f$;
    drop trigger if exists push_comment on public.project_comments;
    create trigger push_comment after insert on public.project_comments
      for each row execute function public.push_on_comment();
  end if;
end $$;

-- 5 минут тутам серверийн функцийг дуудна
do $$ begin
  if exists (select 1 from cron.job where jobname = 'zulo-push') then perform cron.unschedule('zulo-push'); end if;
end $$;
select cron.schedule('zulo-push', '*/5 * * * *', $c$
  select net.http_post(
    url := 'https://ywiwvssodziuxmpssdnt.supabase.co/functions/v1/push',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron', (select cron_token from public.push_keys where id = 1)),
    body := '{"run":true}'::jsonb,
    timeout_milliseconds := 25000
  )
$c$);

-- ===== Апп доторх «Мэдэгдэл» жагсаалт: push илгээгдэх бүрийн хуулбар =====
-- Цомогт нэмэгдэх, дурсамж ирэх гэх мэт бүх хувийн мэдэгдэл апп-ын Мэдэгдэл хэсэгт ч харагдана. Дахин ажиллуулахад аюулгүй.
create table if not exists public.user_notices (
  id         bigserial primary key,
  user_id    uuid not null references auth.users (id) on delete cascade,
  title      text not null,
  body       text not null default '',
  url        text not null default '',
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index if not exists user_notices_user on public.user_notices (user_id, id desc);
alter table public.user_notices enable row level security;
drop policy if exists un_own_sel on public.user_notices;
create policy un_own_sel on public.user_notices for select to authenticated using (user_id = auth.uid());
drop policy if exists un_own_upd on public.user_notices;
create policy un_own_upd on public.user_notices for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists un_own_del on public.user_notices;
create policy un_own_del on public.user_notices for delete to authenticated using (user_id = auth.uid());

create or replace function public.push_queue_copy() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into user_notices (user_id, title, body, url) values (new.user_id, new.title, new.body, new.url);
  return new;
exception when others then return new;
end $$;
drop trigger if exists push_queue_copy on public.push_queue;
create trigger push_queue_copy after insert on public.push_queue for each row execute function public.push_queue_copy();

-- 90 хоногоос хуучин мэдэгдлийг цэвэрлэнэ
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('oddo-notices-clean', '40 2 * * *', $c$delete from public.user_notices where created_at < now() - interval '90 days'$c$);
  end if;
exception when others then null; end $$;
