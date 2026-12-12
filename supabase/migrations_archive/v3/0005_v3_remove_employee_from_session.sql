-- Applied on remotes that already ran 0003 before remove_employee_from_session was added.

create or replace function public.remove_employee_from_session(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_delete_employee boolean default false
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_attendance_id uuid;
  v_units numeric;
  v_proof text;
  v_employee jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, p_work_date);

  select s.id into v_session_id
  from public.attendance_sessions s
  where s.worksite_id = p_worksite_id and s.work_date = p_work_date and s.organization_id = v_org;

  if v_session_id is null then
    return;
  end if;

  select r.id, r.units, r.proof_image_path
  into v_attendance_id, v_units, v_proof
  from public.attendance_records r
  where r.session_id = v_session_id and r.employee_id = p_employee_id and r.organization_id = v_org;

  if v_attendance_id is null then
    return;
  end if;

  if coalesce(v_units, 0) > 0 or (v_proof is not null and length(trim(v_proof)) > 0) then
    raise exception 'clear units and proof before removing this worker from the session' using errcode = '22023';
  end if;

  delete from public.attendance_events e
  where e.attendance_id = v_attendance_id and e.organization_id = v_org;

  delete from public.attendance_records r
  where r.id = v_attendance_id and r.organization_id = v_org;

  perform private.append_audit_log(
    v_org,
    v_uid,
    'remove_employee_from_session',
    'attendance_records',
    v_attendance_id,
    jsonb_build_object('units', v_units, 'proof_image_path', v_proof, 'employee_id', p_employee_id),
    null
  );

  if not p_delete_employee then
    return;
  end if;

  if not exists (
    select 1 from public.audit_logs a
    where a.organization_id = v_org
      and a.entity_id = p_employee_id
      and a.action = 'supervisor_create_employee'
  ) then
    raise exception 'only employees created from attendance can be deleted this way' using errcode = '22023';
  end if;

  if exists (
    select 1 from public.attendance_records r
    where r.employee_id = p_employee_id and r.organization_id = v_org
  ) then
    raise exception 'employee has other attendance records' using errcode = '22023';
  end if;

  select to_jsonb(e.*) into v_employee
  from public.employees e
  where e.id = p_employee_id and e.organization_id = v_org;

  delete from public.employee_worksite_assignments wa
  where wa.employee_id = p_employee_id and wa.organization_id = v_org;

  delete from public.employees e
  where e.id = p_employee_id and e.organization_id = v_org;

  perform private.append_audit_log(
    v_org,
    v_uid,
    'delete',
    'employees',
    p_employee_id,
    v_employee,
    null
  );
end;
$$;

revoke all on function public.remove_employee_from_session(uuid, date, uuid, boolean) from public, anon;
grant execute on function public.remove_employee_from_session(uuid, date, uuid, boolean) to authenticated;
