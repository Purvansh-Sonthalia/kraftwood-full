-- Retention purge: employees with no session attendance on/after date; audit log cleanup; storage path previews.

create or replace function public.preview_purge_attendance_before(
  p_organization_id uuid,
  p_before_date date
) returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_sessions bigint;
  v_records bigint;
  v_events bigint;
  v_proof_paths jsonb;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.has_org_role(
    p_organization_id,
    array['owner', 'admin']::public.organization_role[]
  ) then
    raise exception 'access denied' using errcode = '42501';
  end if;
  if p_before_date is null then
    raise exception 'invalid date' using errcode = '22023';
  end if;

  select count(*)::bigint into v_sessions
  from public.attendance_sessions s
  where s.organization_id = p_organization_id and s.work_date < p_before_date;

  select count(*)::bigint into v_records
  from public.attendance_records r
  join public.attendance_sessions s on s.id = r.session_id and s.organization_id = r.organization_id
  where r.organization_id = p_organization_id and s.work_date < p_before_date;

  select count(*)::bigint into v_events
  from public.attendance_events e
  join public.attendance_records r on r.id = e.attendance_id and r.organization_id = e.organization_id
  join public.attendance_sessions s on s.id = r.session_id and s.organization_id = r.organization_id
  where e.organization_id = p_organization_id and s.work_date < p_before_date;

  select coalesce(jsonb_agg(distinct r.proof_image_path), '[]'::jsonb)
  into v_proof_paths
  from public.attendance_records r
  join public.attendance_sessions s on s.id = r.session_id and s.organization_id = r.organization_id
  where r.organization_id = p_organization_id
    and s.work_date < p_before_date
    and r.proof_image_path is not null
    and length(trim(r.proof_image_path)) > 0
    and r.proof_image_path <> '__deleted__'
    and array_length(string_to_array(r.proof_image_path, '/'), 1) = 5;

  return jsonb_build_object(
    'before_date', p_before_date,
    'sessions', v_sessions,
    'records', v_records,
    'events', v_events,
    'proof_paths', coalesce(v_proof_paths, '[]'::jsonb)
  );
end;
$$;

create or replace function public.purge_attendance_before(
  p_organization_id uuid,
  p_before_date date
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_sessions bigint;
  v_records bigint;
  v_events bigint;
  v_audit bigint;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.has_org_role(
    p_organization_id,
    array['owner', 'admin']::public.organization_role[]
  ) then
    raise exception 'access denied' using errcode = '42501';
  end if;
  if p_before_date is null then
    raise exception 'invalid date' using errcode = '22023';
  end if;

  with doomed as (
    select r.id as attendance_id, s.id as session_id
    from public.attendance_records r
    join public.attendance_sessions s
      on s.id = r.session_id and s.organization_id = r.organization_id
    where r.organization_id = p_organization_id and s.work_date < p_before_date
  ),
  del_audit_records as (
    delete from public.audit_logs a
  using doomed d
  where a.organization_id = p_organization_id
    and a.entity_type = 'attendance_records'
    and a.entity_id = d.attendance_id
  returning a.id
  ),
  del_audit_sessions as (
    delete from public.audit_logs a
    using doomed d
    where a.organization_id = p_organization_id
    and a.entity_type = 'attendance_sessions'
    and a.entity_id = d.session_id
  returning a.id
  ),
  del_events as (
    delete from public.attendance_events e
    using doomed d
    where e.attendance_id = d.attendance_id and e.organization_id = p_organization_id
    returning e.id
  ),
  del_records as (
    delete from public.attendance_records r
    using doomed d
    where r.id = d.attendance_id and r.organization_id = p_organization_id
    returning r.id
  ),
  del_sessions as (
    delete from public.attendance_sessions s
    where s.organization_id = p_organization_id and s.work_date < p_before_date
    returning s.id
  )
  select
    (select count(*) from del_sessions),
    (select count(*) from del_records),
    (select count(*) from del_events),
    (select count(*) from del_audit_records) + (select count(*) from del_audit_sessions)
  into v_sessions, v_records, v_events, v_audit;

  perform private.append_audit_log(
    p_organization_id,
    v_uid,
    'purge_attendance_before',
    'attendance_sessions',
    null,
    null,
    jsonb_build_object(
      'before_date', p_before_date,
      'sessions_deleted', v_sessions,
      'records_deleted', v_records,
      'events_deleted', v_events,
      'audit_logs_deleted', v_audit
    )
  );

  return jsonb_build_object(
    'before_date', p_before_date,
    'sessions_deleted', v_sessions,
    'records_deleted', v_records,
    'events_deleted', v_events,
    'audit_logs_deleted', v_audit
  );
end;
$$;

create or replace function public.preview_purge_employees_not_present_after(
  p_organization_id uuid,
  p_present_after_date date
) returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_employee_ids uuid[];
  v_employees bigint;
  v_records bigint;
  v_audit bigint;
  v_proof_paths jsonb;
  v_profile_paths jsonb;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.has_org_role(
    p_organization_id,
    array['owner', 'admin']::public.organization_role[]
  ) then
    raise exception 'access denied' using errcode = '42501';
  end if;
  if p_present_after_date is null then
    raise exception 'invalid date' using errcode = '22023';
  end if;

  select coalesce(array_agg(e.id), '{}'::uuid[]) into v_employee_ids
  from public.employees e
  where e.organization_id = p_organization_id
    and not exists (
      select 1
      from public.attendance_records r
      join public.attendance_sessions s
        on s.id = r.session_id and s.organization_id = r.organization_id
      where r.employee_id = e.id
        and r.organization_id = p_organization_id
        and s.work_date >= p_present_after_date
    );

  v_employees := cardinality(v_employee_ids);

  select count(*)::bigint into v_records
  from public.attendance_records r
  where r.organization_id = p_organization_id and r.employee_id = any (v_employee_ids);

  if v_employees = 0 then
    return jsonb_build_object(
      'present_after_date', p_present_after_date,
      'employees', 0,
      'attendance_records', 0,
      'audit_logs', 0,
      'proof_paths', '[]'::jsonb,
      'profile_paths', '[]'::jsonb
    );
  end if;

  select coalesce(jsonb_agg(distinct r.proof_image_path), '[]'::jsonb)
  into v_proof_paths
  from public.attendance_records r
  where r.organization_id = p_organization_id
    and r.employee_id = any (v_employee_ids)
    and r.proof_image_path is not null
    and length(trim(r.proof_image_path)) > 0
    and r.proof_image_path <> '__deleted__'
    and array_length(string_to_array(r.proof_image_path, '/'), 1) = 5;

  select coalesce(jsonb_agg(distinct prof.path), '[]'::jsonb)
  into v_profile_paths
  from (
    select coalesce(
      nullif(trim(e.profile_photo_path), ''),
      p_organization_id::text || '/profiles/' || e.id::text || '.jpg'
    ) as path
    from public.employees e
    where e.id = any (v_employee_ids) and e.organization_id = p_organization_id
  ) prof
  where prof.path is not null and prof.path <> '__deleted__';

  select count(*)::bigint into v_audit
  from public.audit_logs a
  where a.organization_id = p_organization_id
    and (
      (a.entity_type = 'employees' and a.entity_id = any (v_employee_ids))
      or (
        a.entity_type = 'attendance_records'
        and a.entity_id in (
          select r.id
          from public.attendance_records r
          where r.organization_id = p_organization_id and r.employee_id = any (v_employee_ids)
        )
      )
      or (
        a.entity_type = 'employee_worksite_assignments'
        and a.entity_id in (
          select wa.id
          from public.employee_worksite_assignments wa
          where wa.organization_id = p_organization_id and wa.employee_id = any (v_employee_ids)
        )
      )
      or (a.entity_id = any (v_employee_ids) and a.action = 'supervisor_create_employee')
    );

  return jsonb_build_object(
    'present_after_date', p_present_after_date,
    'employees', v_employees,
    'attendance_records', v_records,
    'audit_logs', v_audit,
    'proof_paths', coalesce(v_proof_paths, '[]'::jsonb),
    'profile_paths', coalesce(v_profile_paths, '[]'::jsonb)
  );
end;
$$;

create or replace function public.purge_employees_not_present_after(
  p_organization_id uuid,
  p_present_after_date date
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_employee_ids uuid[];
  v_deleted bigint;
  v_records bigint;
  v_audit bigint;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.has_org_role(
    p_organization_id,
    array['owner', 'admin']::public.organization_role[]
  ) then
    raise exception 'access denied' using errcode = '42501';
  end if;
  if p_present_after_date is null then
    raise exception 'invalid date' using errcode = '22023';
  end if;

  select coalesce(array_agg(e.id), '{}'::uuid[]) into v_employee_ids
  from public.employees e
  where e.organization_id = p_organization_id
    and not exists (
      select 1
      from public.attendance_records r
      join public.attendance_sessions s
        on s.id = r.session_id and s.organization_id = r.organization_id
      where r.employee_id = e.id
        and r.organization_id = p_organization_id
        and s.work_date >= p_present_after_date
    );

  if cardinality(v_employee_ids) = 0 then
    return jsonb_build_object(
      'present_after_date', p_present_after_date,
      'employees_deleted', 0,
      'attendance_records_deleted', 0,
      'audit_logs_deleted', 0
    );
  end if;

  with del_audit as (
    delete from public.audit_logs a
    where a.organization_id = p_organization_id
      and (
        (a.entity_type = 'employees' and a.entity_id = any (v_employee_ids))
        or (
          a.entity_type = 'attendance_records'
          and a.entity_id in (
            select r.id
            from public.attendance_records r
            where r.organization_id = p_organization_id and r.employee_id = any (v_employee_ids)
          )
        )
        or (
          a.entity_type = 'employee_worksite_assignments'
          and a.entity_id in (
            select wa.id
            from public.employee_worksite_assignments wa
            where wa.organization_id = p_organization_id and wa.employee_id = any (v_employee_ids)
          )
        )
        or (a.entity_id = any (v_employee_ids) and a.action = 'supervisor_create_employee')
      )
    returning a.id
  )
  select count(*)::bigint into v_audit from del_audit;

  delete from public.attendance_events e
  using public.attendance_records r
  where e.attendance_id = r.id
    and e.organization_id = p_organization_id
    and r.employee_id = any (v_employee_ids);

  with del_recs as (
    delete from public.attendance_records r
    where r.organization_id = p_organization_id and r.employee_id = any (v_employee_ids)
    returning r.id
  )
  select count(*)::bigint into v_records from del_recs;

  delete from public.employee_worksite_assignments wa
  where wa.organization_id = p_organization_id and wa.employee_id = any (v_employee_ids);

  delete from public.employees e
  where e.organization_id = p_organization_id and e.id = any (v_employee_ids);

  v_deleted := cardinality(v_employee_ids);

  perform private.append_audit_log(
    p_organization_id,
    v_uid,
    'purge_employees_not_present_after',
    'employees',
    null,
    null,
    jsonb_build_object(
      'present_after_date', p_present_after_date,
      'employees_deleted', v_deleted,
      'attendance_records_deleted', v_records,
      'audit_logs_deleted', v_audit
    )
  );

  return jsonb_build_object(
    'present_after_date', p_present_after_date,
    'employees_deleted', v_deleted,
    'attendance_records_deleted', v_records,
    'audit_logs_deleted', v_audit
  );
end;
$$;

revoke all on function public.preview_purge_employees_not_present_after(uuid, date) from public, anon;
revoke all on function public.purge_employees_not_present_after(uuid, date) from public, anon;

grant execute on function public.preview_purge_employees_not_present_after(uuid, date) to authenticated;
grant execute on function public.purge_employees_not_present_after(uuid, date) to authenticated;
