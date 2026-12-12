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
