-- v3 private helpers + attendance RPCs (no submit flow).

create or replace function private.append_audit_log(
  p_org uuid,
  p_actor uuid,
  p_action text,
  p_entity_type text,
  p_entity_id uuid default null,
  p_before jsonb default null,
  p_after jsonb default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if p_org is null or p_actor is null then
    return null;
  end if;
  insert into public.audit_logs (
    organization_id, actor_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    p_org, p_actor, p_action, p_entity_type, p_entity_id, p_before, p_after
  )
  returning id into v_id;
  return v_id;
end;
$$;

revoke all on function private.append_audit_log(uuid, uuid, text, text, uuid, jsonb, jsonb) from public, anon, authenticated;

create or replace function private.assert_worksite_access(p_org uuid, p_worksite uuid)
returns void
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if not private.can_access_worksite(p_org, p_worksite) then
    raise exception 'worksite access denied' using errcode = '42501';
  end if;
end;
$$;

create or replace function private.employee_eligible(p_org uuid, p_employee_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.employees e
    join public.organizations o on o.id = e.organization_id
    where e.id = p_employee_id and e.organization_id = p_org
      and e.status = 'active' and o.is_active
  );
$$;

create or replace function private.employee_worksite_name(
  p_org uuid,
  p_employee_id uuid,
  p_as_of date
) returns text
language sql stable security definer
set search_path = ''
as $$
  select w.name
  from public.employee_worksite_assignments wa
  join public.worksites w
    on w.id = wa.worksite_id and w.organization_id = wa.organization_id
  where wa.organization_id = p_org
    and wa.employee_id = p_employee_id
    and p_as_of >= wa.effective_from
    and (wa.effective_to is null or p_as_of <= wa.effective_to)
  order by wa.effective_from desc
  limit 1;
$$;

create or replace function private.worksite_local_date(p_worksite_id uuid)
returns date
language sql stable security definer
set search_path = ''
as $$
  select (now() at time zone coalesce(nullif(trim(w.timezone), ''), 'Asia/Kolkata'))::date
  from public.worksites w
  where w.id = p_worksite_id;
$$;

create or replace function private.assert_supervisor_work_date(p_org uuid, p_worksite_id uuid, p_work_date date)
returns void
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_today date;
begin
  if private.has_org_role(p_org, array['owner','admin']::public.organization_role[]) then
    return;
  end if;
  v_today := private.worksite_local_date(p_worksite_id);
  if p_work_date not in (v_today, v_today - 1) then
    raise exception 'supervisors may only edit yesterday or today for this worksite' using errcode = '42501';
  end if;
end;
$$;

create or replace function private.authorize_attendance_write(p_org uuid, p_worksite_id uuid, p_work_date date)
returns void
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.assert_supervisor_work_date(p_org, p_worksite_id, p_work_date);
  if private.has_org_role(p_org, array['owner','admin']::public.organization_role[]) then
    return;
  end if;
  perform private.assert_worksite_access(p_org, p_worksite_id);
end;
$$;

create or replace function private.assert_valid_units(p_units numeric)
returns void
language plpgsql immutable
set search_path = ''
as $$
begin
  if p_units is null or p_units < 0 or p_units * 2 <> floor(p_units * 2) then
    raise exception 'invalid units' using errcode = '22023';
  end if;
end;
$$;

create or replace function private.assert_valid_proof_path(
  p_org uuid,
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_path text
) returns void
language plpgsql immutable
set search_path = ''
as $$
declare
  parts text[];
  tail text;
begin
  if p_path is null or length(trim(p_path)) = 0 then
    raise exception 'proof image path required' using errcode = '22023';
  end if;
  parts := string_to_array(p_path, '/');
  if array_length(parts, 1) is distinct from 5 then
    raise exception 'invalid proof image path' using errcode = '22023';
  end if;
  if parts[1]::uuid is distinct from p_org then
    raise exception 'proof path organization mismatch' using errcode = '22023';
  end if;
  if parts[2]::uuid is distinct from p_worksite_id then
    raise exception 'proof path worksite mismatch' using errcode = '22023';
  end if;
  if parts[3]::date is distinct from p_work_date then
    raise exception 'proof path date mismatch' using errcode = '22023';
  end if;
  if parts[4]::uuid is distinct from p_employee_id then
    raise exception 'proof path employee mismatch' using errcode = '22023';
  end if;
  tail := parts[5];
  if tail !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.jpe?g$' then
    raise exception 'invalid proof image filename' using errcode = '22023';
  end if;
end;
$$;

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

create or replace function public.ensure_attendance_session(
  p_org uuid,
  p_worksite_id uuid,
  p_work_date date,
  p_actor uuid
) returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_session_id uuid;
begin
  insert into public.attendance_sessions (
    organization_id, worksite_id, work_date, created_by
  ) values (
    p_org, p_worksite_id, p_work_date, p_actor
  )
  on conflict (worksite_id, work_date) do nothing;

  select s.id into v_session_id
  from public.attendance_sessions s
  where s.worksite_id = p_worksite_id and s.work_date = p_work_date;

  return v_session_id;
end;
$$;

create or replace function public.save_attendance_item(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_attendance_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_event_type text;
  v_proof text;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  join public.organizations o on o.id = w.organization_id
  where w.id = p_worksite_id and w.is_active and o.is_active;

  if v_org is null then
    raise exception 'invalid or inactive worksite' using errcode = '22023';
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, p_work_date);

  if not private.employee_eligible(v_org, p_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  if p_units > 0 then
    perform private.assert_valid_proof_path(
      v_org, p_worksite_id, p_work_date, p_employee_id, p_proof_image_path
    );
    v_proof := trim(p_proof_image_path);
  else
    v_proof := null;
  end if;

  v_session_id := public.ensure_attendance_session(v_org, p_worksite_id, p_work_date, v_uid);

  select to_jsonb(r.*) into v_old
  from public.attendance_records r
  where r.session_id = v_session_id and r.employee_id = p_employee_id;

  insert into public.attendance_records (
    organization_id, session_id, employee_id, units, source, remarks, marked_by,
    proof_image_path, proof_captured_at
  ) values (
    v_org, v_session_id, p_employee_id, p_units, 'manual', p_remarks, v_uid,
    v_proof,
    case when p_units > 0 and v_proof is not null then now() else null end
  )
  on conflict (session_id, employee_id) do update set
    units = excluded.units,
    remarks = excluded.remarks,
    marked_by = excluded.marked_by,
    source = 'manual',
    proof_image_path = excluded.proof_image_path,
    proof_captured_at = case
      when excluded.units > 0 and excluded.proof_image_path is not null then
        coalesce(public.attendance_records.proof_captured_at, now())
      else null
    end,
    updated_at = now()
  returning id into v_attendance_id;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = v_attendance_id;

  v_event_type := case
    when v_old is null then 'created'
    when v_old ->> 'proof_image_path' is distinct from v_new ->> 'proof_image_path' then 'proof_changed'
    else 'units_changed'
  end;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id
  ) values (
    v_org, v_attendance_id, v_event_type, v_old, v_new, v_uid
  );

  perform private.append_audit_log(
    v_org, v_uid, 'save_attendance_item', 'attendance_records', v_attendance_id, v_old, v_new
  );

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || p_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = p_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return v_attendance_id;
end;
$$;

create or replace function public.add_employee_to_session(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_attendance_id uuid;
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

  if not private.employee_eligible(v_org, p_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  perform private.reassign_employee_worksite(v_org, p_employee_id, p_worksite_id, p_work_date, v_uid);
  v_session_id := public.ensure_attendance_session(v_org, p_worksite_id, p_work_date, v_uid);

  insert into public.attendance_records (
    organization_id, session_id, employee_id, units, source, marked_by
  ) values (
    v_org, v_session_id, p_employee_id, 0, 'manual', v_uid
  )
  on conflict (session_id, employee_id) do nothing
  returning id into v_attendance_id;

  if v_attendance_id is null then
    select r.id into v_attendance_id
    from public.attendance_records r
    where r.session_id = v_session_id and r.employee_id = p_employee_id;
  end if;

  return v_attendance_id;
end;
$$;

create or replace function public.get_session_workers(
  p_worksite_id uuid,
  p_work_date date
) returns table (
  employee_id uuid,
  full_name text,
  assigned_worksite_name text,
  profile_photo_path text,
  units numeric,
  remarks text,
  attendance_id uuid,
  proof_image_path text,
  proof_captured_at timestamptz
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_session_id uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.assert_worksite_access(v_org, p_worksite_id);

  select s.id into v_session_id
  from public.attendance_sessions s
  where s.worksite_id = p_worksite_id and s.work_date = p_work_date;

  if v_session_id is null then
    return;
  end if;

  return query
  select
    e.id,
    e.full_name,
    private.employee_worksite_name(v_org, e.id, p_work_date),
    e.profile_photo_path,
    ar.units,
    ar.remarks,
    ar.id,
    ar.proof_image_path,
    ar.proof_captured_at
  from public.attendance_records ar
  join public.employees e on e.id = ar.employee_id and e.organization_id = v_org
  where ar.session_id = v_session_id
  order by e.full_name;
end;
$$;

create or replace function public.search_session_employees(
  p_worksite_id uuid,
  p_work_date date,
  p_query text
) returns table (
  employee_id uuid,
  full_name text,
  assigned_worksite_name text,
  on_this_worksite boolean,
  profile_photo_path text
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_q text := trim(coalesce(p_query, ''));
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.assert_worksite_access(v_org, p_worksite_id);

  if length(v_q) < 2 then
    return;
  end if;

  return query
  select
    e.id,
    e.full_name,
    private.employee_worksite_name(v_org, e.id, p_work_date),
  exists (
    select 1
    from public.employee_worksite_assignments wa
    where wa.organization_id = v_org
      and wa.employee_id = e.id
      and wa.worksite_id = p_worksite_id
      and p_work_date >= wa.effective_from
      and (wa.effective_to is null or p_work_date <= wa.effective_to)
  ),
    e.profile_photo_path
  from public.employees e
  where e.organization_id = v_org
    and e.status = 'active'
    and e.full_name ilike '%' || v_q || '%'
  order by
    exists (
      select 1
      from public.employee_worksite_assignments wa
      where wa.organization_id = v_org
        and wa.employee_id = e.id
        and wa.worksite_id = p_worksite_id
        and p_work_date >= wa.effective_from
        and (wa.effective_to is null or p_work_date <= wa.effective_to)
    ) desc,
    e.full_name
  limit 25;
end;
$$;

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

create or replace function public.supervisor_create_employee(
  p_worksite_id uuid,
  p_full_name text,
  p_work_date date default current_date
) returns table (
  employee_id uuid,
  full_name text,
  assigned_worksite_name text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_uid uuid := auth.uid();
  v_name text := trim(coalesce(p_full_name, ''));
  v_effective date := coalesce(p_work_date, current_date);
  v_row public.employees%rowtype;
  v_ws_name text;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.organization_id, w.name into v_org, v_ws_name
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, v_effective);

  if length(v_name) < 1 or length(v_name) > 160 then
    raise exception 'full name must be 1–160 characters' using errcode = '22023';
  end if;

  insert into public.employees (
    organization_id, full_name, status
  ) values (
    v_org, v_name, 'active'
  )
  returning * into v_row;

  perform private.append_audit_log(
    v_org,
    v_uid,
    'supervisor_create_employee',
    'employees',
    v_row.id,
    null,
    to_jsonb(v_row)
  );

  perform private.reassign_employee_worksite(v_org, v_row.id, p_worksite_id, v_effective, v_uid);
  perform public.add_employee_to_session(p_worksite_id, v_effective, v_row.id);

  return query
  select v_row.id, v_row.full_name, coalesce(v_ws_name, private.employee_worksite_name(v_org, v_row.id, v_effective));
end;
$$;

-- omitted get_attendance_summary (v4)

create or replace function public.get_worksite_marked_days(
  p_organization_id uuid,
  p_worksite_ids uuid[],
  p_date_from date,
  p_date_to date
) returns table (
  worksite_id uuid,
  work_date date
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_wid uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  if not private.has_org_role(
    p_organization_id,
    array['owner','admin','supervisor']::public.organization_role[]
  ) then
    raise exception 'access denied' using errcode = '42501';
  end if;
  if p_worksite_ids is null or array_length(p_worksite_ids, 1) is null then
    return;
  end if;
  foreach v_wid in array p_worksite_ids loop
    if not exists (
      select 1 from public.worksites w
      where w.id = v_wid and w.organization_id = p_organization_id and w.is_active
    ) then
      raise exception 'invalid worksite' using errcode = '22023';
    end if;
    if not private.has_org_role(p_organization_id, array['owner','admin']::public.organization_role[]) then
      perform private.assert_worksite_access(p_organization_id, v_wid);
    end if;
  end loop;

  return query
  select distinct s.worksite_id, s.work_date
  from public.attendance_sessions s
  join public.attendance_records ar on ar.session_id = s.id and ar.organization_id = s.organization_id
  where s.organization_id = p_organization_id
    and s.worksite_id = any(p_worksite_ids)
    and s.work_date between p_date_from and p_date_to
    and ar.units > 0
    and ar.proof_image_path is not null
    and length(trim(ar.proof_image_path)) > 0;
end;
$$;

create or replace function public.get_attendance_history(
  p_employee_id uuid,
  p_date_from date,
  p_date_to date
) returns table (
  work_date date,
  worksite_id uuid,
  worksite_name text,
  units numeric,
  remarks text,
  attendance_id uuid,
  proof_image_path text
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;

  select e.organization_id into v_org
  from public.employees e
  where e.id = p_employee_id;

  if v_org is null then
    raise exception 'employee not found' using errcode = '22023';
  end if;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  return query
  select
    s.work_date,
    s.worksite_id,
    w.name,
    ar.units,
    ar.remarks,
    ar.id,
    ar.proof_image_path
  from public.attendance_records ar
  join public.attendance_sessions s on s.id = ar.session_id and s.organization_id = ar.organization_id
  join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
  where ar.employee_id = p_employee_id
    and ar.organization_id = v_org
    and s.work_date between p_date_from and p_date_to
  order by s.work_date desc, w.name;
end;
$$;

revoke all on function private.assert_worksite_access(uuid, uuid) from public, anon, authenticated;

revoke all on function public.save_attendance_item(uuid, date, uuid, numeric, text, text) from public, anon;
revoke all on function public.remove_employee_from_session(uuid, date, uuid, boolean) from public, anon;
revoke all on function public.add_employee_to_session(uuid, date, uuid) from public, anon;
revoke all on function public.get_session_workers(uuid, date) from public, anon;
revoke all on function public.search_session_employees(uuid, date, text) from public, anon;
revoke all on function public.supervisor_create_employee(uuid, text, date) from public, anon;
revoke all on function public.get_attendance_history(uuid, date, date) from public, anon;
revoke all on function public.get_worksite_marked_days(uuid, uuid[], date, date) from public, anon;

grant execute on function public.save_attendance_item(uuid, date, uuid, numeric, text, text) to authenticated;
grant execute on function public.remove_employee_from_session(uuid, date, uuid, boolean) to authenticated;
grant execute on function public.add_employee_to_session(uuid, date, uuid) to authenticated;
grant execute on function public.get_session_workers(uuid, date) to authenticated;
grant execute on function public.search_session_employees(uuid, date, text) to authenticated;
grant execute on function public.supervisor_create_employee(uuid, text, date) to authenticated;
grant execute on function public.get_attendance_history(uuid, date, date) to authenticated;
grant execute on function public.get_worksite_marked_days(uuid, uuid[], date, date) to authenticated;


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


-- Admin correction workflow: dedicated RPC, preserve original marked_by, audit reason.

alter table public.attendance_records
  add column if not exists corrected_at timestamptz,
  add column if not exists last_corrected_by uuid references auth.users(id) on delete restrict;

create or replace function public.save_attendance_item(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_attendance_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_event_type text;
  v_proof text;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  join public.organizations o on o.id = w.organization_id
  where w.id = p_worksite_id and w.is_active and o.is_active;

  if v_org is null then
    raise exception 'invalid or inactive worksite' using errcode = '22023';
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, p_work_date);

  if not private.employee_eligible(v_org, p_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  if p_units > 0 then
    perform private.assert_valid_proof_path(
      v_org, p_worksite_id, p_work_date, p_employee_id, p_proof_image_path
    );
    v_proof := trim(p_proof_image_path);
  else
    v_proof := null;
  end if;

  v_session_id := public.ensure_attendance_session(v_org, p_worksite_id, p_work_date, v_uid);

  select to_jsonb(r.*) into v_old
  from public.attendance_records r
  where r.session_id = v_session_id and r.employee_id = p_employee_id;

  if v_old is not null and private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'use correct_attendance_item for admin edits to existing records' using errcode = '42501';
  end if;

  insert into public.attendance_records (
    organization_id, session_id, employee_id, units, source, remarks, marked_by,
    proof_image_path, proof_captured_at
  ) values (
    v_org, v_session_id, p_employee_id, p_units, 'manual', p_remarks, v_uid,
    v_proof,
    case when p_units > 0 and v_proof is not null then now() else null end
  )
  on conflict (session_id, employee_id) do update set
    units = excluded.units,
    remarks = excluded.remarks,
    marked_by = excluded.marked_by,
    source = 'manual',
    proof_image_path = excluded.proof_image_path,
    proof_captured_at = case
      when excluded.units > 0 and excluded.proof_image_path is not null then
        coalesce(public.attendance_records.proof_captured_at, now())
      else null
    end,
    updated_at = now()
  returning id into v_attendance_id;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = v_attendance_id;

  v_event_type := case
    when v_old is null then 'created'
    when v_old ->> 'proof_image_path' is distinct from v_new ->> 'proof_image_path' then 'proof_changed'
    when (v_old ->> 'units')::numeric is distinct from (v_new ->> 'units')::numeric then 'units_changed'
    when v_old ->> 'remarks' is distinct from v_new ->> 'remarks' then 'remarks_changed'
    else 'units_changed'
  end;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id
  ) values (
    v_org, v_attendance_id, v_event_type, v_old, v_new, v_uid
  );

  perform private.append_audit_log(
    v_org, v_uid, 'save_attendance_item', 'attendance_records', v_attendance_id, v_old, v_new
  );

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || p_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = p_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return v_attendance_id;
end;
$$;

create or replace function public.correct_attendance_item(
  p_attendance_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null,
  p_reason text default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_rec public.attendance_records%rowtype;
  v_worksite_id uuid;
  v_work_date date;
  v_employee_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_proof text;
  v_old_units numeric;
  v_old_proof text;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_reason is null or length(trim(p_reason)) < 3 then
    raise exception 'correction reason required (min 3 characters)' using errcode = '22023';
  end if;
  if length(trim(p_reason)) > 1000 then
    raise exception 'correction reason exceeds maximum length' using errcode = '22023';
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select r.* into v_rec
  from public.attendance_records r
  where r.id = p_attendance_id
  for update;

  if not found then
    raise exception 'attendance record not found' using errcode = '22023';
  end if;

  v_org := v_rec.organization_id;
  v_employee_id := v_rec.employee_id;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  select s.worksite_id, s.work_date into v_worksite_id, v_work_date
  from public.attendance_sessions s
  where s.id = v_rec.session_id and s.organization_id = v_org
  for update;

  if v_worksite_id is null then
    raise exception 'invalid attendance session' using errcode = '22023';
  end if;

  if not private.employee_eligible(v_org, v_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  v_old_units := v_rec.units;
  v_old_proof := v_rec.proof_image_path;

  if p_units > 0 then
    if v_old_units = 0 or coalesce(v_old_proof, '') is distinct from coalesce(nullif(trim(p_proof_image_path), ''), '') then
      if p_proof_image_path is null or length(trim(p_proof_image_path)) = 0 then
        raise exception 'proof image path required for correction' using errcode = '22023';
      end if;
    end if;
    if p_proof_image_path is not null and length(trim(p_proof_image_path)) > 0 then
      perform private.assert_valid_proof_path(
        v_org, v_worksite_id, v_work_date, v_employee_id, p_proof_image_path
      );
      v_proof := trim(p_proof_image_path);
    elsif v_old_units > 0 and coalesce(v_old_proof, '') <> '' then
      v_proof := v_old_proof;
    else
      raise exception 'proof image path required when units are greater than zero' using errcode = '22023';
    end if;
  else
    v_proof := null;
  end if;

  v_old := to_jsonb(v_rec);

  update public.attendance_records r
  set
    units = p_units,
    remarks = p_remarks,
    proof_image_path = v_proof,
    proof_captured_at = case
      when p_units > 0 and v_proof is not null then
        case
          when v_proof is distinct from v_old_proof then now()
          else coalesce(r.proof_captured_at, now())
        end
      else null
    end,
    corrected_at = now(),
    last_corrected_by = v_uid,
    updated_at = now()
  where r.id = p_attendance_id;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = p_attendance_id;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id, reason
  ) values (
    v_org, p_attendance_id, 'corrected', v_old, v_new, v_uid, trim(p_reason)
  );

  perform private.append_audit_log(
    v_org, v_uid, 'correct_attendance_item', 'attendance_records', p_attendance_id, v_old, v_new
  );

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || v_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = v_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return p_attendance_id;
end;
$$;

create or replace function public.get_attendance_events(p_attendance_id uuid)
returns table (
  event_type text,
  old_values jsonb,
  new_values jsonb,
  actor_id uuid,
  reason text,
  created_at timestamptz
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select r.organization_id into v_org
  from public.attendance_records r
  where r.id = p_attendance_id;

  if v_org is null then
    raise exception 'attendance record not found' using errcode = '22023';
  end if;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  return query
  select e.event_type, e.old_values, e.new_values, e.actor_id, e.reason, e.created_at
  from public.attendance_events e
  where e.attendance_id = p_attendance_id
    and e.organization_id = v_org
  order by e.created_at asc, e.id asc;
end;
$$;

-- Postgres cannot change RETURNS TABLE shape with CREATE OR REPLACE; drop first.
drop function if exists public.get_session_workers(uuid, date);

create or replace function public.get_session_workers(
  p_worksite_id uuid,
  p_work_date date
) returns table (
  employee_id uuid,
  full_name text,
  assigned_worksite_name text,
  profile_photo_path text,
  units numeric,
  remarks text,
  attendance_id uuid,
  proof_image_path text,
  proof_captured_at timestamptz,
  marked_by uuid,
  created_at timestamptz,
  updated_at timestamptz,
  corrected_at timestamptz,
  last_corrected_by uuid,
  has_been_corrected boolean
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_session_id uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.assert_worksite_access(v_org, p_worksite_id);

  select s.id into v_session_id
  from public.attendance_sessions s
  where s.worksite_id = p_worksite_id and s.work_date = p_work_date;

  if v_session_id is null then
    return;
  end if;

  return query
  select
    e.id,
    e.full_name,
    private.employee_worksite_name(v_org, e.id, p_work_date),
    e.profile_photo_path,
    ar.units,
    ar.remarks,
    ar.id,
    ar.proof_image_path,
    ar.proof_captured_at,
    ar.marked_by,
    ar.created_at,
    ar.updated_at,
    ar.corrected_at,
    ar.last_corrected_by,
    (ar.corrected_at is not null)
  from public.attendance_records ar
  join public.employees e on e.id = ar.employee_id and e.organization_id = v_org
  where ar.session_id = v_session_id
  order by e.full_name;
end;
$$;

drop function if exists public.get_attendance_history(uuid, date, date);

create or replace function public.get_attendance_history(
  p_employee_id uuid,
  p_date_from date,
  p_date_to date
) returns table (
  work_date date,
  worksite_id uuid,
  worksite_name text,
  units numeric,
  remarks text,
  attendance_id uuid,
  proof_image_path text,
  marked_by uuid,
  created_at timestamptz,
  updated_at timestamptz,
  corrected_at timestamptz,
  last_corrected_by uuid,
  has_been_corrected boolean
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;

  select e.organization_id into v_org
  from public.employees e
  where e.id = p_employee_id;

  if v_org is null then
    raise exception 'employee not found' using errcode = '22023';
  end if;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  return query
  select
    s.work_date,
    s.worksite_id,
    w.name,
    ar.units,
    ar.remarks,
    ar.id,
    ar.proof_image_path,
    ar.marked_by,
    ar.created_at,
    ar.updated_at,
    ar.corrected_at,
    ar.last_corrected_by,
    (ar.corrected_at is not null)
  from public.attendance_records ar
  join public.attendance_sessions s on s.id = ar.session_id and s.organization_id = ar.organization_id
  join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
  where ar.employee_id = p_employee_id
    and ar.organization_id = v_org
    and s.work_date between p_date_from and p_date_to
  order by s.work_date desc, w.name;
end;
$$;

revoke all on function public.correct_attendance_item(uuid, numeric, text, text, text) from public, anon;
revoke all on function public.get_attendance_events(uuid) from public, anon;

grant execute on function public.correct_attendance_item(uuid, numeric, text, text, text) to authenticated;
grant execute on function public.get_attendance_events(uuid) to authenticated;
grant execute on function public.get_session_workers(uuid, date) to authenticated;
grant execute on function public.get_attendance_history(uuid, date, date) to authenticated;


-- Write idempotency keys, history pagination, index hygiene.

create table if not exists private.attendance_idempotency (
  idempotency_key text primary key,
  organization_id uuid not null references public.organizations(id) on delete cascade,
  attendance_id uuid not null,
  created_at timestamptz not null default now()
);

revoke all on table private.attendance_idempotency from public, anon, authenticated;

create index if not exists attendance_idempotency_org_created
  on private.attendance_idempotency (organization_id, created_at desc);

-- Optional cleanup: keys older than 7 days (run via cron or manual).
-- delete from private.attendance_idempotency where created_at < now() - interval '7 days';

drop function if exists public.save_attendance_item(uuid, date, uuid, numeric, text, text);

create or replace function public.save_attendance_item(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null,
  p_idempotency_key text default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_attendance_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_event_type text;
  v_proof text;
  v_existing uuid;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    if length(trim(p_idempotency_key)) > 128 then
      raise exception 'idempotency key too long' using errcode = '22023';
    end if;
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  join public.organizations o on o.id = w.organization_id
  where w.id = p_worksite_id and w.is_active and o.is_active;

  if v_org is null then
    raise exception 'invalid or inactive worksite' using errcode = '22023';
  end if;

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    select i.attendance_id into v_existing
    from private.attendance_idempotency i
    where i.idempotency_key = trim(p_idempotency_key)
      and i.organization_id = v_org;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, p_work_date);

  if not private.employee_eligible(v_org, p_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  if p_units > 0 then
    perform private.assert_valid_proof_path(
      v_org, p_worksite_id, p_work_date, p_employee_id, p_proof_image_path
    );
    v_proof := trim(p_proof_image_path);
  else
    v_proof := null;
  end if;

  v_session_id := public.ensure_attendance_session(v_org, p_worksite_id, p_work_date, v_uid);

  select to_jsonb(r.*) into v_old
  from public.attendance_records r
  where r.session_id = v_session_id and r.employee_id = p_employee_id;

  if v_old is not null and private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'use correct_attendance_item for admin edits to existing records' using errcode = '42501';
  end if;

  insert into public.attendance_records (
    organization_id, session_id, employee_id, units, source, remarks, marked_by,
    proof_image_path, proof_captured_at
  ) values (
    v_org, v_session_id, p_employee_id, p_units, 'manual', p_remarks, v_uid,
    v_proof,
    case when p_units > 0 and v_proof is not null then now() else null end
  )
  on conflict (session_id, employee_id) do update set
    units = excluded.units,
    remarks = excluded.remarks,
    marked_by = excluded.marked_by,
    source = 'manual',
    proof_image_path = excluded.proof_image_path,
    proof_captured_at = case
      when excluded.units > 0 and excluded.proof_image_path is not null then
        coalesce(public.attendance_records.proof_captured_at, now())
      else null
    end,
    updated_at = now()
  returning id into v_attendance_id;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = v_attendance_id;

  v_event_type := case
    when v_old is null then 'created'
    when v_old ->> 'proof_image_path' is distinct from v_new ->> 'proof_image_path' then 'proof_changed'
    when (v_old ->> 'units')::numeric is distinct from (v_new ->> 'units')::numeric then 'units_changed'
    when v_old ->> 'remarks' is distinct from v_new ->> 'remarks' then 'remarks_changed'
    else 'units_changed'
  end;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id
  ) values (
    v_org, v_attendance_id, v_event_type, v_old, v_new, v_uid
  );

  perform private.append_audit_log(
    v_org, v_uid, 'save_attendance_item', 'attendance_records', v_attendance_id, v_old, v_new
  );

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    insert into private.attendance_idempotency (idempotency_key, organization_id, attendance_id)
    values (trim(p_idempotency_key), v_org, v_attendance_id)
    on conflict (idempotency_key) do nothing;
  end if;

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || p_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = p_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return v_attendance_id;
end;
$$;

drop function if exists public.correct_attendance_item(uuid, numeric, text, text, text);

create or replace function public.correct_attendance_item(
  p_attendance_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null,
  p_reason text default null,
  p_idempotency_key text default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_rec public.attendance_records%rowtype;
  v_worksite_id uuid;
  v_work_date date;
  v_employee_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_proof text;
  v_old_units numeric;
  v_old_proof text;
  v_existing uuid;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_reason is null or length(trim(p_reason)) < 3 then
    raise exception 'correction reason required (min 3 characters)' using errcode = '22023';
  end if;
  if length(trim(p_reason)) > 1000 then
    raise exception 'correction reason exceeds maximum length' using errcode = '22023';
  end if;
  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 128 then
    raise exception 'idempotency key too long' using errcode = '22023';
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select r.* into v_rec
  from public.attendance_records r
  where r.id = p_attendance_id
  for update;

  if not found then
    raise exception 'attendance record not found' using errcode = '22023';
  end if;

  v_org := v_rec.organization_id;

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    select i.attendance_id into v_existing
    from private.attendance_idempotency i
    where i.idempotency_key = trim(p_idempotency_key)
      and i.organization_id = v_org;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  v_employee_id := v_rec.employee_id;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  select s.worksite_id, s.work_date into v_worksite_id, v_work_date
  from public.attendance_sessions s
  where s.id = v_rec.session_id and s.organization_id = v_org
  for update;

  if v_worksite_id is null then
    raise exception 'invalid attendance session' using errcode = '22023';
  end if;

  if not private.employee_eligible(v_org, v_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  v_old_units := v_rec.units;
  v_old_proof := v_rec.proof_image_path;

  if p_units > 0 then
    if v_old_units = 0 or coalesce(v_old_proof, '') is distinct from coalesce(nullif(trim(p_proof_image_path), ''), '') then
      if p_proof_image_path is null or length(trim(p_proof_image_path)) = 0 then
        raise exception 'proof image path required for correction' using errcode = '22023';
      end if;
    end if;
    if p_proof_image_path is not null and length(trim(p_proof_image_path)) > 0 then
      perform private.assert_valid_proof_path(
        v_org, v_worksite_id, v_work_date, v_employee_id, p_proof_image_path
      );
      v_proof := trim(p_proof_image_path);
    elsif v_old_units > 0 and coalesce(v_old_proof, '') <> '' then
      v_proof := v_old_proof;
    else
      raise exception 'proof image path required when units are greater than zero' using errcode = '22023';
    end if;
  else
    v_proof := null;
  end if;

  v_old := to_jsonb(v_rec);

  update public.attendance_records r
  set
    units = p_units,
    remarks = p_remarks,
    proof_image_path = v_proof,
    proof_captured_at = case
      when p_units > 0 and v_proof is not null then
        case
          when v_proof is distinct from v_old_proof then now()
          else coalesce(r.proof_captured_at, now())
        end
      else null
    end,
    corrected_at = now(),
    last_corrected_by = v_uid,
    updated_at = now()
  where r.id = p_attendance_id;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = p_attendance_id;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id, reason
  ) values (
    v_org, p_attendance_id, 'corrected', v_old, v_new, v_uid, trim(p_reason)
  );

  perform private.append_audit_log(
    v_org, v_uid, 'correct_attendance_item', 'attendance_records', p_attendance_id, v_old, v_new
  );

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    insert into private.attendance_idempotency (idempotency_key, organization_id, attendance_id)
    values (trim(p_idempotency_key), v_org, p_attendance_id)
    on conflict (idempotency_key) do nothing;
  end if;

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || v_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = v_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return p_attendance_id;
end;
$$;

drop function if exists public.get_attendance_history(uuid, date, date);

create or replace function public.get_attendance_history(
  p_employee_id uuid,
  p_date_from date,
  p_date_to date,
  p_limit int default 100,
  p_offset int default 0
) returns table (
  work_date date,
  worksite_id uuid,
  worksite_name text,
  units numeric,
  remarks text,
  attendance_id uuid,
  proof_image_path text,
  marked_by uuid,
  created_at timestamptz,
  updated_at timestamptz,
  corrected_at timestamptz,
  last_corrected_by uuid,
  has_been_corrected boolean,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_limit int;
  v_offset int;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;

  v_limit := greatest(1, least(coalesce(p_limit, 100), 200));
  v_offset := greatest(coalesce(p_offset, 0), 0);

  select e.organization_id into v_org
  from public.employees e
  where e.id = p_employee_id;

  if v_org is null then
    raise exception 'employee not found' using errcode = '22023';
  end if;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  return query
  with base as (
    select
      s.work_date,
      s.worksite_id,
      w.name as worksite_name,
      ar.units,
      ar.remarks,
      ar.id as attendance_id,
      ar.proof_image_path,
      ar.marked_by,
      ar.created_at,
      ar.updated_at,
      ar.corrected_at,
      ar.last_corrected_by,
      (ar.corrected_at is not null) as has_been_corrected
    from public.attendance_records ar
    join public.attendance_sessions s on s.id = ar.session_id and s.organization_id = ar.organization_id
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    where ar.employee_id = p_employee_id
      and ar.organization_id = v_org
      and s.work_date between p_date_from and p_date_to
  ),
  counted as (
    select count(*)::bigint as cnt from base
  )
  select
    b.work_date,
    b.worksite_id,
    b.worksite_name,
    b.units,
    b.remarks,
    b.attendance_id,
    b.proof_image_path,
    b.marked_by,
    b.created_at,
    b.updated_at,
    b.corrected_at,
    b.last_corrected_by,
    b.has_been_corrected,
  c.cnt
  from base b
  cross join counted c
  order by b.work_date desc, b.worksite_name
  limit v_limit offset v_offset;
end;
$$;

create index if not exists audit_logs_org_action_created
  on public.audit_logs (organization_id, action, created_at desc);

revoke all on function public.save_attendance_item(uuid, date, uuid, numeric, text, text, text) from public, anon;
grant execute on function public.save_attendance_item(uuid, date, uuid, numeric, text, text, text) to authenticated;

revoke all on function public.correct_attendance_item(uuid, numeric, text, text, text, text) from public, anon;
grant execute on function public.correct_attendance_item(uuid, numeric, text, text, text, text) to authenticated;

grant execute on function public.get_attendance_history(uuid, date, date, int, int) to authenticated;


-- Optimistic concurrency on attendance writes (row_version + updated_at).

alter table public.attendance_records
  add column if not exists row_version bigint not null default 1;

update public.attendance_records
set row_version = 1
where row_version is null;

create or replace function public.bump_attendance_record_version()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'INSERT' then
    new.row_version := coalesce(new.row_version, 1);
    return new;
  end if;
  new.updated_at := now();
  new.row_version := old.row_version + 1;
  return new;
end;
$$;

drop trigger if exists attendance_records_updated on public.attendance_records;
create trigger attendance_records_updated
  before insert or update on public.attendance_records
  for each row execute function public.bump_attendance_record_version();

drop function if exists public.save_attendance_item(uuid, date, uuid, numeric, text, text, text);

create or replace function public.save_attendance_item(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null,
  p_idempotency_key text default null,
  p_expected_row_version bigint default null,
  p_expected_updated_at timestamptz default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_attendance_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_event_type text;
  v_proof text;
  v_existing uuid;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    if length(trim(p_idempotency_key)) > 128 then
      raise exception 'idempotency key too long' using errcode = '22023';
    end if;
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  join public.organizations o on o.id = w.organization_id
  where w.id = p_worksite_id and w.is_active and o.is_active;

  if v_org is null then
    raise exception 'invalid or inactive worksite' using errcode = '22023';
  end if;

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    select i.attendance_id into v_existing
    from private.attendance_idempotency i
    where i.idempotency_key = trim(p_idempotency_key)
      and i.organization_id = v_org;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, p_work_date);

  if not private.employee_eligible(v_org, p_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  if p_units > 0 then
    perform private.assert_valid_proof_path(
      v_org, p_worksite_id, p_work_date, p_employee_id, p_proof_image_path
    );
    v_proof := trim(p_proof_image_path);
  else
    v_proof := null;
  end if;

  v_session_id := public.ensure_attendance_session(v_org, p_worksite_id, p_work_date, v_uid);

  select to_jsonb(r.*) into v_old
  from public.attendance_records r
  where r.session_id = v_session_id and r.employee_id = p_employee_id;

  if v_old is not null and private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'use correct_attendance_item for admin edits to existing records' using errcode = '42501';
  end if;

  if v_old is null then
    insert into public.attendance_records (
      organization_id, session_id, employee_id, units, source, remarks, marked_by,
      proof_image_path, proof_captured_at
    ) values (
      v_org, v_session_id, p_employee_id, p_units, 'manual', p_remarks, v_uid,
      v_proof,
      case when p_units > 0 and v_proof is not null then now() else null end
    )
  returning id into v_attendance_id;
  else
    if p_expected_row_version is null or p_expected_updated_at is null then
      raise exception 'expected row version and updated_at required for update' using errcode = '22023';
    end if;

    update public.attendance_records r
    set
      units = p_units,
      remarks = p_remarks,
      marked_by = v_uid,
      source = 'manual',
      proof_image_path = v_proof,
      proof_captured_at = case
        when p_units > 0 and v_proof is not null then
          coalesce(r.proof_captured_at, now())
        else null
      end
    where r.session_id = v_session_id
      and r.employee_id = p_employee_id
      and r.row_version = p_expected_row_version
      and r.updated_at = p_expected_updated_at
    returning r.id into v_attendance_id;

    if v_attendance_id is null then
      raise exception 'ATTENDANCE_VERSION_CONFLICT' using errcode = 'P0001';
    end if;
  end if;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = v_attendance_id;

  v_event_type := case
    when v_old is null then 'created'
    when v_old ->> 'proof_image_path' is distinct from v_new ->> 'proof_image_path' then 'proof_changed'
    when (v_old ->> 'units')::numeric is distinct from (v_new ->> 'units')::numeric then 'units_changed'
    when v_old ->> 'remarks' is distinct from v_new ->> 'remarks' then 'remarks_changed'
    else 'units_changed'
  end;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id
  ) values (
    v_org, v_attendance_id, v_event_type, v_old, v_new, v_uid
  );

  perform private.append_audit_log(
    v_org, v_uid, 'save_attendance_item', 'attendance_records', v_attendance_id, v_old, v_new
  );

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    insert into private.attendance_idempotency (idempotency_key, organization_id, attendance_id)
    values (trim(p_idempotency_key), v_org, v_attendance_id)
    on conflict (idempotency_key) do nothing;
  end if;

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || p_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = p_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return v_attendance_id;
end;
$$;

drop function if exists public.correct_attendance_item(uuid, numeric, text, text, text, text);

create or replace function public.correct_attendance_item(
  p_attendance_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null,
  p_reason text default null,
  p_idempotency_key text default null,
  p_expected_row_version bigint default null,
  p_expected_updated_at timestamptz default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_rec public.attendance_records%rowtype;
  v_worksite_id uuid;
  v_work_date date;
  v_employee_id uuid;
  v_old jsonb;
  v_new jsonb;
  v_proof text;
  v_old_units numeric;
  v_old_proof text;
  v_existing uuid;
  v_rows int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if p_reason is null or length(trim(p_reason)) < 3 then
    raise exception 'correction reason required (min 3 characters)' using errcode = '22023';
  end if;
  if length(trim(p_reason)) > 1000 then
    raise exception 'correction reason exceeds maximum length' using errcode = '22023';
  end if;
  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 128 then
    raise exception 'idempotency key too long' using errcode = '22023';
  end if;
  if p_expected_row_version is null or p_expected_updated_at is null then
    raise exception 'expected row version and updated_at required for correction' using errcode = '22023';
  end if;
  perform private.assert_valid_units(p_units);
  if p_remarks is not null and length(p_remarks) > 1000 then
    raise exception 'remarks exceed maximum length' using errcode = '22023';
  end if;

  select r.* into v_rec
  from public.attendance_records r
  where r.id = p_attendance_id
  for update;

  if not found then
    raise exception 'attendance record not found' using errcode = '22023';
  end if;

  v_org := v_rec.organization_id;

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    select i.attendance_id into v_existing
    from private.attendance_idempotency i
    where i.idempotency_key = trim(p_idempotency_key)
      and i.organization_id = v_org;
    if v_existing is not null then
      return v_existing;
    end if;
  end if;

  v_employee_id := v_rec.employee_id;

  if not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  if v_rec.row_version is distinct from p_expected_row_version
     or v_rec.updated_at is distinct from p_expected_updated_at then
    raise exception 'ATTENDANCE_VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  select s.worksite_id, s.work_date into v_worksite_id, v_work_date
  from public.attendance_sessions s
  where s.id = v_rec.session_id and s.organization_id = v_org
  for update;

  if v_worksite_id is null then
    raise exception 'invalid attendance session' using errcode = '22023';
  end if;

  if not private.employee_eligible(v_org, v_employee_id) then
    raise exception 'employee is not active in this organization' using errcode = '22023';
  end if;

  v_old_units := v_rec.units;
  v_old_proof := v_rec.proof_image_path;

  if p_units > 0 then
    if v_old_units = 0 or coalesce(v_old_proof, '') is distinct from coalesce(nullif(trim(p_proof_image_path), ''), '') then
      if p_proof_image_path is null or length(trim(p_proof_image_path)) = 0 then
        raise exception 'proof image path required for correction' using errcode = '22023';
      end if;
    end if;
    if p_proof_image_path is not null and length(trim(p_proof_image_path)) > 0 then
      perform private.assert_valid_proof_path(
        v_org, v_worksite_id, v_work_date, v_employee_id, p_proof_image_path
      );
      v_proof := trim(p_proof_image_path);
    elsif v_old_units > 0 and coalesce(v_old_proof, '') <> '' then
      v_proof := v_old_proof;
    else
      raise exception 'proof image path required when units are greater than zero' using errcode = '22023';
    end if;
  else
    v_proof := null;
  end if;

  v_old := to_jsonb(v_rec);

  update public.attendance_records r
  set
    units = p_units,
    remarks = p_remarks,
    proof_image_path = v_proof,
    proof_captured_at = case
      when p_units > 0 and v_proof is not null then
        case
          when v_proof is distinct from v_old_proof then now()
          else coalesce(r.proof_captured_at, now())
        end
      else null
    end,
    corrected_at = now(),
    last_corrected_by = v_uid
  where r.id = p_attendance_id
    and r.row_version = p_expected_row_version
    and r.updated_at = p_expected_updated_at;

  get diagnostics v_rows = row_count;
  if v_rows = 0 then
    raise exception 'ATTENDANCE_VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  select to_jsonb(r.*) into v_new
  from public.attendance_records r
  where r.id = p_attendance_id;

  insert into public.attendance_events (
    organization_id, attendance_id, event_type, old_values, new_values, actor_id, reason
  ) values (
    v_org, p_attendance_id, 'corrected', v_old, v_new, v_uid, trim(p_reason)
  );

  perform private.append_audit_log(
    v_org, v_uid, 'correct_attendance_item', 'attendance_records', p_attendance_id, v_old, v_new
  );

  if p_idempotency_key is not null and length(trim(p_idempotency_key)) > 0 then
    insert into private.attendance_idempotency (idempotency_key, organization_id, attendance_id)
    values (trim(p_idempotency_key), v_org, p_attendance_id)
    on conflict (idempotency_key) do nothing;
  end if;

  if v_proof is not null and length(v_proof) > 0 then
    update public.employees e
    set
      profile_photo_path = v_org::text || '/profiles/' || p_employee_id::text || '.jpg',
      profile_photo_captured_at = now(),
      updated_at = now()
    where e.id = v_employee_id
      and e.organization_id = v_org
      and (
        e.profile_photo_path is null
        or length(trim(e.profile_photo_path)) = 0
      );
  end if;

  return p_attendance_id;
end;
$$;

drop function if exists public.get_session_workers(uuid, date);

create or replace function public.get_session_workers(
  p_worksite_id uuid,
  p_work_date date
) returns table (
  employee_id uuid,
  full_name text,
  assigned_worksite_name text,
  profile_photo_path text,
  units numeric,
  remarks text,
  attendance_id uuid,
  proof_image_path text,
  proof_captured_at timestamptz,
  marked_by uuid,
  created_at timestamptz,
  updated_at timestamptz,
  row_version bigint,
  corrected_at timestamptz,
  last_corrected_by uuid,
  has_been_corrected boolean
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_session_id uuid;
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.assert_worksite_access(v_org, p_worksite_id);

  select s.id into v_session_id
  from public.attendance_sessions s
  where s.worksite_id = p_worksite_id and s.work_date = p_work_date;

  if v_session_id is null then
    return;
  end if;

  return query
  select
    e.id,
    e.full_name,
    private.employee_worksite_name(v_org, e.id, p_work_date),
    e.profile_photo_path,
    ar.units,
    ar.remarks,
    ar.id,
    ar.proof_image_path,
    ar.proof_captured_at,
    ar.marked_by,
    ar.created_at,
    ar.updated_at,
    ar.row_version,
    ar.corrected_at,
    ar.last_corrected_by,
    (ar.corrected_at is not null)
  from public.attendance_records ar
  join public.employees e on e.id = ar.employee_id and e.organization_id = v_org
  where ar.session_id = v_session_id
  order by e.full_name;
end;
$$;

revoke all on function public.save_attendance_item(uuid, date, uuid, numeric, text, text, text, bigint, timestamptz) from public, anon;
grant execute on function public.save_attendance_item(uuid, date, uuid, numeric, text, text, text, bigint, timestamptz) to authenticated;

revoke all on function public.correct_attendance_item(uuid, numeric, text, text, text, text, bigint, timestamptz) from public, anon;
grant execute on function public.correct_attendance_item(uuid, numeric, text, text, text, text, bigint, timestamptz) to authenticated;

grant execute on function public.get_session_workers(uuid, date) to authenticated;
