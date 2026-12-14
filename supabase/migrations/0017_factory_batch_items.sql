-- One transaction per selection. A stale item must not leave a partial move.
create function public.factory_batch_items(org uuid, op text, items jsonb, request uuid, destination uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  uid uuid:=auth.uid();
  prior public.factory_requests;
  payload jsonb:=jsonb_build_array('batch',op,items,destination);
  result jsonb;
  checked_count integer;
  changed_count integer;
begin
  if not coalesce(private.factory_role(org) in ('owner','admin'),false) then
    raise exception 'Access denied';
  end if;
  if request is null or op is null or op not in ('move','trash')
     or (op='move')<>(destination is not null) then
    raise exception 'Invalid batch action.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  perform set_config('factory.request',request::text,true);
  perform set_config('factory.operation',op,true);
  select * into prior from public.factory_requests
    where organization_id=org and actor_id=uid and request_id=request;
  if found then
    if prior.payload<>payload then raise exception 'Request mismatch'; end if;
    return prior.result;
  end if;
  if items is null or jsonb_typeof(items)<>'array' or jsonb_array_length(items)=0
     or (select count(distinct x.id) from jsonb_to_recordset(items) x(id uuid))<>jsonb_array_length(items)
  then raise exception 'Select distinct work items.'; end if;

  if destination is not null then
    perform 1 from public.worksites where organization_id=org and id=destination and is_active for share;
    if not found then raise exception 'Choose an active destination worksite.'; end if;
  end if;
  perform i.id from jsonb_to_recordset(items) x(id uuid,version int)
    join public.factory_work_items i on i.id=x.id and i.version=x.version
    join public.worksites w on w.id=i.worksite_id
    where i.organization_id=org and i.state='live' and w.is_active
    order by i.id for update of i for share of w;
  get diagnostics checked_count=row_count;
  if checked_count<>jsonb_array_length(items) then
    raise exception 'Some items changed or are unavailable. Refresh the list and select again.';
  end if;

  update public.factory_work_items i
    set worksite_id=coalesce(destination,i.worksite_id),
        state=case when op='trash' then 'bin' else 'live' end,
        version=i.version+1,updated_at=now(),updated_by=uid
    from jsonb_to_recordset(items) x(id uuid)
    where i.id=x.id and i.organization_id=org and i.worksite_id is distinct from destination;
  get diagnostics changed_count=row_count;
  if destination is not null then
    insert into public.factory_item_sites(organization_id,item_id,worksite_id)
    select org,x.id,destination from jsonb_to_recordset(items) x(id uuid)
    on conflict do nothing;
  end if;
  result:=jsonb_build_object('changed',changed_count);
  insert into public.factory_requests values(org,uid,request,payload,result);
  return result;
exception when others then
  if exists(select from public.organization_memberships where organization_id=org and user_id=uid) then
    perform private.factory_log(org,'Write failed',null,null,jsonb_build_object('operation','batch items'));
  end if;
  return jsonb_build_object('failure',case when sqlstate='P0001' then sqlerrm else 'Could not update the selected items. Refresh and try again.' end);
end $$;
revoke all on function public.factory_batch_items(uuid,text,jsonb,uuid,uuid) from public,anon;
grant execute on function public.factory_batch_items(uuid,text,jsonb,uuid,uuid) to authenticated;
