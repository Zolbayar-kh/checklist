-- Төслийн ажлын сэтгэгдэл (comments).
-- supabase-projects.sql-ийг ажиллуулсны дараа Supabase → SQL Editor дээр нэг удаа ажиллуулна.
-- Дахин ажиллуулахад аюулгүй.

create table if not exists public.project_comments (
  id         uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects (id) on delete cascade,
  task_id    uuid not null references public.project_tasks (id) on delete cascade,
  author     uuid default auth.uid() references public.profiles (id) on delete set null,
  body       text not null check (char_length(body) between 1 and 2000),
  created_at timestamptz not null default now()
);
create index if not exists project_comments_task on public.project_comments (task_id, created_at);
create index if not exists project_comments_project on public.project_comments (project_id, created_at);

alter table public.project_comments enable row level security;

drop policy if exists pc_select on public.project_comments;
create policy pc_select on public.project_comments for select to authenticated
  using (public.is_project_member(project_id));

drop policy if exists pc_insert on public.project_comments;
create policy pc_insert on public.project_comments for insert to authenticated
  with check (
    author = auth.uid()
    and public.is_project_member(project_id)
    and exists (select 1 from public.project_tasks t where t.id = task_id and t.project_id = project_comments.project_id)
  );

drop policy if exists pc_delete on public.project_comments;
create policy pc_delete on public.project_comments for delete to authenticated
  using (author = auth.uid() or public.is_project_owner(project_id));

grant select, insert, delete on public.project_comments to authenticated;

-- realtime
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'project_comments') then
    alter publication supabase_realtime add table public.project_comments;
  end if;
end $$;
