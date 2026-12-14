-- A single manager save is atomic, including each supervisor's audit event.
create function public.factory_save_access(org uuid, changes jsonb, request uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  prior public.factory_requests;
  change record;
  current_enabled boolean;
  result jsonb;
begin
  if not coalesce(private.factory_role(org) in ('admin','owner'),false) then
    raise exception 'Access denied';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  perform set_config('factory.request',request::text,true);
  perform set_config('factory.operation','access',true);
  select * into prior from public.factory_requests
    where organization_id=org and actor_id=auth.uid() and request_id=request;
  if found then
    if prior.payload<>jsonb_build_array('access_batch',changes) then raise exception 'Request mismatch'; end if;
    return prior.result;
  end if;
  if changes is null or jsonb_typeof(changes)<>'array' or jsonb_array_length(changes)=0
    or (select count(distinct entry->>'id') from jsonb_array_elements(changes) entry)<>jsonb_array_length(changes)
  then raise exception 'Choose supervisors to update.'; end if;
  for change in select * from jsonb_to_recordset(changes) as x(id uuid, enabled boolean, expected boolean) order by id loop
    select coalesce(a.enabled,false) into current_enabled
    from public.organization_memberships m join public.user_profiles p on p.id=m.user_id
    left join public.factory_supervisor_access a on a.membership_id=m.id
    where m.id=change.id and m.organization_id=org and m.role='supervisor' and m.is_active and p.is_active
    for update of m;
    if not found or current_enabled is distinct from change.expected or change.enabled is null then
      raise exception 'Access changed since you opened this page. Refresh and review before saving.';
    end if;
    if current_enabled<>change.enabled then
      insert into public.factory_supervisor_access(organization_id,membership_id,user_id,enabled)
      select org,m.id,m.user_id,change.enabled from public.organization_memberships m where m.id=change.id
      on conflict(membership_id) do update set enabled=excluded.enabled,changed_at=now(),changed_by=auth.uid();
    end if;
  end loop;
  result:=jsonb_build_object('saved',jsonb_array_length(changes));
  insert into public.factory_requests values(org,auth.uid(),request,jsonb_build_array('access_batch',changes),result);
  return result;
exception when others then
  if exists(select from public.organization_memberships where organization_id=org and user_id=auth.uid()) then
    perform private.factory_log(org,'Write failed',null,null,jsonb_build_object('operation','access'));
  end if;
  return jsonb_build_object('failure',case when sqlstate='P0001' then sqlerrm else 'Unable to save access. Refresh and review.' end);
end $$;

-- Resolve human-readable labels even for items in the bin and retired statuses.
create function public.factory_activity(org uuid, cursor_id bigint default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if not coalesce(private.factory_role(org) in ('admin','owner'),false) then raise exception 'Access denied'; end if;
  with page as (
    select * from public.factory_events where organization_id=org and (cursor_id is null or id<cursor_id)
    order by id desc limit 100
  )
  select jsonb_agg(to_jsonb(e)||jsonb_build_object(
    'item',i.name,'site',w.name,'old_site',old_w.name,'status',s.name,'person',p.full_name,
    'file',f.name,'replacement',r.name) order by e.id desc) into result
  from page e
  left join public.factory_item_attachments a on a.organization_id=org and a.id=e.entity_id
  left join public.factory_work_items i on i.organization_id=org and i.id=coalesce(a.item_id,e.entity_id)
  left join public.worksites w on w.organization_id=org and w.id=coalesce(
    nullif(e.after_data->>'worksite_id','')::uuid,i.worksite_id,e.entity_id)
  left join public.worksites old_w on old_w.organization_id=org and old_w.id::text=e.before_data->>'worksite_id'
  left join public.factory_statuses s on s.organization_id=org and s.id::text=coalesce(e.after_data,e.before_data)->>'status_id'
  left join public.factory_statuses r on r.organization_id=org and r.id::text=e.after_data->>'replacement'
  left join public.user_profiles p on p.id::text=coalesce(e.after_data,e.before_data)->>'user_id'
  left join public.factory_files f on f.organization_id=org and f.id=coalesce(a.file_id,
    nullif(coalesce(e.after_data,e.before_data)->>'file_id','')::uuid,e.entity_id);
  perform private.factory_log(org,'View Activity',null);
  return coalesce(result,'[]'::jsonb);
end $$;
revoke all on function public.factory_save_access(uuid,jsonb,uuid), public.factory_activity(uuid,bigint) from public,anon;
grant execute on function public.factory_save_access(uuid,jsonb,uuid), public.factory_activity(uuid,bigint) to authenticated;
