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
