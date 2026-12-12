-- Org owner/admin may view attendance but only mark when assigned as supervisor on that worksite.

create or replace function private.authorize_attendance_write(p_org uuid, p_worksite_id uuid, p_work_date date)
returns void
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  if private.has_org_role(p_org, array['owner','admin']::public.organization_role[]) then
    if not exists (
      select 1
      from public.supervisor_worksite_assignments swa
      where swa.organization_id = p_org
        and swa.worksite_id = p_worksite_id
        and swa.supervisor_user_id = v_uid
        and swa.is_active
    ) then
      raise exception 'only supervisors may mark attendance' using errcode = '42501';
    end if;
  end if;

  perform private.assert_supervisor_work_date(p_org, p_worksite_id, p_work_date);
  perform private.assert_worksite_access(p_org, p_worksite_id);
end;
$$;