-- v3 audit triggers, storage, realtime, client log.

create or replace function public.audit_master_data_change()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_org uuid;
  v_entity_id uuid;
  v_profile_user uuid;
begin
  if v_actor is null then
    return coalesce(new, old);
  end if;

  if tg_table_name = 'organizations' then
    v_org := coalesce((to_jsonb(new) ->> 'id')::uuid, (to_jsonb(old) ->> 'id')::uuid);
  elsif tg_table_name = 'user_profiles' then
    v_profile_user := coalesce((to_jsonb(new) ->> 'id')::uuid, (to_jsonb(old) ->> 'id')::uuid);
    select m.organization_id into v_org
    from public.organization_memberships m
    where m.user_id = v_actor and m.is_active
    order by case m.role when 'owner' then 1 when 'admin' then 2 else 3 end
    limit 1;
    if v_org is null then
      select m.organization_id into v_org
      from public.organization_memberships m
      where m.user_id = v_profile_user and m.is_active
      limit 1;
    end if;
  else
    v_org := coalesce(
      (to_jsonb(new) ->> 'organization_id')::uuid,
      (to_jsonb(old) ->> 'organization_id')::uuid
    );
  end if;

  if v_org is null then
    return coalesce(new, old);
  end if;

  v_entity_id := coalesce((to_jsonb(new) ->> 'id')::uuid, (to_jsonb(old) ->> 'id')::uuid);

  perform private.append_audit_log(
    v_org,
    v_actor,
    lower(tg_op) || '_' || tg_table_name,
    tg_table_name,
    v_entity_id,
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) else null end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) else null end
  );

  return coalesce(new, old);
end;
$$;

create trigger employees_audit after insert or update or delete on public.employees
  for each row execute function public.audit_master_data_change();
create trigger worksites_audit after insert or update or delete on public.worksites
  for each row execute function public.audit_master_data_change();
create trigger employee_worksite_assignments_audit after insert or update or delete on public.employee_worksite_assignments
  for each row execute function public.audit_master_data_change();
create trigger supervisor_worksite_assignments_audit after insert or update or delete on public.supervisor_worksite_assignments
  for each row execute function public.audit_master_data_change();
create trigger organization_memberships_audit after insert or update or delete on public.organization_memberships
  for each row execute function public.audit_master_data_change();
create trigger organizations_audit after insert or update or delete on public.organizations
  for each row execute function public.audit_master_data_change();
create trigger user_profiles_audit after insert or update or delete on public.user_profiles
  for each row execute function public.audit_master_data_change();

create or replace function public.log_client_action(
  p_organization_id uuid,
  p_action text,
  p_entity_type text default 'app',
  p_entity_id uuid default null,
  p_details jsonb default '{}'::jsonb
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not exists (
    select 1 from public.organization_memberships m
    where m.organization_id = p_organization_id and m.user_id = v_uid and m.is_active
  ) then
    raise exception 'organization access denied' using errcode = '42501';
  end if;
  return private.append_audit_log(
    p_organization_id,
    v_uid,
    p_action,
    p_entity_type,
    p_entity_id,
    null,
    case when p_details = '{}'::jsonb then null else p_details end
  );
end;
$$;

grant execute on function public.log_client_action(uuid, text, text, uuid, jsonb) to authenticated;

create or replace function private.proof_storage_path_readable(p_bucket text, p_name text)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  parts text[];
  v_org uuid;
  v_ws uuid;
begin
  if p_bucket is distinct from 'attendance-images' or auth.uid() is null then
    return false;
  end if;
  parts := string_to_array(p_name, '/');
  if array_length(parts, 1) = 3 and parts[2] = 'profiles' then
    begin
      v_org := parts[1]::uuid;
    exception when others then
      return false;
    end;
    return private.has_org_role(
      v_org,
      array['owner','admin','supervisor']::public.organization_role[]
    );
  end if;
  if array_length(parts, 1) is distinct from 5 then
    return false;
  end if;
  v_org := parts[1]::uuid;
  v_ws := parts[2]::uuid;
  if private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    return true;
  end if;
  return private.can_access_worksite(v_org, v_ws);
end;
$$;

create or replace function private.proof_storage_path_writable(p_bucket text, p_name text)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  parts text[];
  v_org uuid;
  v_ws uuid;
  v_date date;
begin
  if p_bucket is distinct from 'attendance-images' or auth.uid() is null then
    return false;
  end if;
  parts := string_to_array(p_name, '/');
  if array_length(parts, 1) = 3 and parts[2] = 'profiles' then
    begin
      v_org := parts[1]::uuid;
    exception when others then
      return false;
    end;
    return private.has_org_role(
      v_org,
      array['owner','admin','supervisor']::public.organization_role[]
    );
  end if;
  if array_length(parts, 1) is distinct from 5 then
    return false;
  end if;
  v_org := parts[1]::uuid;
  v_ws := parts[2]::uuid;
  v_date := parts[3]::date;

  if not (
    private.has_org_role(v_org, array['owner','admin']::public.organization_role[])
    or private.can_access_worksite(v_org, v_ws)
  ) then
    return false;
  end if;

  if private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    return true;
  end if;

  begin
    perform private.assert_supervisor_work_date(v_org, v_ws, v_date);
    return true;
  exception
    when others then
      return false;
  end;
end;
$$;

grant execute on function private.proof_storage_path_readable(text, text) to authenticated;
grant execute on function private.proof_storage_path_writable(text, text) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'attendance-images',
  'attendance-images',
  false,
  2097152,
  array['image/jpeg', 'image/jpg']::text[]
)
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists attendance_images_select on storage.objects;
drop policy if exists attendance_images_insert on storage.objects;
drop policy if exists attendance_images_update on storage.objects;
drop policy if exists attendance_images_delete on storage.objects;

create policy attendance_images_select on storage.objects
for select to authenticated
using (private.proof_storage_path_readable(bucket_id, name));

create policy attendance_images_insert on storage.objects
for insert to authenticated
with check (private.proof_storage_path_writable(bucket_id, name));

create policy attendance_images_update on storage.objects
for update to authenticated
using (private.proof_storage_path_writable(bucket_id, name))
with check (private.proof_storage_path_writable(bucket_id, name));

create policy attendance_images_delete on storage.objects
for delete to authenticated
using (private.proof_storage_path_writable(bucket_id, name));

do $$
begin
  alter publication supabase_realtime add table public.attendance_sessions;
exception
  when duplicate_object then null;
end $$;

do $$
begin
  alter publication supabase_realtime add table public.attendance_records;
exception
  when duplicate_object then null;
end $$;
