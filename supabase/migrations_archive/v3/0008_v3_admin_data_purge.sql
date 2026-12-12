-- Admin purge: attendance sessions before a date; employees with no marked present on or after a date.

create or replace function private.is_marked_present(
  p_units numeric,
  p_proof_path text
) returns boolean
language sql immutable
set search_path = ''
as $$
  select coalesce(p_units, 0) > 0
    and p_proof_path is not null
    and length(trim(p_proof_path)) > 0;
$$;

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

  return jsonb_build_object(
    'before_date', p_before_date,
    'sessions', v_sessions,
    'records', v_records,
    'events', v_events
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
    (select count(*) from del_events)
  into v_sessions, v_records, v_events;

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
      'events_deleted', v_events
    )
  );

  return jsonb_build_object(
    'before_date', p_before_date,
    'sessions_deleted', v_sessions,
    'records_deleted', v_records,
    'events_deleted', v_events
  );
end;
$$;

create or replace function public.preview_purge_employees_unmarked_since(
  p_organization_id uuid,
  p_since_date date
) returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_count bigint;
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
  if p_since_date is null then
    raise exception 'invalid date' using errcode = '22023';
  end if;

  select count(*)::bigint into v_count
  from public.employees e
  where e.organization_id = p_organization_id
    and e.status <> 'terminated'
    and not exists (
      select 1
      from public.attendance_records r
      join public.attendance_sessions s
        on s.id = r.session_id and s.organization_id = r.organization_id
      where r.employee_id = e.id
        and r.organization_id = p_organization_id
        and s.work_date >= p_since_date
        and private.is_marked_present(r.units, r.proof_image_path)
    );

  return jsonb_build_object('since_date', p_since_date, 'employees', v_count);
end;
$$;

create or replace function public.purge_employees_unmarked_since(
  p_organization_id uuid,
  p_since_date date
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_employee_ids uuid[];
  v_deleted bigint;
  v_proof_paths text[];
  v_profile_paths text[];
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
  if p_since_date is null then
    raise exception 'invalid date' using errcode = '22023';
  end if;

  select coalesce(array_agg(e.id), '{}'::uuid[]) into v_employee_ids
  from public.employees e
  where e.organization_id = p_organization_id
    and e.status <> 'terminated'
    and not exists (
      select 1
      from public.attendance_records r
      join public.attendance_sessions s
        on s.id = r.session_id and s.organization_id = r.organization_id
      where r.employee_id = e.id
        and r.organization_id = p_organization_id
        and s.work_date >= p_since_date
        and private.is_marked_present(r.units, r.proof_image_path)
    );

  if cardinality(v_employee_ids) = 0 then
    return jsonb_build_object(
      'since_date', p_since_date,
      'employees_deleted', 0,
      'proof_paths', '[]'::jsonb,
      'profile_paths', '[]'::jsonb
    );
  end if;

  select coalesce(array_agg(distinct r.proof_image_path), '{}'::text[])
  into v_proof_paths
  from public.attendance_records r
  where r.organization_id = p_organization_id
    and r.employee_id = any (v_employee_ids)
    and r.proof_image_path is not null
    and length(trim(r.proof_image_path)) > 0
    and r.proof_image_path <> '__deleted__'
    and array_length(string_to_array(r.proof_image_path, '/'), 1) = 5;

  select coalesce(
    array_agg(p_organization_id::text || '/profiles/' || e.id::text || '.jpg'),
    '{}'::text[]
  )
  into v_profile_paths
  from public.employees e
  where e.id = any (v_employee_ids) and e.organization_id = p_organization_id;

  delete from public.attendance_events e
  using public.attendance_records r
  where e.attendance_id = r.id
    and e.organization_id = p_organization_id
    and r.employee_id = any (v_employee_ids);

  delete from public.attendance_records r
  where r.organization_id = p_organization_id and r.employee_id = any (v_employee_ids);

  delete from public.employee_worksite_assignments wa
  where wa.organization_id = p_organization_id and wa.employee_id = any (v_employee_ids);

  delete from public.employees e
  where e.organization_id = p_organization_id and e.id = any (v_employee_ids);

  v_deleted := cardinality(v_employee_ids);

  perform private.append_audit_log(
    p_organization_id,
    v_uid,
    'purge_employees_unmarked_since',
    'employees',
    null,
    null,
    jsonb_build_object(
      'since_date', p_since_date,
      'employees_deleted', v_deleted
    )
  );

  return jsonb_build_object(
    'since_date', p_since_date,
    'employees_deleted', v_deleted,
    'proof_paths', to_jsonb(v_proof_paths),
    'profile_paths', to_jsonb(v_profile_paths)
  );
end;
$$;

revoke all on function private.is_marked_present(numeric, text) from public, anon, authenticated;

revoke all on function public.preview_purge_attendance_before(uuid, date) from public, anon;
revoke all on function public.purge_attendance_before(uuid, date) from public, anon;
revoke all on function public.preview_purge_employees_unmarked_since(uuid, date) from public, anon;
revoke all on function public.purge_employees_unmarked_since(uuid, date) from public, anon;

grant execute on function public.preview_purge_attendance_before(uuid, date) to authenticated;
grant execute on function public.purge_attendance_before(uuid, date) to authenticated;
grant execute on function public.preview_purge_employees_unmarked_since(uuid, date) to authenticated;
grant execute on function public.purge_employees_unmarked_since(uuid, date) to authenticated;
