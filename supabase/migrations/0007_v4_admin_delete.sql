-- Org admin: delete employee, worksite, or supervisor membership.

create or replace function public.admin_delete_employee(p_employee_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_row public.employees%rowtype;
  v_paths jsonb := '[]'::jsonb;
  v_profile_path text;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select e.* into v_row
  from public.employees e
  where e.id = p_employee_id;

  if not found then
    raise exception 'employee not found' using errcode = '22023';
  end if;

  v_org := v_row.organization_id;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  select coalesce(
    jsonb_agg(distinct p.path) filter (where p.path is not null and p.path <> '' and p.path <> '__deleted__'),
    '[]'::jsonb
  ) into v_paths
  from (
    select r.proof_image_path as path
    from public.attendance_records r
    where r.organization_id = v_org and r.employee_id = p_employee_id
    union all
    select v_row.profile_photo_path
  ) p;

  v_profile_path := v_row.profile_photo_path;

  delete from public.audit_logs a
  where a.organization_id = v_org
    and (
      (a.entity_type = 'employees' and a.entity_id = p_employee_id)
      or (
        a.entity_type = 'attendance_records'
        and a.entity_id in (
          select r.id from public.attendance_records r
          where r.organization_id = v_org and r.employee_id = p_employee_id
        )
      )
      or (
        a.entity_type = 'employee_worksite_assignments'
        and a.entity_id in (
          select wa.id from public.employee_worksite_assignments wa
          where wa.organization_id = v_org and wa.employee_id = p_employee_id
        )
      )
      or (a.entity_id = p_employee_id and a.action = 'supervisor_create_employee')
    );

  delete from public.attendance_events e
  using public.attendance_records r
  where e.attendance_id = r.id
    and e.organization_id = v_org
    and r.employee_id = p_employee_id;

  delete from public.attendance_records r
  where r.organization_id = v_org and r.employee_id = p_employee_id;

  delete from public.employee_worksite_assignments wa
  where wa.organization_id = v_org and wa.employee_id = p_employee_id;

  delete from public.employees e
  where e.id = p_employee_id and e.organization_id = v_org;

  perform private.append_audit_log(
    v_org,
    v_uid,
    'delete',
    'employees',
    p_employee_id,
    to_jsonb(v_row),
    null
  );

  return jsonb_build_object(
    'employee_id', p_employee_id,
    'storage_paths', v_paths,
    'profile_photo_path', v_profile_path
  );
end;
$$;

create or replace function public.admin_delete_worksite(p_worksite_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_row public.worksites%rowtype;
  v_paths jsonb := '[]'::jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.* into v_row
  from public.worksites w
  where w.id = p_worksite_id;

  if not found then
    raise exception 'worksite not found' using errcode = '22023';
  end if;

  v_org := v_row.organization_id;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  select coalesce(
    jsonb_agg(distinct r.proof_image_path) filter (
      where r.proof_image_path is not null
        and length(trim(r.proof_image_path)) > 0
        and r.proof_image_path <> '__deleted__'
    ),
    '[]'::jsonb
  ) into v_paths
  from public.attendance_records r
  join public.attendance_sessions s
    on s.id = r.session_id and s.organization_id = r.organization_id
  where r.organization_id = v_org and s.worksite_id = p_worksite_id;

  delete from public.attendance_events e
  using public.attendance_records r
  join public.attendance_sessions s
    on s.id = r.session_id and s.organization_id = r.organization_id
  where e.attendance_id = r.id
    and e.organization_id = v_org
    and s.worksite_id = p_worksite_id;

  delete from public.attendance_records r
  using public.attendance_sessions s
  where r.session_id = s.id
    and r.organization_id = v_org
    and s.worksite_id = p_worksite_id;

  delete from public.attendance_sessions s
  where s.organization_id = v_org and s.worksite_id = p_worksite_id;

  delete from public.employee_worksite_assignments wa
  where wa.organization_id = v_org and wa.worksite_id = p_worksite_id;

  delete from public.supervisor_worksite_assignments swa
  where swa.organization_id = v_org and swa.worksite_id = p_worksite_id;

  delete from public.worksites w
  where w.id = p_worksite_id and w.organization_id = v_org;

  perform private.append_audit_log(
    v_org,
    v_uid,
    'delete',
    'worksites',
    p_worksite_id,
    to_jsonb(v_row),
    null
  );

  return jsonb_build_object(
    'worksite_id', p_worksite_id,
    'storage_paths', v_paths
  );
end;
$$;

create or replace function public.admin_delete_supervisor(p_membership_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_row public.organization_memberships%rowtype;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select m.* into v_row
  from public.organization_memberships m
  where m.id = p_membership_id;

  if not found then
    raise exception 'membership not found' using errcode = '22023';
  end if;

  if v_row.role <> 'supervisor' then
    raise exception 'only supervisor memberships can be removed this way' using errcode = '22023';
  end if;

  if not private.has_org_role(
    v_row.organization_id,
    array['owner','admin']::public.organization_role[]
  ) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  if v_row.user_id = v_uid then
    raise exception 'cannot remove your own membership' using errcode = '22023';
  end if;

  delete from public.supervisor_worksite_assignments swa
  where swa.organization_id = v_row.organization_id
    and swa.supervisor_membership_id = p_membership_id;

  delete from public.organization_memberships m
  where m.id = p_membership_id;

  perform private.append_audit_log(
    v_row.organization_id,
    v_uid,
    'delete',
    'organization_memberships',
    p_membership_id,
    to_jsonb(v_row),
    null
  );
end;
$$;

revoke all on function public.admin_delete_employee(uuid) from public, anon;
revoke all on function public.admin_delete_worksite(uuid) from public, anon;
revoke all on function public.admin_delete_supervisor(uuid) from public, anon;

grant execute on function public.admin_delete_employee(uuid) to authenticated;
grant execute on function public.admin_delete_worksite(uuid) to authenticated;
grant execute on function public.admin_delete_supervisor(uuid) to authenticated;