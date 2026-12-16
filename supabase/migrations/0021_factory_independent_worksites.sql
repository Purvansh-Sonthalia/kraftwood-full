-- Give Factory its own worksite records. Keep IDs for sites that already own Factory work.
create table if not exists public.factory_worksites (
 id uuid primary key default gen_random_uuid(),
 organization_id uuid not null references public.organizations(id) on delete restrict,
 name text not null check (length(trim(name)) between 1 and 160),
 code text not null check (length(trim(code)) between 1 and 40),
 address text,
 timezone text not null default 'Asia/Kolkata',
 is_active boolean not null default true,
 history_only boolean not null default false,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique (organization_id, code),
 unique (id, organization_id)
);
alter table public.factory_worksites add column if not exists history_only boolean not null default false;

insert into public.factory_worksites(id, organization_id, name, code, address, timezone, is_active, created_at, updated_at, history_only)
select w.id, w.organization_id, w.name, w.code, w.address, w.timezone, w.is_active, w.created_at, w.updated_at,
 not exists (select 1 from public.factory_work_items i where i.worksite_id=w.id and i.organization_id=w.organization_id)
from public.worksites w
where exists (select 1 from public.factory_work_items i where i.worksite_id=w.id and i.organization_id=w.organization_id)
   or exists (select 1 from public.factory_item_sites h where h.worksite_id=w.id and h.organization_id=w.organization_id)
on conflict (id) do nothing;

alter table public.factory_work_items drop constraint factory_work_items_worksite_id_organization_id_fkey;
alter table public.factory_work_items add constraint factory_work_items_worksite_id_organization_id_fkey
 foreign key(worksite_id,organization_id) references public.factory_worksites(id,organization_id);
alter table public.factory_item_sites drop constraint factory_item_sites_worksite_id_organization_id_fkey;
alter table public.factory_item_sites add constraint factory_item_sites_worksite_id_organization_id_fkey
 foreign key(worksite_id,organization_id) references public.factory_worksites(id,organization_id);

alter table public.factory_worksites enable row level security;
revoke all on public.factory_worksites from public, anon, authenticated;
drop trigger if exists factory_audit on public.worksites;
drop trigger if exists factory_site_guard on public.worksites;
drop trigger if exists factory_audit on public.factory_worksites;
drop trigger if exists factory_site_guard on public.factory_worksites;
drop trigger if exists factory_worksites_updated on public.factory_worksites;
create trigger factory_audit after insert or update or delete on public.factory_worksites
 for each row execute function private.factory_changes();
create trigger factory_worksites_updated before update on public.factory_worksites for each row execute function public.set_updated_at();
create trigger factory_site_guard before delete or update of is_active on public.factory_worksites
 for each row execute function private.factory_site_guard();

create or replace function private.factory_site_guard() returns trigger language plpgsql security definer set search_path='' as $$
declare target uuid;
begin
 if tg_op='DELETE' then
 if exists(select from public.factory_item_sites where worksite_id=old.id) then raise exception 'Factory history exists. Deactivate this worksite instead.'; end if;
 return old;
 end if;
 if new.is_active and not old.is_active then
 perform pg_advisory_xact_lock(hashtextextended(new.organization_id::text,0));
 for target in select id from public.factory_work_items where worksite_id=new.id and state='live' for update loop
 perform private.factory_reconcile(new.organization_id,target);
 update public.factory_work_items set version=version+1,updated_at=now(),updated_by=auth.uid() where id=target;
 end loop;
 end if;
 return new;
end $$;

create or replace function public.factory_read(org uuid, page text, target uuid default null, cursor_id bigint default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare manager boolean:=private.factory_role(org) in ('admin','owner'); result jsonb;
begin
 if manager is null or page is null or page not in ('Dashboard','Worksites','Work Items','Item','Preview','Settings','Activity','Recycle Bin')
 or (not manager and page not in ('Dashboard','Worksites','Work Items','Item','Preview')) then raise exception 'Access denied'; end if;
 if page='Preview' then
 select jsonb_build_object('file',f.id,'mime',f.mime,'item',i.id) into result
 from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id
 join public.factory_work_items i on i.id=a.item_id join public.factory_worksites w on w.id=i.worksite_id
 where a.id=target and a.organization_id=org and a.removed_at is null and a.kind='diagram' and i.state='live' and (manager or w.is_active);
 if result is null then raise exception 'Unavailable'; end if;
 elsif page='Activity' then
 select jsonb_agg(e) into result from (select * from public.factory_events where organization_id=org and (cursor_id is null or id<cursor_id) order by id desc limit 100) e;
 elsif page='Settings' then
 select jsonb_agg(jsonb_build_object('id',m.id,'name',p.full_name,'username',p.username,'enabled',coalesce(a.enabled,false)) order by p.full_name)
 into result from public.organization_memberships m join public.user_profiles p on p.id=m.user_id
 left join public.factory_supervisor_access a on a.membership_id=m.id
 where m.organization_id=org and m.role='supervisor' and m.is_active and p.is_active;
 else
 select jsonb_agg(to_jsonb(i)||jsonb_build_object('balances',(select jsonb_object_agg(q.status_id,q.units) from public.factory_item_status_quantities q where q.item_id=i.id and q.units>0),
 'files',(select jsonb_agg(jsonb_build_object('id',a.id,'name',f.name,'caption',a.caption,'mime',f.mime) order by a.created_at)
 from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id where a.item_id=i.id and a.kind='diagram' and a.removed_at is null))
 order by i.updated_at desc) into result from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
 where i.organization_id=org and (manager or w.is_active) and i.state=case when page='Recycle Bin' and manager then 'bin' else 'live' end
 and (page<>'Item' or i.id=target);
 end if;
 perform private.factory_log(org,'View '||left(page,40),target);
 if page in ('Preview','Activity') then return result; end if;
 return jsonb_build_object('manager',manager,'rows',coalesce(result,'[]'),
 'sites',(select coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('today',(now() at time zone w.timezone)::date) order by w.name),'[]')
 from public.factory_worksites w where organization_id=org and (manager or is_active)),
 'statuses',(select jsonb_agg(to_jsonb(s)||jsonb_build_object('affected',case when page='Settings' then
  (select coalesce(sum(q.units),0) from public.factory_item_status_quantities q
   join public.factory_work_items i on i.id=q.item_id join public.factory_worksites w on w.id=i.worksite_id
   where q.status_id=s.id and i.state='live' and w.is_active) end) order by position,name)
  from public.factory_statuses s where organization_id=org and replacement is null),
 'recent',case when manager and page='Dashboard' then (select jsonb_agg(e) from
 (select actor,action,occurred_at from public.factory_events where organization_id=org and action not like 'View %' order by id desc limit 5)e) end);
end $$;

create or replace function private.factory_apply(org uuid,op text,d jsonb,request uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); target uuid:=(d->>'id')::uuid; site uuid:=(d->>'site')::uuid;
 dest uuid:=(d->>'dest')::uuid; src uuid:=(d->>'src')::uuid; n int:=coalesce(nullif(d->>'quantity','')::int,1);
 def uuid; entry record; item public.factory_work_items; previous public.factory_requests; response jsonb;
begin
 if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
 perform pg_advisory_xact_lock(hashtextextended(org::text,0));
 perform set_config('factory.request',request::text,true);
 perform set_config('factory.operation',op,true);
 select * into previous from public.factory_requests where organization_id=org and actor_id=uid and request_id=request;
 if found then
 if previous.payload<>jsonb_build_array(op,d) then raise exception 'Request mismatch'; end if;
 return previous.result; end if;
 select id into strict def from public.factory_statuses where organization_id=org and is_default;
 if dest is not null and not exists(select from public.factory_statuses where id=dest and organization_id=org and replacement is null) then raise exception 'Invalid destination'; end if;
 if site is not null then
 perform 1 from public.factory_worksites where id=site and organization_id=org and is_active for share;
 if not found then raise exception 'Select an active worksite'; end if;
 end if;
 if op='archive_batch' then
 for entry in select * from jsonb_to_recordset(d->'items') as picked(id uuid,version int) order by id loop
   perform 1 from public.factory_worksites w join public.factory_work_items i on i.worksite_id=w.id
   where w.is_active and i.id=entry.id and i.organization_id=org and i.state='bin' and i.version=entry.version for share of w;
   if not found then raise exception 'Recycle bin changed. Refresh and review.'; end if;
   update public.factory_work_items set state='archive',version=version+1,updated_at=now(),updated_by=uid where id=entry.id;
 end loop;
 elsif op='site' then
 if not exists(select from pg_timezone_names where name=d->>'timezone') then raise exception 'Invalid timezone'; end if;
 if target is null then
 insert into public.factory_worksites(organization_id,name,code,address,timezone) values(org,trim(d->>'name'),trim(d->>'code'),d->>'address',d->>'timezone') returning id into target;
 else
 update public.factory_worksites set name=trim(d->>'name'),code=trim(d->>'code'),address=d->>'address',timezone=d->>'timezone',is_active=(d->>'active')::boolean
 where id=target and organization_id=org and is_active and updated_at=(d->>'updated_at')::timestamptz;
 if not found then raise exception 'Refresh worksite'; end if;
 end if;
 elsif op='reactivate' then
 update public.factory_worksites set is_active=true where id=target and organization_id=org and not is_active;
 elsif op='access' then
 insert into public.factory_supervisor_access(organization_id,membership_id,user_id,enabled)
 select org,id,user_id,(d->>'enabled')::boolean from public.organization_memberships where id=target and organization_id=org and role='supervisor' and is_active
 on conflict(membership_id) do update set enabled=excluded.enabled,changed_at=now(),changed_by=uid;
 if not found then raise exception 'Supervisor unavailable'; end if;
 elsif op='status' then
 if target is null then
 insert into public.factory_statuses(organization_id,name,colour,position,finished) values(org,trim(d->>'name'),d->>'colour',(d->>'position')::int,(d->>'finished')::boolean) returning id into target;
 else
 update public.factory_statuses set name=trim(d->>'name'),colour=d->>'colour',position=(d->>'position')::int,finished=(d->>'finished')::boolean where organization_id=org and id=target and replacement is null;
 if not found then raise exception 'Status unavailable'; end if;
 end if;
 if (d->>'default')::boolean and target<>def then
 update public.factory_statuses set is_default=false where id=def;
 update public.factory_statuses set is_default=true where id=target;
 end if;
 elsif op='retire' then
 if dest is null or dest=target then raise exception 'Choose another status'; end if;
 if (d->>'affected')::bigint<>(select coalesce(sum(q.units),0) from public.factory_item_status_quantities q
 join public.factory_work_items i on i.id=q.item_id join public.factory_worksites w on w.id=i.worksite_id
 where q.status_id=target and i.organization_id=org and i.state='live' and w.is_active) then
 raise exception 'Production changed. Refresh to review the transfer.'; end if;
 update public.factory_statuses set replacement=dest,is_default=false where id=target and organization_id=org and replacement is null;
 if not found then raise exception 'Status unavailable'; end if;
 if target=def then update public.factory_statuses set is_default=true where id=dest; end if;
 for entry in select i.id from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
 join public.factory_item_status_quantities q on q.item_id=i.id where w.is_active and i.state='live' and q.status_id=target and q.units>0 for update of i loop
 perform private.factory_reconcile(org,entry.id);
 update public.factory_work_items set version=version+1,updated_at=now(),updated_by=uid where id=entry.id;
 end loop;
 else
 if op<>'create' then
 select i.* into item from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id where i.organization_id=org and i.id=target and w.is_active
 and i.version=(d->>'version')::int and i.state=case when op in ('restore','archive') then 'bin' else 'live' end for update of i for share of w;
 if not found then raise exception 'Item unavailable or changed. Refresh and review.'; end if;
 end if;
 if op in ('create','duplicate') then
 insert into public.factory_work_items(organization_id,worksite_id,name,quantity,dimensions,notes,target_date,priority)
 values(org,site,trim(d->>'name'),n,d->>'dimensions',d->>'notes',nullif(d->>'date','')::date,coalesce(d->>'priority','Normal')) returning id into target;
 perform private.factory_adjust(org,target,def,n);
 if op='duplicate' and (d->>'copy')::boolean then
 insert into public.factory_item_attachments(organization_id,item_id,file_id,caption)
 select org,target,file_id,caption from public.factory_item_attachments where item_id=item.id and removed_at is null and kind='diagram';
 end if;
 else
 case op
 when 'edit' then
 if n>item.quantity then perform private.factory_adjust(org,target,def,n-item.quantity);
 elsif n<item.quantity then
 for entry in select * from jsonb_each_text(d->'remove') loop
 if entry.value::int<0 then raise exception 'Invalid reduction'; end if;
 perform private.factory_adjust(org,target,entry.key::uuid,-entry.value::int);
 end loop;
 end if;
 update public.factory_work_items set name=trim(d->>'name'),quantity=n,dimensions=d->>'dimensions',notes=d->>'notes',priority=d->>'priority',target_date=nullif(d->>'date','')::date where id=target;
 when 'move' then update public.factory_work_items set worksite_id=site where id=target;
 when 'progress' then
 if dest is null or n<=0 then raise exception 'Invalid status movement'; end if;
 if src is null then
 update public.factory_item_status_quantities set units=0 where item_id=target and units>0;
 n:=item.quantity;
 else
 if src=dest then raise exception 'Choose another status'; end if;
 perform private.factory_adjust(org,target,src,-n);
 end if;
 perform private.factory_adjust(org,target,dest,n);
 when 'trash' then update public.factory_work_items set state='bin' where id=target;
 when 'restore' then perform private.factory_reconcile(org,target); update public.factory_work_items set state='live' where id=target;
 when 'archive' then update public.factory_work_items set state='archive' where id=target;
 when 'remove','caption' then
 update public.factory_item_attachments set removed_at=case when op='remove' then now() end, caption=case when op='caption' then d->>'caption' else caption end
 where item_id=target and id=(d->>'attachment')::uuid and kind='diagram' and removed_at is null;
 if not found then raise exception 'Attachment unavailable'; end if;
 when 'attach' then
 if not exists(select from public.factory_events where organization_id=org and entity_id=target
 and actor_id=uid and action='Upload verified' and after_data->>'file'=d->>'file') then raise exception 'Unverified upload'; end if;
 if d->>'replaces' is not null then
 update public.factory_item_attachments set removed_at=now() where item_id=target and id=(d->>'replaces')::uuid and removed_at is null and kind='diagram';
 if not found then raise exception 'Original diagram unavailable'; end if;
 end if;
 if (select count(*) from public.factory_item_attachments where item_id=target and removed_at is null and kind='diagram')>=20 then raise exception 'Maximum 20 diagrams'; end if;
 if not exists(select from storage.objects where bucket_id='factory-private' and name=org::text||'/'||(d->>'file') and metadata->>'mimetype'=d->>'mime' and (metadata->>'size')::int=(d->>'size')::int) then raise exception 'Upload incomplete'; end if;
 insert into public.factory_files(id,organization_id,name,mime,size) values((d->>'file')::uuid,org,d->>'name',d->>'mime',(d->>'size')::int);
 insert into public.factory_item_attachments(organization_id,item_id,file_id,caption) values(org,target,(d->>'file')::uuid,d->>'caption');
 else raise exception 'Unknown operation';
 end case;
 update public.factory_work_items set version=version+1,updated_at=now(),updated_by=uid where id=target;
 end if;
 if op in ('create','duplicate','move') then insert into public.factory_item_sites(organization_id,item_id,worksite_id) values(org,target,site) on conflict do nothing; end if;
 end if;
 response:=jsonb_build_object('id',target,'version',(select version from public.factory_work_items where id=target and organization_id=org));
 insert into public.factory_requests values(org,uid,request,jsonb_build_array(op,d),response);
 return response;
end $$;

create or replace function public.factory_activity(org uuid, cursor_id bigint default null)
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
  left join public.factory_worksites w on w.organization_id=org and w.id=coalesce(
    nullif(e.after_data->>'worksite_id','')::uuid,i.worksite_id,e.entity_id)
  left join public.factory_worksites old_w on old_w.organization_id=org and old_w.id::text=e.before_data->>'worksite_id'
  left join public.factory_statuses s on s.organization_id=org and s.id::text=coalesce(e.after_data,e.before_data)->>'status_id'
  left join public.factory_statuses r on r.organization_id=org and r.id::text=e.after_data->>'replacement'
  left join public.user_profiles p on p.id::text=coalesce(e.after_data,e.before_data)->>'user_id'
  left join public.factory_files f on f.organization_id=org and f.id=coalesce(a.file_id,
    nullif(coalesce(e.after_data,e.before_data)->>'file_id','')::uuid,e.entity_id);
  perform private.factory_log(org,'View Activity',null);
  return coalesce(result,'[]'::jsonb);
end $$;

create or replace function public.factory_batch_items(org uuid, op text, items jsonb, request uuid, destination uuid default null)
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
    perform 1 from public.factory_worksites where organization_id=org and id=destination and is_active for share;
    if not found then raise exception 'Choose an active destination worksite.'; end if;
  end if;
  perform i.id from jsonb_to_recordset(items) x(id uuid,version int)
    join public.factory_work_items i on i.id=x.id and i.version=x.version
    join public.factory_worksites w on w.id=i.worksite_id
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
