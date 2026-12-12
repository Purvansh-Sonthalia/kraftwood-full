-- Admin purge: mark proof references deleted for sessions before cutoff (UTC month buckets).

create or replace function public.get_proof_purge_cutoff()
returns date
language sql stable
set search_path = ''
as $$
  select (
    date_trunc('month', (timezone('utc', now()))::date) - interval '1 month'
  )::date;
$$;

create or replace function public.mark_purged_proof_images(
  p_organization_id uuid,
  p_before_date date
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_updated bigint;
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
    raise exception 'invalid cutoff date' using errcode = '22023';
  end if;

  with updated_rows as (
    update public.attendance_records r
    set
      proof_image_path = '__deleted__',
      updated_at = now()
  from public.attendance_sessions s
  where r.session_id = s.id
    and r.organization_id = s.organization_id
    and r.organization_id = p_organization_id
    and s.work_date < p_before_date
    and r.proof_image_path is not null
    and length(trim(r.proof_image_path)) > 0
    and r.proof_image_path <> '__deleted__'
    and array_length(string_to_array(r.proof_image_path, '/'), 1) = 5
  returning r.id
  )
  select count(*)::bigint into v_updated from updated_rows;

  perform private.append_audit_log(
    p_organization_id,
    v_uid,
    'purge_old_proof_images',
    'attendance_records',
    null,
    null,
    jsonb_build_object(
      'before_date', p_before_date,
      'rows_updated', v_updated
    )
  );

  return jsonb_build_object(
    'before_date', p_before_date,
    'rows_updated', v_updated
  );
end;
$$;

revoke all on function public.get_proof_purge_cutoff() from public, anon;
revoke all on function public.mark_purged_proof_images(uuid, date) from public, anon;

grant execute on function public.get_proof_purge_cutoff() to authenticated;
grant execute on function public.mark_purged_proof_images(uuid, date) to authenticated;
