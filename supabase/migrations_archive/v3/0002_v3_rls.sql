-- v3 RLS read policies + admin write policies.

create or replace function private.has_org_role(p_org uuid, p_roles public.organization_role[])
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.organization_memberships m
    join public.user_profiles p on p.id = m.user_id
    join public.organizations o on o.id = m.organization_id
    where m.organization_id = p_org and m.user_id = auth.uid()
      and m.is_active and p.is_active and o.is_active and m.role = any(p_roles)
  );
$$;

create or replace function private.can_access_worksite(p_org uuid, p_worksite uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.has_org_role(p_org, array['owner','admin']::public.organization_role[])
    or exists (
      select 1
      from public.supervisor_worksite_assignments swa
      join public.organization_memberships m
        on m.id = swa.supervisor_membership_id and m.organization_id = swa.organization_id
      join public.user_profiles p on p.id = m.user_id
      join public.worksites w on w.id = swa.worksite_id and w.organization_id = swa.organization_id
      join public.organizations o on o.id = swa.organization_id
      where swa.organization_id = p_org and swa.worksite_id = p_worksite
        and swa.supervisor_user_id = auth.uid() and swa.is_active
        and m.user_id = auth.uid() and m.role = 'supervisor' and m.is_active
        and p.is_active and w.is_active and o.is_active
    );
$$;

revoke all on function private.has_org_role(uuid, public.organization_role[]) from public, anon;
revoke all on function private.can_access_worksite(uuid, uuid) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.has_org_role(uuid, public.organization_role[]) to authenticated;
grant execute on function private.can_access_worksite(uuid, uuid) to authenticated;

create policy organizations_read on public.organizations for select to authenticated
  using (private.has_org_role(id, array['owner','admin','supervisor']::public.organization_role[]));

create policy profiles_read on public.user_profiles for select to authenticated
  using (
    user_profiles.id = auth.uid()
    or exists (
      select 1 from public.organization_memberships mine
      join public.organization_memberships target on target.organization_id = mine.organization_id
      where mine.user_id = auth.uid() and mine.is_active and target.user_id = user_profiles.id and target.is_active
        and private.has_org_role(mine.organization_id, array['owner','admin']::public.organization_role[])
    )
  );

create policy memberships_read on public.organization_memberships for select to authenticated
  using (user_id = auth.uid() or private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

create policy worksites_read on public.worksites for select to authenticated
  using (private.can_access_worksite(organization_id, id));

create policy employees_read on public.employees for select to authenticated
  using (
    private.has_org_role(organization_id, array['owner','admin']::public.organization_role[])
    or exists (
      select 1 from public.employee_worksite_assignments a
      where a.employee_id = employees.id and a.organization_id = employees.organization_id
        and current_date >= a.effective_from and (a.effective_to is null or current_date <= a.effective_to)
        and private.can_access_worksite(a.organization_id, a.worksite_id)
    )
  );

create policy employee_worksite_assignments_read on public.employee_worksite_assignments for select to authenticated
  using (private.can_access_worksite(organization_id, worksite_id));

create policy supervisor_worksite_assignments_read on public.supervisor_worksite_assignments for select to authenticated
  using (
    private.has_org_role(organization_id, array['owner','admin']::public.organization_role[])
    or supervisor_user_id = auth.uid()
  );

create policy attendance_sessions_read on public.attendance_sessions for select to authenticated
  using (private.can_access_worksite(organization_id, worksite_id));

create policy attendance_records_read on public.attendance_records for select to authenticated
  using (exists (
    select 1 from public.attendance_sessions s
    where s.id = attendance_records.session_id and s.organization_id = attendance_records.organization_id
      and private.can_access_worksite(s.organization_id, s.worksite_id)
  ));

create policy attendance_events_read on public.attendance_events for select to authenticated
  using (exists (
    select 1 from public.attendance_records r
    join public.attendance_sessions s on s.id = r.session_id and s.organization_id = r.organization_id
    where r.id = attendance_events.attendance_id and r.organization_id = attendance_events.organization_id
      and private.can_access_worksite(s.organization_id, s.worksite_id)
  ));

create policy audit_logs_admin_read on public.audit_logs for select to authenticated
  using (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

grant insert, update on public.organizations to authenticated;
grant insert, update on public.user_profiles to authenticated;
grant insert, update on public.organization_memberships to authenticated;
grant insert, update on public.worksites to authenticated;
grant insert, update on public.employees to authenticated;
grant insert, update, delete on public.employee_worksite_assignments to authenticated;
grant insert, update, delete on public.supervisor_worksite_assignments to authenticated;

create policy organizations_admin_write on public.organizations for update to authenticated
  using (private.has_org_role(id, array['owner']::public.organization_role[]))
  with check (private.has_org_role(id, array['owner']::public.organization_role[]));

create policy worksites_admin_write on public.worksites for all to authenticated
  using (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]))
  with check (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

create policy employees_admin_write on public.employees for all to authenticated
  using (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]))
  with check (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

create policy memberships_admin_write on public.organization_memberships for all to authenticated
  using (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]))
  with check (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

create policy profiles_insert_self on public.user_profiles for insert to authenticated
  with check (id = auth.uid());

create policy profiles_self_update on public.user_profiles for update to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

create policy employee_worksite_assignments_admin_write on public.employee_worksite_assignments for all to authenticated
  using (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]))
  with check (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

create policy supervisor_worksite_assignments_admin_write on public.supervisor_worksite_assignments for all to authenticated
  using (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]))
  with check (private.has_org_role(organization_id, array['owner','admin']::public.organization_role[]));

revoke insert, update, delete on public.audit_logs from authenticated;
