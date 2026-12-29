-- Zulo: медиа багийн чагтын түүх. «Шинэ цуглаан эхлүүлэх» дарах бүрт өмнөх цуглааны
-- үүрэг бүр, хариуцагч, хэн юуг хэдэн цагт чагталсныг хадгална. Дараа нь харьцуулж дүгнэнэ.
-- supabase-projects.sql-ийн ДАРАА нэг удаа ажиллуулна. Дахин ажиллуулахад аюулгүй.

create table if not exists public.mk_sessions (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references public.projects (id) on delete cascade,
  service_day date,
  data        jsonb not null default '[]'::jsonb,
  created_by  uuid references auth.users (id) on delete set null,
  created_at  timestamptz not null default now()
);
create index if not exists mk_sessions_project on public.mk_sessions (project_id, created_at desc);
alter table public.mk_sessions enable row level security;

drop policy if exists mks_sel on public.mk_sessions;
create policy mks_sel on public.mk_sessions for select to authenticated using (public.is_project_member(project_id));
drop policy if exists mks_ins on public.mk_sessions;
create policy mks_ins on public.mk_sessions for insert to authenticated
  with check (public.is_project_member(project_id) and created_by = auth.uid() and pg_column_size(data) < 200000);
drop policy if exists mks_del on public.mk_sessions;
create policy mks_del on public.mk_sessions for delete to authenticated using (public.is_project_owner(project_id));

revoke all on public.mk_sessions from anon;
grant select, insert, delete on public.mk_sessions to authenticated;
grant all on public.mk_sessions to service_role;

-- Долоо хоног бүрийн хуваарь: аль өдөр, ямар үүргийг хэн хариуцах вэ
create table if not exists public.mk_roster (
  project_id  uuid not null references public.projects (id) on delete cascade,
  service_day date not null,
  role        text not null check (char_length(role) <= 20),
  user_id     uuid references auth.users (id) on delete set null,
  updated_at  timestamptz not null default now(),
  primary key (project_id, service_day, role)
);
create table if not exists public.mk_cfg (
  project_id uuid primary key references public.projects (id) on delete cascade,
  weekday    smallint not null default 0 check (weekday between 0 and 6),
  at         text not null default '10:00' check (char_length(at) <= 5),
  only_assignee boolean not null default true
);
alter table public.mk_roster enable row level security;
alter table public.mk_cfg enable row level security;
drop policy if exists mkr_all on public.mk_roster;
create policy mkr_all on public.mk_roster for all to authenticated
  using (public.is_project_member(project_id)) with check (public.is_project_member(project_id));
drop policy if exists mkc_sel on public.mk_cfg;
create policy mkc_sel on public.mk_cfg for select to authenticated using (public.is_project_member(project_id));
drop policy if exists mkc_w on public.mk_cfg;
create policy mkc_w on public.mk_cfg for all to authenticated
  using (public.is_project_owner(project_id)) with check (public.is_project_owner(project_id));
revoke all on public.mk_roster, public.mk_cfg from anon;
grant select, insert, update, delete on public.mk_roster, public.mk_cfg to authenticated;
grant all on public.mk_roster, public.mk_cfg to service_role;

-- Давтагддаг чеклистийн өргөтгөл: долоо хоногт хэд хэдэн өдөр (жишээ нь Лхагва 19:00, Ням 10:00),
-- мөн ямар ч төслийг «давтагддаг чеклист» болгох тэмдэг.
alter table public.mk_cfg add column if not exists days jsonb;
alter table public.projects add column if not exists checklist boolean not null default false;
-- Давтагддаг чеклистийн үүрэг (энгийн ажлаас ялгах тэмдэг)
alter table public.project_tasks add column if not exists ck_role boolean not null default false;
-- supabase-roles.sql ажилласан бол засах эрхийг «editor»-оор хязгаарлана
do $$
begin
  if to_regprocedure('public.is_project_editor(uuid)') is not null then
    execute 'drop policy if exists mkr_all on public.mk_roster';
    execute 'drop policy if exists mkr_sel on public.mk_roster';
    execute 'drop policy if exists mkr_w on public.mk_roster';
    execute 'create policy mkr_sel on public.mk_roster for select to authenticated using (public.is_project_member(project_id))';
    execute 'create policy mkr_w on public.mk_roster for all to authenticated using (public.is_project_editor(project_id)) with check (public.is_project_editor(project_id))';
    execute 'drop policy if exists mkc_w on public.mk_cfg';
    execute 'create policy mkc_w on public.mk_cfg for all to authenticated using (public.is_project_editor(project_id)) with check (public.is_project_editor(project_id))';
    execute 'drop policy if exists mks_ins on public.mk_sessions';
    execute 'create policy mks_ins on public.mk_sessions for insert to authenticated with check (public.is_project_editor(project_id) and created_by = auth.uid() and pg_column_size(data) < 200000)';
    execute 'drop policy if exists mks_del on public.mk_sessions';
    execute 'create policy mks_del on public.mk_sessions for delete to authenticated using (public.is_project_editor(project_id))';
  end if;
end $$;
