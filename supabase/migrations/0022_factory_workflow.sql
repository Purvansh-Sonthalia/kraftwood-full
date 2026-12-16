-- Factory workflow permissions, completion, priorities and production history.
alter table public.factory_worksites
  add column if not exists history_only boolean not null default false,
  add column completed_at timestamptz,
  add column completed_by uuid;
alter table public.factory_worksites drop constraint factory_worksites_organization_id_code_key;
create unique index factory_operational_site_codes
  on public.factory_worksites(organization_id,code) where not history_only;

create table public.factory_priorities (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  name text not null check (length(trim(name)) between 1 and 80),
  colour text not null check (colour ~ '^#[0-9a-fA-F]{6}$'),
  position int not null,
  is_default boolean not null default false,
  retired boolean not null default false,
  unique (id,organization_id),
  check (not (retired and is_default))
);
create unique index factory_priority_names
  on public.factory_priorities(organization_id,lower(trim(name))) where not retired;
create unique index factory_priority_default
  on public.factory_priorities(organization_id) where is_default;
alter table public.factory_priorities enable row level security;
revoke all on public.factory_priorities from public,anon,authenticated;

create function private.factory_seed_priorities(org uuid) returns void
language sql set search_path='' as $$
  insert into public.factory_priorities(organization_id,name,colour,position,is_default)
  values (org,'Normal','#71717a',1,true),(org,'High','#b45309',2,false),(org,'Urgent','#dc2626',3,false);
$$;
revoke all on function private.factory_seed_priorities(uuid) from public,anon,authenticated;
select private.factory_seed_priorities(id) from public.organizations;
create or replace function private.factory_seed_new() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform private.factory_seed(new.id);
  perform private.factory_seed_priorities(new.id);
  return null;
end $$;

alter table public.factory_work_items drop constraint factory_work_items_priority_check;
alter table public.factory_work_items add column priority_id uuid;
alter table public.factory_work_items disable trigger factory_audit;
update public.factory_work_items i set priority_id=p.id
from public.factory_priorities p where p.organization_id=i.organization_id and p.name=i.priority;
-- Flush the deferred item validation before altering the item table again.
set constraints all immediate;
alter table public.factory_work_items
  alter column priority_id set not null,
  add foreign key(priority_id,organization_id) references public.factory_priorities(id,organization_id);
alter table public.factory_work_items enable trigger factory_audit;
set constraints all deferred;
create index factory_items_priority on public.factory_work_items(organization_id,priority_id);
create trigger factory_audit after insert or update or delete on public.factory_priorities
  for each row execute function private.factory_changes();

create function private.factory_can_work(org uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select private.factory_role(org) is not null;
$$;

create function private.factory_stage_balances(org uuid, target uuid) returns jsonb
language sql stable set search_path='' as $$
  select coalesce(jsonb_object_agg(s.id,jsonb_build_object('name',s.name,'units',q.units)),'{}')
  from public.factory_item_status_quantities q
  join public.factory_statuses s on s.id=q.status_id and s.organization_id=q.organization_id
  where q.organization_id=org and q.item_id=target and q.units>0;
$$;

create function private.factory_log_stages(org uuid,target uuid,prior jsonb,reason text,remarks text default null)
returns void language plpgsql set search_path='' as $$
declare current_balances jsonb:=private.factory_stage_balances(org,target);
begin
  if prior is distinct from current_balances then
    perform private.factory_log(org,'Status history',target,prior,
      jsonb_build_object('balances',current_balances,'reason',reason,'remarks',remarks));
  end if;
end $$;
revoke all on function private.factory_can_work(uuid),private.factory_stage_balances(uuid,uuid),
  private.factory_log_stages(uuid,uuid,jsonb,text,text) from public,anon,authenticated;
create index factory_status_history on public.factory_events(organization_id,entity_id,id desc)
where action='Status history';

create function private.factory_site_ready(org uuid,target uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(select from public.factory_work_items i
    where i.organization_id=org and i.worksite_id=target and i.state='live')
  and not exists (
    select from public.factory_work_items i
    where i.organization_id=org and i.worksite_id=target and i.state='live'
      and i.quantity <> coalesce((
        select sum(q.units) from public.factory_item_status_quantities q
        join public.factory_statuses s on s.id=q.status_id and s.organization_id=q.organization_id
        where q.item_id=i.id and q.organization_id=org and s.finished and s.replacement is null
      ),0)
  );
$$;

create function private.factory_order(org uuid,kind text,expected jsonb,desired jsonb)
returns void language plpgsql set search_path='' as $$
declare current_order jsonb;
begin
  if kind='statuses' then
    select jsonb_agg(id order by position,name,id) into current_order
    from public.factory_statuses where organization_id=org and replacement is null;
  else
    select jsonb_agg(id order by position,name,id) into current_order
    from public.factory_priorities where organization_id=org and not retired;
  end if;
  if expected is distinct from current_order then raise exception 'Order changed. Refresh and reorder again.'; end if;
  if jsonb_typeof(desired) is distinct from 'array' or desired is null
    or jsonb_array_length(desired)<>jsonb_array_length(current_order)
    or not (desired @> current_order and current_order @> desired)
  then raise exception 'Reorder the active list.'; end if;
  if kind='statuses' then
    update public.factory_statuses s set position=x.position::int
    from jsonb_array_elements_text(desired) with ordinality x(id,position)
    where s.organization_id=org and s.id=x.id::uuid and s.position<>x.position;
  else
    update public.factory_priorities p set position=x.position::int
    from jsonb_array_elements_text(desired) with ordinality x(id,position)
    where p.organization_id=org and p.id=x.id::uuid and p.position<>x.position;
  end if;
end $$;

create function private.factory_priority_change(org uuid,op text,target uuid,d jsonb)
returns uuid language plpgsql set search_path='' as $$
declare
  destination uuid;
  was_default boolean;
  item_count int;
  uid uuid:=auth.uid();
begin
  if op='priority' then
    if target is null then
      insert into public.factory_priorities(organization_id,name,colour,position)
      values(org,trim(d->>'name'),d->>'colour',
        (select coalesce(max(p.position),0)+1 from public.factory_priorities p where p.organization_id=org))
      returning id into target;
    else
      update public.factory_priorities set name=trim(d->>'name'),colour=d->>'colour'
      where id=target and organization_id=org and not retired;
      if not found then raise exception 'Priority unavailable.'; end if;
      -- Keep the text field readable by app versions deployed before priority IDs.
      update public.factory_work_items i set priority=trim(d->>'name')
      where i.organization_id=org and i.priority_id=target and i.priority<>trim(d->>'name');
    end if;
    if coalesce((d->>'default')::boolean,false) then
      update public.factory_priorities set is_default=false where organization_id=org and is_default and id<>target;
      update public.factory_priorities set is_default=true where id=target and not is_default;
    end if;
  else
    destination:=(d->>'replacement')::uuid;
    select is_default into was_default from public.factory_priorities
    where organization_id=org and id=target and not retired;
    if not found then raise exception 'Priority unavailable.'; end if;
    if destination is null or target=destination or not exists(
      select from public.factory_priorities where organization_id=org and id=destination and not retired)
    then raise exception 'Choose an active replacement priority.'; end if;
    select count(*) into item_count from public.factory_work_items
    where organization_id=org and priority_id=target;
    if (d->>'affected')::int is distinct from item_count then raise exception 'Priority usage changed. Refresh and review.'; end if;
    update public.factory_priorities set retired=true,is_default=false where id=target;
    if was_default then update public.factory_priorities set is_default=true where id=destination; end if;
    update public.factory_work_items i set priority_id=destination,priority=p.name,
      version=i.version+1,updated_at=now(),updated_by=uid
    from public.factory_priorities p
    where p.id=destination and i.organization_id=org and i.priority_id=target;
  end if;
  return target;
end $$;
revoke all on function private.factory_site_ready(uuid,uuid),private.factory_order(uuid,text,jsonb,jsonb),
  private.factory_priority_change(uuid,text,uuid,jsonb) from public,anon,authenticated;

create or replace function private.factory_reconcile(org uuid,target uuid) returns void language plpgsql set search_path='' as $$
declare r record; prior jsonb:=private.factory_stage_balances(org,target);
begin
 loop
 select q.status_id,q.units,s.replacement into r from public.factory_item_status_quantities q join public.factory_statuses s on s.id=q.status_id
 where q.item_id=target and q.units>0 and s.replacement is not null limit 1;
 exit when not found;
 perform private.factory_adjust(org,target,r.status_id,-r.units);
 perform private.factory_adjust(org,target,r.replacement,r.units);
 end loop;
 perform private.factory_log_stages(org,target,prior,'Retired status reconciled');
end $$;

create or replace function private.factory_apply(org uuid,op text,d jsonb,request uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); target uuid:=(d->>'id')::uuid; site uuid:=(d->>'site')::uuid;
 dest uuid:=(d->>'dest')::uuid; src uuid:=(d->>'src')::uuid; n int:=coalesce(nullif(d->>'quantity','')::int,1);
 def uuid; entry record; item public.factory_work_items; previous public.factory_requests; response jsonb;
 acting_role text; stage_before jsonb; priority_key uuid; priority_name text; reopen_sites uuid[]; reopen_names text;
begin
 if not private.factory_can_work(org) then raise exception 'Access denied'; end if;
 if request is null then raise exception 'Request ID required.'; end if;
 perform pg_advisory_xact_lock(hashtextextended(org::text,0));
 acting_role:=private.factory_role(org);
 if acting_role is null or op is null or (acting_role='supervisor' and op not in
   ('site','reactivate','complete','reopen','create','edit','move','progress','trash','remove','caption','attach'))
 then raise exception 'Access denied'; end if;
 perform set_config('factory.request',request::text,true);
 perform set_config('factory.operation',op,true);
 select * into previous from public.factory_requests where organization_id=org and actor_id=uid and request_id=request;
 if found then
 if previous.payload<>jsonb_build_array(op,d) then raise exception 'Request mismatch'; end if;
 return previous.result; end if;
 select id into strict def from public.factory_statuses where organization_id=org and is_default;
 if dest is not null and not exists(select from public.factory_statuses where id=dest and organization_id=org and replacement is null) then raise exception 'Invalid destination'; end if;
 if op in ('create','duplicate','move') and site is null then raise exception 'Select a worksite.'; end if;
 if site is not null then
 perform 1 from public.factory_worksites where id=site and organization_id=org and is_active and not history_only and completed_at is null for share;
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
 where id=target and organization_id=org and is_active and not history_only and completed_at is null and updated_at=(d->>'updated_at')::timestamptz;
 if not found then raise exception 'Refresh worksite'; end if;
 end if;
 elsif op='reactivate' then
 update public.factory_worksites set is_active=true where id=target and organization_id=org and not history_only and not is_active;
 if not found then raise exception 'Worksite unavailable.'; end if;
 elsif op in ('complete','reopen') then
 if op='complete' and not private.factory_site_ready(org,target) then
   raise exception 'Complete all work items before marking this worksite complete.';
 end if;
 update public.factory_worksites
 set completed_at=case when op='complete' then now() end,
     completed_by=case when op='complete' then uid end
 where organization_id=org and id=target and not history_only and is_active
   and (completed_at is null)=(op='complete') and updated_at=(d->>'updated_at')::timestamptz;
 if not found then raise exception 'Worksite changed. Refresh and review.'; end if;
 elsif op in ('order_statuses','order_priorities') then
 perform private.factory_order(org,substring(op from 7),d->'expected',d->'order');
 elsif op in ('priority','retire_priority') then
 target:=private.factory_priority_change(org,op,target,d);
 elsif op='access' then
 insert into public.factory_supervisor_access(organization_id,membership_id,user_id,enabled)
 select org,id,user_id,(d->>'enabled')::boolean from public.organization_memberships where id=target and organization_id=org and role='supervisor' and is_active
 on conflict(membership_id) do update set enabled=excluded.enabled,changed_at=now(),changed_by=uid;
 if not found then raise exception 'Supervisor unavailable'; end if;
 elsif op='status' then
 if target is null then
 insert into public.factory_statuses(organization_id,name,colour,position,finished) values(org,trim(d->>'name'),d->>'colour',(select coalesce(max(position),0)+1 from public.factory_statuses where organization_id=org),(d->>'finished')::boolean) returning id into target;
 else
 update public.factory_statuses set name=trim(d->>'name'),colour=d->>'colour',finished=(d->>'finished')::boolean where organization_id=org and id=target and replacement is null;
 if not found then raise exception 'Status unavailable'; end if;
 end if;
 if (d->>'default')::boolean and target<>def then
 update public.factory_statuses set is_default=false where id=def;
 update public.factory_statuses set is_default=true where id=target;
 end if;
 elsif op='retire' then
 if dest is null or dest=target then raise exception 'Choose another status'; end if;
 if (d->>'affected')::bigint is distinct from (select coalesce(sum(q.units),0) from public.factory_item_status_quantities q
 join public.factory_work_items i on i.id=q.item_id join public.factory_worksites w on w.id=i.worksite_id
 where q.status_id=target and i.organization_id=org and i.state='live' and w.is_active) then
 raise exception 'Production changed. Refresh to review the transfer.'; end if;
 update public.factory_statuses set replacement=dest,is_default=false where id=target and organization_id=org and replacement is null;
 if not found then raise exception 'Status unavailable'; end if;
 if target=def then update public.factory_statuses set is_default=true where id=dest; end if;
 for entry in select i.id from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
 join public.factory_item_status_quantities q on q.item_id=i.id where i.organization_id=org and w.is_active and i.state='live' and q.status_id=target and q.units>0 for update of i loop
 perform private.factory_reconcile(org,entry.id);
 update public.factory_work_items set version=version+1,updated_at=now(),updated_by=uid where id=entry.id;
 end loop;
 else
 if op<>'create' then
 select i.* into item from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id where i.organization_id=org and i.id=target and w.is_active and not w.history_only and (w.completed_at is null or op='archive')
 and i.version=(d->>'version')::int and i.state=case when op in ('restore','archive') then 'bin' else 'live' end for update of i for share of w;
 if not found then raise exception 'Item unavailable or changed. Refresh and review.'; end if;
 end if;
 if op in ('create','duplicate','edit') then
 select p.id,p.name into priority_key,priority_name from public.factory_priorities p
 where p.organization_id=org and not p.retired and case
   when nullif(d->>'priority_id','') is not null then p.id=(d->>'priority_id')::uuid
   when nullif(d->>'priority','') is not null then lower(p.name)=lower(d->>'priority')
   when op='edit' then p.id=item.priority_id
   else p.is_default end;
 if not found then raise exception 'Choose an active priority.'; end if;
 end if;
 if op in ('progress','edit') then stage_before:=private.factory_stage_balances(org,target); end if;
 if op in ('create','duplicate') then
 insert into public.factory_work_items(organization_id,worksite_id,name,quantity,dimensions,notes,target_date,priority,priority_id)
 values(org,site,trim(d->>'name'),n,d->>'dimensions',d->>'notes',nullif(d->>'date','')::date,priority_name,priority_key) returning id into target;
 stage_before:='{}';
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
 update public.factory_work_items set name=trim(d->>'name'),quantity=n,dimensions=d->>'dimensions',notes=d->>'notes',priority=priority_name,priority_id=priority_key,target_date=nullif(d->>'date','')::date where id=target;
 when 'move' then update public.factory_work_items set worksite_id=site where id=target;
 when 'progress' then
 if dest is null or n<=0 then raise exception 'Invalid status movement'; end if;
 if length(d->>'remarks')>1000 then raise exception 'Remarks must be 1000 characters or fewer.'; end if;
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
 if stage_before is not null then
   perform private.factory_log_stages(org,target,stage_before,
     case op when 'progress' then 'Status updated' when 'edit' then 'Quantity adjusted' else 'Initial allocation' end,
     case when op='progress' then nullif(trim(d->>'remarks'),'') end);
 end if;
 if op in ('create','duplicate','move') then insert into public.factory_item_sites(organization_id,item_id,worksite_id) values(org,target,site) on conflict do nothing; end if;
 end if;
 if op in ('status','retire') then
   select array_agg(w.id order by w.id),string_agg(w.name,', ' order by w.id) into reopen_sites,reopen_names
   from public.factory_worksites w
   where w.organization_id=org and w.completed_at is not null and not private.factory_site_ready(org,w.id);
   if reopen_sites is not null then
     if d->>'confirm_reopen' is distinct from reopen_sites::text then
       raise exception 'Reopen worksites|%|%',reopen_sites::text,reopen_names;
     end if;
     update public.factory_worksites set completed_at=null,completed_by=null
     where organization_id=org and id=any(reopen_sites);
   end if;
 end if;
 response:=jsonb_build_object('id',target,'version',(select version from public.factory_work_items where id=target and organization_id=org));
 insert into public.factory_requests values(org,uid,request,jsonb_build_array(op,d),response);
 return response;
end $$;

create function private.factory_attachment(org uuid,target uuid) returns jsonb
language plpgsql set search_path='' as $$
declare result jsonb;
begin
  if not private.factory_can_work(org) then raise exception 'Access denied'; end if;
  select jsonb_build_object('file',f.id,'mime',f.mime,'item',i.id,'name',f.name) into result
  from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id
  join public.factory_work_items i on i.id=a.item_id
  join public.factory_worksites w on w.id=i.worksite_id
  where a.id=target and a.organization_id=org and a.removed_at is null and a.kind='diagram'
    and i.state='live' and not w.history_only;
  if result is null then raise exception 'Diagram unavailable.'; end if;
  return result;
end $$;
revoke all on function private.factory_attachment(uuid,uuid) from public,anon,authenticated;

create or replace function public.factory_read(org uuid, page text, target uuid default null, cursor_id bigint default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare manager boolean:=private.factory_role(org) in ('admin','owner'); result jsonb;
begin
 if manager is null or page is null or page not in ('Dashboard','Dashboard Summary','Worksites','Site Directory','Work Items','Work context','Item','Preview','Settings','Configuration','Access roster','Activity','Recycle Bin')
 or (not manager and page not in ('Dashboard','Dashboard Summary','Worksites','Site Directory','Work Items','Work context','Item','Preview')) then raise exception 'Access denied'; end if;
 if page='Preview' then
 result:=private.factory_attachment(org,target);
 elsif page='Activity' then
 select jsonb_agg(e) into result from (select * from public.factory_events where organization_id=org and (cursor_id is null or id<cursor_id) order by id desc limit 100) e;
 elsif page in ('Settings','Access roster') then
 select jsonb_agg(jsonb_build_object('id',m.id,'name',p.full_name,'username',p.username,'enabled',coalesce(a.enabled,false)) order by p.full_name)
 into result from public.organization_memberships m join public.user_profiles p on p.id=m.user_id
 left join public.factory_supervisor_access a on a.membership_id=m.id
 where m.organization_id=org and m.role='supervisor' and m.is_active and p.is_active;
 elsif page not in ('Dashboard Summary','Configuration','Site Directory','Work context') then
 select jsonb_agg(to_jsonb(i)||jsonb_build_object('balances',(select jsonb_object_agg(q.status_id,q.units) from public.factory_item_status_quantities q where q.item_id=i.id and q.units>0),
 'files',(select jsonb_agg(jsonb_build_object('id',a.id,'name',f.name,'caption',a.caption,'mime',f.mime) order by a.created_at)
 from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id where a.item_id=i.id and a.kind='diagram' and a.removed_at is null))
 order by i.updated_at desc) into result from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
 where i.organization_id=org and not w.history_only and (manager or page not in ('Dashboard','Worksites') or w.is_active) and i.state=case when page='Recycle Bin' and manager then 'bin' else 'live' end
 and (page<>'Item' or i.id=target) and (page<>'Work Items' or target is null or i.worksite_id=target);
 end if;
 perform private.factory_log(org,'View '||left(page,40),target);
 if page in ('Preview','Activity') then return result; end if;
 return jsonb_build_object('manager',manager,'rows',coalesce(result,'[]'),
 'sites',(select coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('today',(now() at time zone w.timezone)::date,
   'ready',case when page in ('Work Items','Work context') and w.id=target then private.factory_site_ready(org,w.id) end)
   order by w.name),'[]')
 from public.factory_worksites w where organization_id=org and not history_only
   and (manager or page not in ('Dashboard','Worksites') or w.is_active)),
 'statuses',(select jsonb_agg(to_jsonb(s)||jsonb_build_object('affected',case when page in ('Settings','Configuration') then
  (select coalesce(sum(q.units),0) from public.factory_item_status_quantities q
   join public.factory_work_items i on i.id=q.item_id join public.factory_worksites w on w.id=i.worksite_id
   where q.status_id=s.id and i.state='live' and w.is_active) end) order by position,name,id)
  from public.factory_statuses s where organization_id=org and replacement is null),
 'priorities',(select coalesce(jsonb_agg(to_jsonb(p)||jsonb_build_object('affected',
   case when page='Configuration' then (select count(*) from public.factory_work_items i where i.priority_id=p.id) end)
   order by p.position,p.name,p.id),'[]') from public.factory_priorities p where p.organization_id=org and not p.retired),
 'recent',null,
 'summary',case when page in ('Dashboard Summary','Site Directory') then (
   with totals as (
     select i.worksite_id,count(*) as items,sum(i.quantity) as units
     from public.factory_work_items i where i.organization_id=org and i.state='live' group by i.worksite_id
   ), stage_totals as (
     select i.worksite_id,q.status_id,sum(q.units) as units
     from public.factory_work_items i join public.factory_item_status_quantities q on q.item_id=i.id
     where i.organization_id=org and i.state='live' and q.units>0 group by i.worksite_id,q.status_id
   )
   select coalesce(jsonb_object_agg(t.worksite_id,jsonb_build_object('items',t.items,'units',t.units,
     'balances',coalesce((select jsonb_object_agg(b.status_id,b.units) from stage_totals b where b.worksite_id=t.worksite_id),'{}'))),'{}')
   from totals t
 ) end);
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
  if not private.factory_can_work(org) then
    raise exception 'Access denied';
  end if;
  if request is null or op is null or op not in ('move','trash')
     or (op='move')<>(destination is not null) then
    raise exception 'Invalid batch action.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if not private.factory_can_work(org) then raise exception 'Access denied'; end if;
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
    perform 1 from public.factory_worksites where organization_id=org and id=destination and is_active and not history_only and completed_at is null for share;
    if not found then raise exception 'Choose an active destination worksite.'; end if;
  end if;
  perform i.id from jsonb_to_recordset(items) x(id uuid,version int)
    join public.factory_work_items i on i.id=x.id and i.version=x.version
    join public.factory_worksites w on w.id=i.worksite_id
    where i.organization_id=org and i.state='live' and w.is_active and not w.history_only and w.completed_at is null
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

create or replace function public.factory_begin_diagram(org uuid,target uuid,file_key uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare path text:=org::text||'/'||file_key::text;
begin
  if not private.factory_can_work(org) then raise exception 'Select an active work item.'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if not private.factory_can_work(org)
    or not exists(select from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
      where i.organization_id=org and i.id=target and i.state='live' and w.is_active and w.completed_at is null and not w.history_only)
  then raise exception 'Select an active work item.'; end if;
  if not exists(select from private.factory_diagram_uploads where file_id=file_key) then
    if (exists(select from public.factory_files where id=file_key)
      or exists(select from storage.objects where bucket_id='factory-private' and name=path))
      and not exists(select from public.factory_item_attachments where organization_id=org
        and item_id=target and file_id=file_key and kind='diagram' and removed_at is null)
    then raise exception 'File already exists.'; end if;
    insert into private.factory_diagram_uploads(file_id,organization_id,item_id,actor_id)
    values(file_key,org,target,auth.uid()) on conflict do nothing;
    if found then perform private.factory_log(org,'Started diagram upload',target,null,jsonb_build_object('file',file_key)); end if;
  end if;
  if not exists(select from private.factory_diagram_uploads where file_id=file_key
      and organization_id=org and item_id=target and actor_id=auth.uid())
  then raise exception 'Upload unavailable.'; end if;
  return jsonb_build_object('path',path,'stored',exists(select from storage.objects
    where bucket_id='factory-private' and name=path),'verified',(
    select jsonb_build_object('file',file_key,'size',(o.metadata->>'size')::int,'mime',o.metadata->>'mimetype')
    from storage.objects o join private.factory_diagram_uploads u on u.file_id=file_key
    where o.bucket_id='factory-private' and o.name=path and u.pages is not null));
end $$;

create or replace function private.factory_storage_access(bucket text, object_name text, writing boolean)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare
  org uuid;
  file_key uuid;
  page_no int;
  uploading boolean;
begin
  if bucket is distinct from 'factory-private' or auth.uid() is null
    or object_name !~ '^[a-f0-9-]{36}/[a-f0-9-]{36}(/preview/[1-9][0-9]{0,2}[.]jpg)?$'
  then return false; end if;
  org:=split_part(object_name,'/',1)::uuid;
  file_key:=split_part(object_name,'/',2)::uuid;
  if not private.factory_can_work(org) then return false; end if;
  if split_part(object_name,'/',3)='preview' then
    page_no:=split_part(split_part(object_name,'/',4),'.',1)::int;
    if page_no>100 then return false; end if;
  end if;
  select exists(
    select from private.factory_diagram_uploads u
    join public.factory_work_items i on i.id=u.item_id
    join public.factory_worksites w on w.id=i.worksite_id
    where u.organization_id=org and u.file_id=file_key and u.actor_id=auth.uid()
    and i.state='live' and w.is_active and w.completed_at is null and not w.history_only and u.pages is null
  ) into uploading;
  if uploading then return true; end if;
  if writing then return false; end if;
  return exists(
    select from public.factory_item_attachments a
    join public.factory_work_items i on i.id=a.item_id
    join public.factory_worksites w on w.id=i.worksite_id
    left join private.factory_diagram_uploads u on u.file_id=a.file_id
    where a.organization_id=org and a.file_id=file_key and a.kind='diagram' and a.removed_at is null
      and i.state='live' and not w.history_only and (page_no is null or page_no<=u.pages)
  );
exception when invalid_text_representation then return false;
end $$;

create or replace function public.factory_finish_diagram(org uuid,target uuid,file_key uuid,page_count int)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  path text:=org::text||'/'||file_key::text;
  info jsonb;
  result jsonb;
  existing int;
begin
  if not private.factory_can_work(org) then raise exception 'Upload unavailable.'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if not private.factory_can_work(org)
    or page_count is null or page_count not between 1 and 100 then raise exception 'Upload unavailable.'; end if;
  select u.pages into existing from private.factory_diagram_uploads u
    join public.factory_work_items i on i.id=u.item_id join public.factory_worksites w on w.id=i.worksite_id
    where u.organization_id=org and u.item_id=target and u.file_id=file_key and u.actor_id=auth.uid()
      and i.state='live' and w.is_active and w.completed_at is null and not w.history_only for update of u;
  if not found or existing<>page_count then raise exception 'Upload unavailable.'; end if;
  select metadata into info from storage.objects where bucket_id='factory-private' and name=path;
  if not found or not coalesce((info->>'size')::int between 1 and 26214400,false)
    or not coalesce(info->>'mimetype' in ('image/jpeg','image/png','image/webp','image/heic','application/pdf'),false)
    or exists(select from generate_series(1,page_count) g where not exists(
      select from storage.objects where bucket_id='factory-private' and name=path||'/preview/'||g::text||'.jpg'
        and metadata->>'mimetype'='image/jpeg' and (metadata->>'size')::int>0))
  then raise exception 'Diagram upload is incomplete.'; end if;
  result:=jsonb_build_object('file',file_key,'mime',info->>'mimetype','size',(info->>'size')::int);
  if existing is null then
    update private.factory_diagram_uploads set pages=page_count where file_id=file_key;
    perform private.factory_log(org,'Upload verified',target,null,result);
  end if;
  return result;
end $$;

create or replace function public.factory_diagram_preview(org uuid,target uuid,page_no int,thumbnail boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; page_count int; file_key uuid;
begin
  result:=private.factory_attachment(org,target);
  file_key:=(result->>'file')::uuid;
  select pages into page_count from private.factory_diagram_uploads where file_id=file_key and organization_id=org;
  if page_no is null or page_no not between 1 and coalesce(page_count,100) then raise exception 'Invalid page.'; end if;
  perform private.factory_log(org,case when thumbnail then 'Requested thumbnail' else 'Requested diagram page' end,
    target,null,jsonb_build_object('page',page_no));
  return result||jsonb_build_object('pages',page_count,'can_prepare',private.factory_can_work(org));
end $$;
create function public.factory_item_history(org uuid,target uuid,before_id bigint default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not private.factory_can_work(org) or not exists(
   select from public.factory_work_items i where i.organization_id=org and i.id=target and i.state='live'
 ) then raise exception 'Item unavailable.'; end if;
 with legacy_stages as (
   select e.request_id,s.id as status_id,s.name,max(e.id) as id,max(e.actor) as actor,max(e.occurred_at) as occurred_at,
     (array_agg(coalesce((e.before_data->>'units')::int,0) order by e.id))[1] as before_units,
     (array_agg((e.after_data->>'units')::int order by e.id desc))[1] as after_units
   from public.factory_events e
   join public.factory_statuses s on s.organization_id=org and s.id::text=e.after_data->>'status_id'
   where e.organization_id=org and e.entity_id=target and e.action like 'progress · factory_item_status_quantities %'
     and e.request_id is not null
     and not exists(select from public.factory_events newer where newer.organization_id=org and newer.entity_id=target
       and newer.action='Status history' and newer.request_id=e.request_id)
   group by e.request_id,s.id,s.name
 ), legacy as (
   select max(id) as id,max(actor) as actor,max(occurred_at) as occurred_at,
     jsonb_object_agg(status_id,jsonb_build_object('name',name,'units',before_units)) as before_data,
     jsonb_build_object('reason','Status updated (earlier record)','balances',
       jsonb_object_agg(status_id,jsonb_build_object('name',name,'units',after_units))) as after_data
   from legacy_stages
   group by request_id
 ), combined as (
   select e.id,e.actor,e.occurred_at,e.before_data,e.after_data from public.factory_events e
   where e.organization_id=org and e.entity_id=target and e.action='Status history'
   union all select * from legacy
 )
 select coalesce(jsonb_agg(to_jsonb(p) order by p.id desc),'[]') into result from (
   select * from combined where before_id is null or id<before_id order by id desc limit 30
 ) p;
 return result;
end $$;
revoke all on function public.factory_item_history(uuid,uuid,bigint) from public,anon;
grant execute on function public.factory_item_history(uuid,uuid,bigint) to authenticated;

create function public.factory_activity_feed(org uuid, cursor_id bigint default null,
  categories text[] default array['changes'], exclude_admins boolean default false,
  actor_query text default '', search_query text default '', start_at timestamptz default null, end_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not coalesce(private.factory_role(org) in ('admin','owner'),false) then raise exception 'Access denied'; end if;
 with candidates as (
   select e.*,
     case
       when e.action='Write failed' or e.action like 'Media failed%' or e.action like 'Media denied%' then 'failures'
       when e.action like 'View %' then 'views'
       when e.action like 'Requested %' or e.action in ('Started diagram upload','Upload verified','Original downloaded','Page rendered','Thumbnail rendered') then 'media'
       else 'changes'
     end as category,
     case when e.request_id is not null and (e.action like '% · %' or e.action='Status history')
       then jsonb_build_array(e.actor_id,e.request_id,e.entity_id)
       else jsonb_build_array(e.id)
     end as group_key
   from public.factory_events e where e.organization_id=org
     and (not exclude_admins or coalesce(e.role,'') not in ('admin','owner'))
     and (start_at is null or e.occurred_at>=start_at) and (end_at is null or e.occurred_at<end_at)
     and strpos(lower(coalesce(e.actor,'System')),lower(actor_query))>0
 ), enriched as (
   select e.*,i.name as item,w.name as site,old_w.name as old_site,s.name as status,
     p.full_name as person,f.name as file,r.name as replacement
   from candidates e
   left join public.factory_item_attachments a on a.organization_id=org and a.id=e.entity_id
   left join public.factory_work_items i on i.organization_id=org and i.id=coalesce(a.item_id,e.entity_id)
   left join public.factory_worksites w on w.organization_id=org and w.id=coalesce(
     nullif(e.after_data->>'worksite_id','')::uuid,i.worksite_id,e.entity_id)
   left join public.factory_worksites old_w on old_w.organization_id=org and old_w.id::text=e.before_data->>'worksite_id'
   left join public.factory_statuses s on s.organization_id=org and s.id::text=coalesce(e.after_data,e.before_data)->>'status_id'
   left join public.factory_statuses r on r.organization_id=org and r.id::text=e.after_data->>'replacement'
   left join public.user_profiles p on p.id::text=coalesce(e.after_data,e.before_data)->>'user_id'
   left join public.factory_files f on f.organization_id=org and f.id=coalesce(a.file_id,
     nullif(coalesce(e.after_data,e.before_data)->>'file_id','')::uuid,e.entity_id)
   where e.category=any(categories)
 ), groups as (
   select group_key,max(id) as last_id
   from enriched
   group by group_key
   having (cursor_id is null or max(id)<cursor_id) and bool_or(strpos(
     lower(concat_ws(' ',actor,action,item,site,old_site,status,person,file,replacement,
       before_data::text,after_data::text)),lower(search_query))>0)
   order by last_id desc limit 51
 ), page as (select * from groups order by last_id desc limit 50)
 select jsonb_build_object(
   'events',coalesce((select jsonb_agg(to_jsonb(e) - 'group_key' - 'category' order by p.last_id desc,e.id desc)
     from page p join enriched e using(group_key)),'[]'),
   'next',case when (select count(*) from groups)>50 then (select min(last_id) from page) end
 ) into result;
 return result;
end $$;
revoke all on function public.factory_activity_feed(uuid,bigint,text[],boolean,text,text,timestamptz,timestamptz) from public,anon;
grant execute on function public.factory_activity_feed(uuid,bigint,text[],boolean,text,text,timestamptz,timestamptz) to authenticated;

create function public.factory_diagram_download(org uuid,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 result:=private.factory_attachment(org,target);
 perform private.factory_log(org,'Requested original download',target,null,jsonb_build_object('file',result->>'file'));
 return result;
end $$;
revoke all on function public.factory_diagram_download(uuid,uuid) from public,anon;
grant execute on function public.factory_diagram_download(uuid,uuid) to authenticated;
create function public.factory_work_item_list(org uuid, site_id uuid default null, search_term text default '',
  status_id text default '', priority_key text default '', deadline_filter text default '',
  production_only boolean default false, after_date timestamptz default null, after_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb; result jsonb;
begin
  -- Context keeps worksite targets and status/priority definitions in one response.
  context:=public.factory_read(org,'Work context',site_id);
  with matching as materialized (
    select i.* from public.factory_work_items i
    join public.factory_worksites w on w.id=i.worksite_id
    where i.organization_id=org and i.state='live' and not w.history_only
      and (site_id is null or i.worksite_id=site_id)
      and (site_id is not null or w.is_active or search_term<>'')
      and (not production_only or (w.is_active and w.completed_at is null))
      and (priority_key='' or i.priority_id::text=priority_key)
      and strpos(lower(concat_ws(' ',i.name,w.name,w.code)),lower(search_term))>0
      and (status_id='' or exists(select from public.factory_item_status_quantities q
        where q.item_id=i.id and q.status_id::text=factory_work_item_list.status_id and q.units>0))
      and (deadline_filter='' or (
        case deadline_filter
          when 'Overdue' then i.target_date<(now() at time zone w.timezone)::date
          when 'Upcoming' then i.target_date>=(now() at time zone w.timezone)::date
            and i.target_date<(now() at time zone w.timezone)::date+7
          else false
        end and i.quantity<>coalesce((
          select sum(q.units) from public.factory_item_status_quantities q
          join public.factory_statuses s on s.id=q.status_id
          where q.item_id=i.id and s.finished and s.replacement is null
        ),0)
      ))
  ), candidates as (
    select * from matching i
    where after_date is null or (i.updated_at,i.id)<(after_date,after_id)
    order by i.updated_at desc,i.id desc limit 41
  ), page as (
    select * from candidates order by updated_at desc,id desc limit 40
  )
  select jsonb_build_object(
    'rows',coalesce((select jsonb_agg(to_jsonb(i)||jsonb_build_object('balances',coalesce((
      select jsonb_object_agg(q.status_id,q.units) from public.factory_item_status_quantities q
      where q.item_id=i.id and q.units>0),'{}'), 'files',(
      select jsonb_agg(jsonb_build_object('id',a.id,'name',f.name,'caption',a.caption,'mime',f.mime) order by a.created_at,a.id)
      from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id
      where a.item_id=i.id and a.kind='diagram' and a.removed_at is null
    )) order by i.updated_at desc,i.id desc) from page i),'[]'),
    'list_total',(select count(*) from matching),
    'list_units',(select coalesce(sum(quantity),0) from matching),
    'list_cursor',case when (select count(*) from candidates)>40 then (
      select jsonb_build_object('date',updated_at,'id',id) from page order by updated_at,id limit 1
    ) end
  ) into result;
  return context||result;
end $$;
revoke all on function public.factory_work_item_list(uuid,uuid,text,text,text,text,boolean,timestamptz,uuid) from public,anon;
grant execute on function public.factory_work_item_list(uuid,uuid,text,text,text,text,boolean,timestamptz,uuid) to authenticated;
