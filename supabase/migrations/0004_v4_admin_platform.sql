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


-- Platform (hyper) admins: cross-organization management.

create or replace function private.is_platform_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.platform_admins pa
    join public.user_profiles p on p.id = pa.user_id
    where pa.user_id = auth.uid() and p.is_active
  );
$$;

revoke all on function private.is_platform_admin() from public, anon;
grant execute on function private.is_platform_admin() to authenticated;

create policy platform_admins_self_read on public.platform_admins for select to authenticated
  using (user_id = auth.uid() or private.is_platform_admin());

drop policy if exists organizations_read on public.organizations;
create policy organizations_read on public.organizations for select to authenticated
  using (
    private.is_platform_admin()
    or private.has_org_role(id, array['owner','admin','supervisor']::public.organization_role[])
  );

drop policy if exists memberships_read on public.organization_memberships;
create policy memberships_read on public.organization_memberships for select to authenticated
  using (
    user_id = auth.uid()
    or private.has_org_role(organization_id, array['owner','admin']::public.organization_role[])
    or private.is_platform_admin()
  );

drop policy if exists profiles_read on public.user_profiles;
create policy profiles_read on public.user_profiles for select to authenticated
  using (
    user_profiles.id = auth.uid()
    or private.is_platform_admin()
    or exists (
      select 1 from public.organization_memberships mine
      join public.organization_memberships target on target.organization_id = mine.organization_id
      where mine.user_id = auth.uid() and mine.is_active and target.user_id = user_profiles.id and target.is_active
        and private.has_org_role(mine.organization_id, array['owner','admin']::public.organization_role[])
    )
  );

create or replace function public.platform_is_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_platform_admin();
$$;

grant execute on function public.platform_is_admin() to authenticated;
revoke all on function public.platform_is_admin() from public, anon;

create or replace function private.platform_assert()
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.is_platform_admin() then
    raise exception 'platform access denied' using errcode = '42501';
  end if;
end;
$$;

create or replace function public.platform_list_organizations()
returns table (
  id uuid,
  name text,
  is_active boolean,
  created_at timestamptz,
  member_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  return query
  select
    o.id,
    o.name,
    o.is_active,
    o.created_at,
    count(m.id)::bigint
  from public.organizations o
  left join public.organization_memberships m
    on m.organization_id = o.id and m.is_active
  group by o.id
  order by o.name;
end;
$$;

create or replace function public.platform_create_organization(p_name text)
returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_name text := trim(coalesce(p_name, ''));
  v_id uuid;
begin
  perform private.platform_assert();
  if length(v_name) < 1 or length(v_name) > 160 then
    raise exception 'organization name must be 1–160 characters' using errcode = '22023';
  end if;
  insert into public.organizations (name) values (v_name) returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.platform_set_organization_active(
  p_organization_id uuid,
  p_is_active boolean
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  update public.organizations o
  set is_active = p_is_active, updated_at = now()
  where o.id = p_organization_id;
  if not found then
    raise exception 'organization not found' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.platform_list_memberships(p_organization_id uuid)
returns table (
  membership_id uuid,
  user_id uuid,
  username text,
  full_name text,
  role public.organization_role,
  membership_active boolean,
  profile_active boolean
)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  return query
  select
    m.id,
    m.user_id,
    p.username::text,
    p.full_name,
    m.role,
    m.is_active,
    p.is_active
  from public.organization_memberships m
  join public.user_profiles p on p.id = m.user_id
  where m.organization_id = p_organization_id
  order by p.username;
end;
$$;

create or replace function public.platform_set_membership_active(
  p_membership_id uuid,
  p_is_active boolean
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  update public.organization_memberships m
  set is_active = p_is_active
  where m.id = p_membership_id;
  if not found then
    raise exception 'membership not found' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.platform_set_membership_role(
  p_membership_id uuid,
  p_role public.organization_role
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  if p_role is null then
    raise exception 'invalid role' using errcode = '22023';
  end if;
  update public.organization_memberships m
  set role = p_role
  where m.id = p_membership_id;
  if not found then
    raise exception 'membership not found' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.platform_set_profile_active(
  p_user_id uuid,
  p_is_active boolean
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  update public.user_profiles p
  set is_active = p_is_active, updated_at = now()
  where p.id = p_user_id;
  if not found then
    raise exception 'user not found' using errcode = '22023';
  end if;
end;
$$;

revoke all on function public.platform_list_organizations() from public, anon;
revoke all on function public.platform_create_organization(text) from public, anon;
revoke all on function public.platform_set_organization_active(uuid, boolean) from public, anon;
revoke all on function public.platform_list_memberships(uuid) from public, anon;
revoke all on function public.platform_set_membership_active(uuid, boolean) from public, anon;
revoke all on function public.platform_set_membership_role(uuid, public.organization_role) from public, anon;
revoke all on function public.platform_set_profile_active(uuid, boolean) from public, anon;

grant execute on function public.platform_list_organizations() to authenticated;
grant execute on function public.platform_create_organization(text) to authenticated;
grant execute on function public.platform_set_organization_active(uuid, boolean) to authenticated;
grant execute on function public.platform_list_memberships(uuid) to authenticated;
grant execute on function public.platform_set_membership_active(uuid, boolean) to authenticated;
grant execute on function public.platform_set_membership_role(uuid, public.organization_role) to authenticated;
grant execute on function public.platform_set_profile_active(uuid, boolean) to authenticated;

grant select on public.platform_admins to authenticated;


-- Public admin RPC for dated employee–worksite assignments (uses overlap-safe private helper).
-- Trigger: only owners may grant or change role to owner.

create or replace function public.admin_reassign_employee_worksite(
  p_employee_id uuid,
  p_worksite_id uuid,
  p_effective_from date,
  p_effective_to date default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_assignment_id uuid;
  v_to date;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select e.organization_id into v_org
  from public.employees e
  where e.id = p_employee_id and e.status = 'active';

  if v_org is null then
    raise exception 'invalid employee' using errcode = '22023';
  end if;

  if not private.has_org_role(v_org, array['owner', 'admin']::public.organization_role[]) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.worksites w
    where w.id = p_worksite_id and w.organization_id = v_org and w.is_active
  ) then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  v_to := p_effective_to;
  if v_to is not null and v_to < p_effective_from then
    raise exception 'effective_to must be on or after effective_from' using errcode = '22023';
  end if;

  v_assignment_id := private.reassign_employee_worksite(
    v_org, p_employee_id, p_worksite_id, p_effective_from, v_uid
  );

  if v_to is not null then
    update public.employee_worksite_assignments wa
    set effective_to = v_to
    where wa.id = v_assignment_id;
  end if;

  return v_assignment_id;
end;
$$;

grant execute on function public.admin_reassign_employee_worksite(uuid, uuid, date, date) to authenticated;

-- Fix: owner-role guard must allow platform admins and service-role provisioning
-- (platform-manage / provision scripts), not only org owners via auth.uid().

create or replace function private.guard_membership_owner_role()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt_role text := coalesce(auth.jwt() ->> 'role', '');
begin
  if new.role = 'owner'::public.organization_role then
    if tg_op = 'INSERT' or (tg_op = 'UPDATE' and old.role is distinct from new.role) then
      if v_jwt_role = 'service_role' then
        return new;
      end if;
      if private.is_platform_admin() then
        return new;
      end if;
      if private.has_org_role(
        new.organization_id,
        array['owner']::public.organization_role[]
      ) then
        return new;
      end if;
      raise exception 'only owners can grant or change role to owner'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;



drop trigger if exists organization_memberships_guard_owner on public.organization_memberships;
create trigger organization_memberships_guard_owner
  before insert or update on public.organization_memberships
  for each row
  execute function private.guard_membership_owner_role();



-- Admin supervisor ↔ worksite assignments (multi-supervisor).

create or replace function public.admin_assign_supervisor_worksite(
  p_organization_id uuid,
  p_supervisor_membership_id uuid,
  p_worksite_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_membership public.organization_memberships%rowtype;
  v_assignment_id uuid;
begin
  if auth.uid() is not null
    and not private.has_org_role(p_organization_id, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  select * into v_membership
  from public.organization_memberships m
  where m.id = p_supervisor_membership_id
    and m.organization_id = p_organization_id
    and m.is_active
    and m.role = 'supervisor';

  if not found then
    raise exception 'invalid supervisor membership' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.worksites w
    where w.id = p_worksite_id and w.organization_id = p_organization_id and w.is_active
  ) then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  insert into public.supervisor_worksite_assignments (
    organization_id,
    supervisor_membership_id,
    supervisor_user_id,
    worksite_id,
    is_active
  ) values (
    p_organization_id,
    v_membership.id,
    v_membership.user_id,
    p_worksite_id,
    true
  )
  on conflict (worksite_id, supervisor_user_id) do update set
    supervisor_membership_id = excluded.supervisor_membership_id,
    is_active = true
  returning id into v_assignment_id;

  return v_assignment_id;
end;
$$;

create or replace function public.admin_revoke_supervisor_worksite(
  p_assignment_id uuid
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select organization_id into v_org
  from public.supervisor_worksite_assignments
  where id = p_assignment_id;

  if v_org is null then
    raise exception 'assignment not found' using errcode = '22023';
  end if;
  if auth.uid() is not null
    and not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  update public.supervisor_worksite_assignments
  set is_active = false
  where id = p_assignment_id;
end;
$$;

revoke all on function public.admin_assign_supervisor_worksite(uuid, uuid, uuid) from public, anon;
grant execute on function public.admin_assign_supervisor_worksite(uuid, uuid, uuid) to authenticated, service_role;

revoke all on function public.admin_revoke_supervisor_worksite(uuid) from public, anon;
grant execute on function public.admin_revoke_supervisor_worksite(uuid) to authenticated, service_role;
