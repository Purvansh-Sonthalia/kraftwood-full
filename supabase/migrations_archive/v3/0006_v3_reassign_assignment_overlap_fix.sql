-- Fix overlapping dateranges when reassigning on p_effective_from (close prior row through day before).

create or replace function private.reassign_employee_worksite(
  p_org uuid,
  p_employee_id uuid,
  p_worksite_id uuid,
  p_effective_from date,
  p_actor uuid
) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_assignment_id uuid;
  v_new jsonb;
  v_last_day date;
begin
  v_last_day := p_effective_from - 1;

  select wa.id into v_assignment_id
  from public.employee_worksite_assignments wa
  where wa.organization_id = p_org
    and wa.employee_id = p_employee_id
    and wa.worksite_id = p_worksite_id
    and p_effective_from >= wa.effective_from
    and (wa.effective_to is null or p_effective_from <= wa.effective_to)
  order by wa.effective_from desc
  limit 1;

  if v_assignment_id is not null then
    return v_assignment_id;
  end if;

  update public.employee_worksite_assignments wa
  set worksite_id = p_worksite_id
  where wa.organization_id = p_org
    and wa.employee_id = p_employee_id
    and wa.effective_to is null
    and wa.effective_from = p_effective_from
    and wa.worksite_id <> p_worksite_id
  returning wa.id into v_assignment_id;

  if v_assignment_id is not null then
    select to_jsonb(wa.*) into v_new
    from public.employee_worksite_assignments wa
    where wa.id = v_assignment_id;

    perform private.append_audit_log(
      p_org,
      p_actor,
      'reassign_employee_worksite',
      'employee_worksite_assignments',
      v_assignment_id,
      null,
      v_new
    );

    return v_assignment_id;
  end if;

  update public.employee_worksite_assignments wa
  set effective_to = v_last_day
  where wa.organization_id = p_org
    and wa.employee_id = p_employee_id
    and wa.effective_to is null
    and wa.effective_from < p_effective_from
    and v_last_day >= wa.effective_from;

  insert into public.employee_worksite_assignments (
    organization_id, employee_id, worksite_id, effective_from
  ) values (
    p_org, p_employee_id, p_worksite_id, p_effective_from
  )
  returning id into v_assignment_id;

  select to_jsonb(wa.*) into v_new
  from public.employee_worksite_assignments wa
  where wa.id = v_assignment_id;

  perform private.append_audit_log(
    p_org,
    p_actor,
    'reassign_employee_worksite',
    'employee_worksite_assignments',
    v_assignment_id,
    null,
    v_new
  );

  return v_assignment_id;
end;
$$;
