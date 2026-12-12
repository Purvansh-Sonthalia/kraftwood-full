-- Supervisor may end an employee's assignment to a worksite (unmarked session only).

create or replace function public.supervisor_remove_employee_from_worksite(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid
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
  v_assignment_id uuid;
  v_effective_from date;
  v_effective_to date;
  v_before jsonb;
  v_after jsonb;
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

  select wa.id, wa.effective_from
  into v_assignment_id, v_effective_from
  from public.employee_worksite_assignments wa
  where wa.organization_id = v_org
    and wa.employee_id = p_employee_id
    and wa.worksite_id = p_worksite_id
    and wa.effective_to is null
  order by wa.effective_from desc
  limit 1;

  if v_assignment_id is null then
    raise exception 'employee is not assigned to this worksite' using errcode = '22023';
  end if;

  select s.id into v_session_id
  from public.attendance_sessions s
  where s.worksite_id = p_worksite_id and s.work_date = p_work_date and s.organization_id = v_org;

  if v_session_id is not null then
    select r.id, r.units, r.proof_image_path
    into v_attendance_id, v_units, v_proof
    from public.attendance_records r
    where r.session_id = v_session_id and r.employee_id = p_employee_id and r.organization_id = v_org;

    if v_attendance_id is not null then
      if coalesce(v_units, 0) > 0 or (v_proof is not null and length(trim(v_proof)) > 0) then
        raise exception 'clear units and proof before removing this worker from the worksite' using errcode = '22023';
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
    end if;
  end if;

  v_effective_to := p_work_date - 1;

  select to_jsonb(wa.*) into v_before
  from public.employee_worksite_assignments wa
  where wa.id = v_assignment_id;

  if v_effective_to < v_effective_from then
    delete from public.employee_worksite_assignments wa
    where wa.id = v_assignment_id and wa.organization_id = v_org;
    v_after := null;
  else
    update public.employee_worksite_assignments wa
    set effective_to = v_effective_to
    where wa.id = v_assignment_id and wa.organization_id = v_org;

    select to_jsonb(wa.*) into v_after
    from public.employee_worksite_assignments wa
    where wa.id = v_assignment_id;
  end if;

  perform private.append_audit_log(
    v_org,
    v_uid,
    'supervisor_remove_employee_from_worksite',
    'employee_worksite_assignments',
    v_assignment_id,
    v_before,
    v_after
  );
end;
$$;

revoke all on function public.supervisor_remove_employee_from_worksite(uuid, date, uuid) from public, anon;
grant execute on function public.supervisor_remove_employee_from_worksite(uuid, date, uuid) to authenticated;