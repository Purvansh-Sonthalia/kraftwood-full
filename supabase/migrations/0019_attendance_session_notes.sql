alter table public.attendance_sessions
  add column notes text,
  add constraint attendance_sessions_notes_length
    check (notes is null or length(notes) <= 2000);

create or replace function public.save_attendance_session_note(
  p_worksite_id uuid,
  p_work_date date,
  p_notes text
) returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_session_id uuid;
  v_old_notes text;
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

  select s.notes into v_old_notes
  from public.attendance_sessions s
  where s.id = v_session_id and s.organization_id = v_org
  for update;

  if v_old_notes is distinct from v_notes then
    update public.attendance_sessions s
    set notes = v_notes
    where s.id = v_session_id and s.organization_id = v_org;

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

  return v_notes;
end;
$$;

revoke all on function public.save_attendance_session_note(uuid, date, text) from public, anon;
grant execute on function public.save_attendance_session_note(uuid, date, text) to authenticated;
