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
