-- Refresh employee reference photo from latest attendance proof (supervisor + admin).

create or replace function private.authorize_employee_profile_refresh(p_org uuid, p_employee_id uuid)
returns void
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  if not exists (
    select 1
    from public.employees e
    where e.id = p_employee_id and e.organization_id = p_org
  ) then
    raise exception 'employee not found' using errcode = 'P0001';
  end if;

  if private.has_org_role(p_org, array['owner','admin']::public.organization_role[]) then
    return;
  end if;

  if exists (
    select 1
    from public.employee_worksite_assignments a
    where a.employee_id = p_employee_id
      and a.organization_id = p_org
      and current_date >= a.effective_from
      and (a.effective_to is null or current_date <= a.effective_to)
      and private.can_access_worksite(a.organization_id, a.worksite_id)
  ) then
    return;
  end if;

  raise exception 'permission denied' using errcode = '42501';
end;
$$;

create or replace function private.resolve_employee_profile_proof_source(
  p_org uuid,
  p_employee_id uuid,
  p_also_consider text default null
) returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_best_path text;
  v_best_at timestamptz;
  v_alt text;
  v_alt_at timestamptz;
begin
  select trim(ar.proof_image_path),
         coalesce(ar.proof_captured_at, ar.updated_at)
  into v_best_path, v_best_at
  from public.attendance_records ar
  join public.attendance_sessions s
    on s.id = ar.session_id and s.organization_id = ar.organization_id
  where ar.employee_id = p_employee_id
    and ar.organization_id = p_org
    and ar.proof_image_path is not null
    and length(trim(ar.proof_image_path)) > 0
    and trim(ar.proof_image_path) <> '__deleted__'
  order by coalesce(ar.proof_captured_at, ar.updated_at) desc nulls last
  limit 1;

  v_alt := nullif(trim(coalesce(p_also_consider, '')), '');
  if v_alt is not null and v_alt <> '__deleted__' then
    select coalesce(ar.proof_captured_at, ar.updated_at)
    into v_alt_at
    from public.attendance_records ar
    where ar.employee_id = p_employee_id
      and ar.organization_id = p_org
      and trim(ar.proof_image_path) = v_alt
    order by ar.updated_at desc
    limit 1;

    if v_alt_at is null then
      v_alt_at := now();
    end if;

    if v_best_path is null or v_alt_at >= coalesce(v_best_at, '-infinity'::timestamptz) then
      return v_alt;
    end if;
  end if;

  return v_best_path;
end;
$$;

create or replace function public.resolve_employee_profile_proof_source(
  p_employee_id uuid,
  p_also_consider_proof text default null
) returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_source text;
begin
  select e.organization_id into v_org
  from public.employees e
  where e.id = p_employee_id;

  if v_org is null then
    raise exception 'employee not found' using errcode = 'P0001';
  end if;

  perform private.authorize_employee_profile_refresh(v_org, p_employee_id);
  v_source := private.resolve_employee_profile_proof_source(
    v_org,
    p_employee_id,
    p_also_consider_proof
  );

  return v_source;
end;
$$;

create or replace function public.apply_employee_profile_photo(
  p_employee_id uuid,
  p_source_proof_path text
) returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_uid uuid := auth.uid();
  v_expected text;
  v_profile text;
  v_before_path text;
  v_after jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select e.organization_id, e.profile_photo_path
  into v_org, v_before_path
  from public.employees e
  where e.id = p_employee_id;

  if v_org is null then
    raise exception 'employee not found' using errcode = 'P0001';
  end if;

  perform private.authorize_employee_profile_refresh(v_org, p_employee_id);

  v_expected := private.resolve_employee_profile_proof_source(v_org, p_employee_id, p_source_proof_path);
  if v_expected is null or length(trim(v_expected)) = 0 then
    raise exception 'no attendance proof photo found for this employee' using errcode = 'P0001';
  end if;

  if trim(v_expected) is distinct from trim(p_source_proof_path) then
    raise exception 'proof source does not match latest attendance photo' using errcode = 'P0001';
  end if;

  v_profile := v_org::text || '/profiles/' || p_employee_id::text || '.jpg';

  update public.employees e
  set
    profile_photo_path = v_profile,
    profile_photo_captured_at = now(),
    updated_at = now()
  where e.id = p_employee_id
    and e.organization_id = v_org;

  v_after := jsonb_build_object(
    'profile_photo_path', v_profile,
    'profile_photo_captured_at', now(),
    'source_proof_image_path', trim(p_source_proof_path)
  );

  perform private.append_audit_log(
    v_org,
    v_uid,
    'refresh_employee_profile_photo',
    'employees',
    p_employee_id,
    jsonb_build_object('profile_photo_path', v_before_path),
    v_after
  );

  return v_profile;
end;
$$;

revoke all on function public.resolve_employee_profile_proof_source(uuid, text) from public, anon;
revoke all on function public.apply_employee_profile_photo(uuid, text) from public, anon;

grant execute on function public.resolve_employee_profile_proof_source(uuid, text) to authenticated;
grant execute on function public.apply_employee_profile_photo(uuid, text) to authenticated;