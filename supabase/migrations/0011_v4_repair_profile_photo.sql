-- Allow backfill of employee profile photo after bucket-only purge (path set, object missing).

drop function if exists public.save_attendance_item(
  uuid,
  date,
  uuid,
  numeric,
  text,
  text,
  text,
  bigint,
  timestamptz
);

create or replace function public.save_attendance_item(
  p_worksite_id uuid,
  p_work_date date,
  p_employee_id uuid,
  p_units numeric,
  p_remarks text default null,
  p_proof_image_path text default null,
  p_idempotency_key text default null,
  p_expected_row_version bigint default null,
  p_expected_updated_at timestamptz default null,
  p_repair_profile_photo boolean default false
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
  elsif p_proof_image_path is not null and length(trim(p_proof_image_path)) > 0 then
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
    if coalesce((v_old ->> 'units')::numeric, 0) > 0
       and nullif(trim(coalesce(v_old ->> 'proof_image_path', '')), '') is not null then
      raise exception 'completed attendance records cannot be changed' using errcode = '42501';
    end if;
  end if;

  if v_old is null then
    insert into public.attendance_records (
      organization_id, session_id, employee_id, units, source, remarks, marked_by,
      proof_image_path, proof_captured_at
    ) values (
      v_org, v_session_id, p_employee_id, p_units, 'manual', p_remarks, v_uid,
      v_proof,
      case when v_proof is not null then now() else null end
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
        when v_proof is not null then coalesce(r.proof_captured_at, now())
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

  if v_proof is not null and length(v_proof) > 0 and p_units > 0 then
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
        or coalesce(p_repair_profile_photo, false)
      );
  end if;

  return v_attendance_id;
end;
$$;