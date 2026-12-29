-- Төслийн гишүүдийн эрх (role)
--   owner  — Эзэн: бүгдийг, эрх өөрчлөх, төсөл устгах
--   editor — Засах, нэмэх: ажил/үүрэг/чагт засах, хуваарь гаргах, гишүүн урих
--   member — Харах, чагтлах: зөвхөн харж, чагт/төлөв дарна, сэтгэгдэл бичнэ
-- supabase-projects.sql-ийн дараа ажиллуулна. Дахин ажиллуулахад аюулгүй.

-- 1. Шинэ эрх нэмэх. Анх удаа ажиллуулахад одоо байгаа бүх гишүүнийг «editor» болгоно
--    (өмнө нь гишүүд бүгд засах эрхтэй байсан тул юу ч алдагдахгүй).
do $$
declare v_def text;
begin
  select pg_get_constraintdef(c.oid) into v_def from pg_constraint c
   where c.conrelid = 'public.project_members'::regclass and c.contype = 'c' and pg_get_constraintdef(c.oid) like '%role%';
  if v_def is null or v_def not like '%editor%' then
    alter table public.project_members drop constraint if exists project_members_role_check;
    update public.project_members set role = 'editor' where role = 'member';
    alter table public.project_members add constraint project_members_role_check check (role in ('owner','editor','member'));
  end if;
end $$;

alter table public.project_invites add column if not exists role text not null default 'editor';
alter table public.project_invites drop constraint if exists project_invites_role_check;
alter table public.project_invites add constraint project_invites_role_check check (role in ('editor','member'));

create or replace function public.is_project_editor(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from project_members where project_id = p and user_id = auth.uid() and role in ('owner','editor'))
$$;
grant execute on function public.is_project_editor(uuid) to authenticated;

-- 2. Урих (эрхтэйгээр)
create or replace function public.invite_to_project(p_project uuid, p_email text, p_role text) returns text
language plpgsql security definer set search_path = public as $$
declare v_user uuid; v_email text := lower(trim(p_email)); v_role text := coalesce(p_role,'editor');
begin
  if not is_project_editor(p_project) then raise exception 'Гишүүн урих эрхгүй байна'; end if;
  if v_role not in ('editor','member') then raise exception 'invalid role'; end if;
  if v_email is null or position('@' in v_email) = 0 then raise exception 'invalid email'; end if;
  select id into v_user from profiles where lower(email) = v_email;
  if v_user is not null then
    if exists (select 1 from project_members where project_id = p_project and user_id = v_user) then return 'already'; end if;
    insert into project_members (project_id, user_id, role) values (p_project, v_user, v_role);
    return 'added';
  end if;
  insert into project_invites (project_id, email, role) values (p_project, v_email, v_role)
    on conflict (project_id, email) do update set role = excluded.role;
  return 'invited';
end $$;
create or replace function public.invite_to_project(p_project uuid, p_email text) returns text
language sql security definer set search_path = public as $$ select public.invite_to_project(p_project, p_email, 'editor') $$;

create or replace function public.accept_project_invites() returns integer
language plpgsql security definer set search_path = public as $$
declare v_email text := lower(coalesce(auth.jwt() ->> 'email', '')); n integer := 0;
begin
  if auth.uid() is null or v_email = '' then return 0; end if;
  insert into profiles (id, email) values (auth.uid(), v_email) on conflict (id) do nothing;
  insert into project_members (project_id, user_id, role)
    select project_id, auth.uid(), coalesce(role,'editor') from project_invites where lower(email) = v_email
    on conflict do nothing;
  get diagnostics n = row_count;
  delete from project_invites where lower(email) = v_email;
  return n;
end $$;

-- 3. Эрх өөрчлөх (зөвхөн эзэн)
create or replace function public.set_member_role(p_project uuid, p_user uuid, p_role text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_project_owner(p_project) then raise exception 'Зөвхөн эзэн эрх өөрчилнө'; end if;
  if p_role not in ('editor','member') then raise exception 'invalid role'; end if;
  update project_members set role = p_role where project_id = p_project and user_id = p_user and role <> 'owner';
end $$;

revoke execute on function public.invite_to_project(uuid, text, text) from anon;
revoke execute on function public.set_member_role(uuid, uuid, text) from anon;
grant execute on function public.invite_to_project(uuid, text, text), public.invite_to_project(uuid, text),
  public.accept_project_invites(), public.set_member_role(uuid, uuid, text) to authenticated;

-- 4. Хамгаалалт
drop policy if exists projects_update on public.projects;
create policy projects_update on public.projects for update to authenticated
  using (is_project_editor(id)) with check (is_project_editor(id));

drop policy if exists tasks_insert on public.project_tasks;
drop policy if exists tasks_delete on public.project_tasks;
create policy tasks_insert on public.project_tasks for insert to authenticated with check (is_project_editor(project_id));
create policy tasks_delete on public.project_tasks for delete to authenticated using (is_project_editor(project_id));
-- «Харах, чагтлах» эрхтэй хүн зөвхөн төлөв ба чагтыг өөрчилнө
create or replace function public.tasks_member_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare a jsonb; b jsonb;
begin
  if auth.uid() is null or is_project_editor(old.project_id) then return new; end if;
  if (new.project_id, new.title, new.description, new.priority, new.assignee, new.start_date, new.due_date, new.planned, new.actual)
     is distinct from (old.project_id, old.title, old.description, old.priority, old.assignee, old.start_date, old.due_date, old.planned, old.actual) then
    raise exception 'Танд зөвхөн харах, чагтлах эрх байна';
  end if;
  -- чагтын жагсаалт ижил байх ёстой (зөвхөн done/by/at өөрчлөгдөнө)
  select coalesce(jsonb_agg(jsonb_build_object('id',x->>'id','t',x->>'t') order by o),'[]') into a from jsonb_array_elements(coalesce(old.steps,'[]')) with ordinality e(x,o);
  select coalesce(jsonb_agg(jsonb_build_object('id',x->>'id','t',x->>'t') order by o),'[]') into b from jsonb_array_elements(coalesce(new.steps,'[]')) with ordinality e(x,o);
  if a is distinct from b then raise exception 'Танд зөвхөн харах, чагтлах эрх байна'; end if;
  return new;
end $$;
drop trigger if exists tasks_member_guard on public.project_tasks;
create trigger tasks_member_guard before update on public.project_tasks for each row execute function public.tasks_member_guard();

drop policy if exists invites_delete on public.project_invites;
create policy invites_delete on public.project_invites for delete to authenticated using (is_project_editor(project_id));

do $$
begin
  if to_regclass('public.mk_roster') is not null then
    execute 'drop policy if exists mkr_all on public.mk_roster';
    execute 'drop policy if exists mkr_sel on public.mk_roster';
    execute 'drop policy if exists mkr_w on public.mk_roster';
    execute 'create policy mkr_sel on public.mk_roster for select to authenticated using (public.is_project_member(project_id))';
    execute 'create policy mkr_w on public.mk_roster for all to authenticated using (public.is_project_editor(project_id)) with check (public.is_project_editor(project_id))';
  end if;
  if to_regclass('public.mk_cfg') is not null then
    execute 'drop policy if exists mkc_w on public.mk_cfg';
    execute 'create policy mkc_w on public.mk_cfg for all to authenticated using (public.is_project_editor(project_id)) with check (public.is_project_editor(project_id))';
  end if;
  if to_regclass('public.mk_sessions') is not null then
    execute 'drop policy if exists mks_ins on public.mk_sessions';
    execute 'create policy mks_ins on public.mk_sessions for insert to authenticated with check (public.is_project_editor(project_id) and created_by = auth.uid() and pg_column_size(data) < 200000)';
    execute 'drop policy if exists mks_del on public.mk_sessions';
    execute 'create policy mks_del on public.mk_sessions for delete to authenticated using (public.is_project_editor(project_id))';
  end if;
end $$;
