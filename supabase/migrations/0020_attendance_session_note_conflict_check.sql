drop function if exists public.save_attendance_session_note(uuid, date, text);

create function public.save_attendance_session_note(
  p_worksite_id uuid,
  p_work_date date,
  p_notes text,
  p_expected_updated_at timestamptz
) returns table (
  notes text,
  updated_at timestamptz
)
language plpgsql security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_old_notes text;
  v_updated_at timestamptz;
  v_notes text := nullif(trim(p_notes), '');
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if v_notes is not null and length(v_notes) > 2000 then
    raise exception 'session note exceeds maximum length' using errcode = '22023';
  end if;

  select w.organization_id into v_org
  from public.worksites w
  where w.id = p_worksite_id and w.is_active;

  if v_org is null then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  perform private.authorize_attendance_write(v_org, p_worksite_id, p_work_date);
  v_session_id := public.ensure_attendance_session(v_org, p_worksite_id, p_work_date, v_uid);

  select s.notes, s.updated_at into v_old_notes, v_updated_at
  from public.attendance_sessions s
  where s.id = v_session_id and s.organization_id = v_org
  for update;

  if (
    p_expected_updated_at is not null
    and v_updated_at is distinct from p_expected_updated_at
  ) or (
    p_expected_updated_at is null
    and v_old_notes is not null
  ) then
    raise exception 'session note changed since it was loaded; load the latest note before saving'
      using errcode = '40001';
  end if;

  if v_old_notes is distinct from v_notes then
    update public.attendance_sessions s
    set notes = v_notes
    where s.id = v_session_id and s.organization_id = v_org
    returning s.updated_at into v_updated_at;

    perform private.append_audit_log(
      v_org,
      v_uid,
      'save_attendance_session_note',
      'attendance_sessions',
      v_session_id,
      jsonb_build_object('notes', v_old_notes),
      jsonb_build_object('notes', v_notes)
    );
  end if;

  return query select v_notes, v_updated_at;
end;
$$;

revoke all on function public.save_attendance_session_note(uuid, date, text, timestamptz) from public, anon;
grant execute on function public.save_attendance_session_note(uuid, date, text, timestamptz) to authenticated;
