-- Factory is independent of Attendance assignment scope.
create table public.factory_supervisor_access (
 organization_id uuid references public.organizations, membership_id uuid primary key,
 user_id uuid not null, enabled boolean not null, changed_at timestamptz default now(), changed_by uuid default auth.uid()
);
create table public.factory_statuses (
 id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations,
 name text not null check(name ~ '[^[:space:]]'), colour text not null check(colour ~ '^#[a-fA-F0-9]{6}$'),
 position int not null, finished boolean not null default false, is_default boolean not null default false,
 replacement uuid, unique(id,organization_id), foreign key(replacement,organization_id) references public.factory_statuses(id,organization_id),
 check(replacement is null or (replacement<>id and not is_default))
);
create unique index factory_default on public.factory_statuses(organization_id) where is_default;
create unique index factory_names on public.factory_statuses(organization_id,lower(trim(name))) where replacement is null;
create table public.factory_work_items (
 id uuid primary key default gen_random_uuid(), organization_id uuid not null, worksite_id uuid not null,
 name text not null check(name ~ '[^[:space:]]'), quantity int not null default 1 check(quantity>0),
 dimensions text, notes text, target_date date, priority text not null default 'Normal' check(priority in ('Normal','High','Urgent')),
 state text not null default 'live' check(state in ('live','bin','archive')),
 version integer not null default 1, created_at timestamptz default now(), created_by uuid default auth.uid(),
 updated_at timestamptz default now(), updated_by uuid default auth.uid(),
 unique(id,organization_id), foreign key(worksite_id,organization_id) references public.worksites(id,organization_id)
);
create index factory_sites on public.factory_work_items(organization_id,state,worksite_id,updated_at desc);
create table public.factory_item_sites (
 organization_id uuid not null, item_id uuid not null, worksite_id uuid not null, linked_at timestamptz default now(),
 primary key(worksite_id,item_id), foreign key(item_id,organization_id) references public.factory_work_items(id,organization_id),
 foreign key(worksite_id,organization_id) references public.worksites(id,organization_id)
);
create table public.factory_item_status_quantities (
 organization_id uuid not null, item_id uuid not null, status_id uuid not null, units int not null check(units>=0),
 primary key(item_id,status_id), foreign key(item_id,organization_id) references public.factory_work_items(id,organization_id),
 foreign key(status_id,organization_id) references public.factory_statuses(id,organization_id)
);
create table public.factory_files (
 id uuid primary key default gen_random_uuid(), organization_id uuid not null references public.organizations,
 name text not null, mime text not null, size int not null check(size between 1 and 26214400),
 created_at timestamptz default now(), unique(id,organization_id)
);
-- Original object key is organization_id/file_id. Render previews in memory.
create table public.factory_item_attachments (
 id uuid primary key default gen_random_uuid(), organization_id uuid not null, item_id uuid not null, file_id uuid not null,
 kind text not null default 'diagram' check(kind in ('diagram','final_build')), caption text, removed_at timestamptz,
 created_at timestamptz default now(), foreign key(item_id,organization_id) references public.factory_work_items(id,organization_id),
 foreign key(file_id,organization_id) references public.factory_files(id,organization_id)
);
create index factory_attachment_item on public.factory_item_attachments(item_id) where removed_at is null;
create table public.factory_work_item_materials (
 id uuid primary key default gen_random_uuid(), organization_id uuid not null, item_id uuid not null,
 inventory_material_id uuid, unit text, estimated_quantity numeric check(estimated_quantity>=0),
 actual_quantity numeric check(actual_quantity>=0), notes text,
 foreign key(item_id,organization_id) references public.factory_work_items(id,organization_id)
);
create table public.factory_events (
 id bigint generated always as identity primary key, organization_id uuid not null, occurred_at timestamptz default clock_timestamp(),
 actor_id uuid, actor text, role text, action text not null, entity_id uuid, before_data jsonb, after_data jsonb, request_id text
);
create index factory_timeline on public.factory_events(organization_id,id desc);
create table public.factory_requests (
 organization_id uuid, actor_id uuid, request_id uuid, payload jsonb not null, result jsonb,
 primary key(organization_id,actor_id,request_id)
);
do $$ declare t text; begin
 foreach t in array array['supervisor_access','statuses','work_items','item_sites','item_status_quantities','files','item_attachments','work_item_materials','events','requests'] loop
 execute format('alter table public.factory_%I enable row level security',t);
 execute format('revoke all on public.factory_%I from public, anon, authenticated',t);
 end loop;
end $$;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('factory-private','factory-private',false,26214400,array['image/jpeg','image/png','image/webp','image/heic','application/pdf']);

create function private.factory_log(org uuid, act text, entity uuid, prev jsonb default null, newer jsonb default null, who uuid default auth.uid())
returns void language sql security definer set search_path='' as $$
 insert into public.factory_events(organization_id,actor_id,actor,role,action,entity_id,before_data,after_data,request_id)
 values(org,who,(select full_name from public.user_profiles where id=who),
 (select role::text from public.organization_memberships where organization_id=org and user_id=who),
 act,entity,prev,newer,current_setting('factory.request',true));
$$;
-- Provisioning uses the service role. Preserve the initiating human from the shared audit record.
create function private.factory_shared_event() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='audit_logs' then
   perform private.factory_log(new.organization_id,'Create supervisor',new.entity_id,null,new.after_data,new.actor_id);
 elsif tg_table_name='organizations' then
   perform private.factory_log(new.id,'Organization availability',new.id,to_jsonb(old.is_active),to_jsonb(new.is_active));
 else
   perform private.factory_log(m.organization_id,'Account availability',new.id,to_jsonb(old.is_active),to_jsonb(new.is_active))
   from public.organization_memberships m where m.user_id=new.id;
 end if;
 return null;
end $$;
create trigger factory_created_supervisor after insert on public.audit_logs for each row
 when (new.action='create_supervisor' and new.entity_type='user_profiles' and auth.uid() is null) execute function private.factory_shared_event();
create trigger factory_org_state after update of is_active on public.organizations for each row
 when (old.is_active is distinct from new.is_active) execute function private.factory_shared_event();
create trigger factory_profile_state after update of is_active on public.user_profiles for each row
 when (old.is_active is distinct from new.is_active) execute function private.factory_shared_event();

create function private.factory_changes() returns trigger language plpgsql security definer set search_path='' as $$
declare b jsonb:=to_jsonb(old); a jsonb:=to_jsonb(new); r jsonb:=coalesce(a,b);
begin
 if tg_table_name='organization_memberships' and (tg_op='DELETE' or not (r->>'is_active')::boolean or r->>'role'<>'supervisor') then
   update public.factory_supervisor_access set enabled=false,changed_at=now(),changed_by=auth.uid()
   where membership_id=(r->>'id')::uuid and enabled;
 end if;
 perform private.factory_log((r->>'organization_id')::uuid,coalesce(nullif(current_setting('factory.operation',true),''),'shared')||' · '||tg_table_name||' '||tg_op,
 coalesce(r->>'item_id',r->>'id',r->>'membership_id')::uuid,b,a);
 return null;
end $$;
do $$ declare t text; begin
 foreach t in array array['worksites','organization_memberships','factory_supervisor_access','factory_statuses','factory_work_items','factory_item_sites','factory_item_status_quantities','factory_files','factory_item_attachments','factory_work_item_materials'] loop
 execute format('create trigger factory_audit after insert or update or delete on public.%I for each row execute function private.factory_changes()',t);
 end loop;
end $$;
create function private.factory_seed(org uuid) returns void language sql set search_path='' as $$
 insert into public.factory_statuses(organization_id,name,colour,position,is_default,finished) values
 (org,'Pending','#71717a',1,true,false),(org,'In Progress','#0284c7',2,false,false),
 (org,'Completed','#15803d',3,false,true),(org,'Dispatched','#9333ea',4,false,true);
$$;
select private.factory_seed(id) from public.organizations;
create function private.factory_seed_new() returns trigger language plpgsql security definer set search_path='' as $$
begin perform private.factory_seed(new.id); return null; end $$;
create trigger factory_seed after insert on public.organizations for each row execute function private.factory_seed_new();

create function private.factory_validate() returns trigger language plpgsql security definer set search_path='' as $$
declare target uuid:=coalesce(to_jsonb(new)->>'item_id',to_jsonb(old)->>'item_id',to_jsonb(new)->>'id')::uuid;
begin
 if (select quantity from public.factory_work_items where id=target) <>
 (select coalesce(sum(units),0) from public.factory_item_status_quantities where item_id=target) then
 raise exception 'Status totals must equal quantity'; end if;
 return null;
end $$;
create constraint trigger factory_validate_item after insert or update on public.factory_work_items deferrable initially deferred for each row execute function private.factory_validate();
create constraint trigger factory_validate_balance after insert or update or delete on public.factory_item_status_quantities deferrable initially deferred for each row execute function private.factory_validate();

create function private.factory_adjust(org uuid,target uuid,status uuid,delta int) returns void language plpgsql set search_path='' as $$
begin
 update public.factory_item_status_quantities set units=units+delta where item_id=target and status_id=status;
 if not found then insert into public.factory_item_status_quantities values(org,target,status,delta); end if;
end $$;
create function private.factory_reconcile(org uuid,target uuid) returns void language plpgsql set search_path='' as $$
declare r record;
begin
 loop
 select q.status_id,q.units,s.replacement into r from public.factory_item_status_quantities q join public.factory_statuses s on s.id=q.status_id
 where q.item_id=target and q.units>0 and s.replacement is not null limit 1;
 exit when not found;
 perform private.factory_adjust(org,target,r.status_id,-r.units);
 perform private.factory_adjust(org,target,r.replacement,r.units);
 end loop;
end $$;
create function private.factory_site_guard() returns trigger language plpgsql security definer set search_path='' as $$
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
create trigger factory_site_guard before delete or update of is_active on public.worksites for each row execute function private.factory_site_guard();

create function private.factory_role(org uuid) returns text language sql stable security definer set search_path='' as $$
 select m.role::text from public.organization_memberships m
 join public.organizations o on o.id=m.organization_id join public.user_profiles p on p.id=m.user_id
 where m.organization_id=org and m.user_id=auth.uid() and m.is_active and p.is_active and o.is_active
 and (m.role in ('owner','admin') or exists(select from public.factory_supervisor_access a
 where a.organization_id=org and a.membership_id=m.id and a.user_id=m.user_id and a.enabled))
$$;
create function public.factory_access() returns table(id uuid,name text,role text) language sql stable security definer set search_path='' as $$
 select o.id,o.name,private.factory_role(o.id) from public.organizations o where private.factory_role(o.id) is not null
$$;

create function public.factory_read(org uuid, page text, target uuid default null, cursor_id bigint default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare manager boolean:=private.factory_role(org) in ('admin','owner'); result jsonb;
begin
 if manager is null or page is null or page not in ('Dashboard','Worksites','Work Items','Item','Preview','Settings','Activity','Recycle Bin')
 or (not manager and page not in ('Dashboard','Worksites','Work Items','Item','Preview')) then raise exception 'Access denied'; end if;
 if page='Preview' then
 select jsonb_build_object('file',f.id,'mime',f.mime,'item',i.id) into result
 from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id
 join public.factory_work_items i on i.id=a.item_id join public.worksites w on w.id=i.worksite_id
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
 order by i.updated_at desc) into result from public.factory_work_items i join public.worksites w on w.id=i.worksite_id
 where i.organization_id=org and (manager or w.is_active) and i.state=case when page='Recycle Bin' and manager then 'bin' else 'live' end
 and (page<>'Item' or i.id=target);
 end if;
 perform private.factory_log(org,'View '||left(page,40),target);
 if page in ('Preview','Activity') then return result; end if;
 return jsonb_build_object('manager',manager,'rows',coalesce(result,'[]'),
 'sites',(select coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('today',(now() at time zone w.timezone)::date) order by w.name),'[]')
 from public.worksites w where organization_id=org and (manager or is_active)),
 'statuses',(select jsonb_agg(to_jsonb(s)||jsonb_build_object('affected',case when page='Settings' then
  (select coalesce(sum(q.units),0) from public.factory_item_status_quantities q
   join public.factory_work_items i on i.id=q.item_id join public.worksites w on w.id=i.worksite_id
   where q.status_id=s.id and i.state='live' and w.is_active) end) order by position,name)
  from public.factory_statuses s where organization_id=org and replacement is null),
 'recent',case when manager and page='Dashboard' then (select jsonb_agg(e) from
 (select actor,action,occurred_at from public.factory_events where organization_id=org and action not like 'View %' order by id desc limit 5)e) end);
end $$;

-- Only the Next server may attest to a rendered page or verified original.
create function public.factory_media_event(org uuid,actor uuid,target uuid,event_name text,details jsonb)
returns void language plpgsql security definer set search_path='' as $$
begin
 if event_name not in ('Upload verified','Page rendered','Thumbnail rendered','Media denied','Media failed')
 or not exists(select from public.organization_memberships where organization_id=org and user_id=actor)
 then raise exception 'Invalid media event'; end if;
 perform private.factory_log(org,event_name,target,null,details,actor);
end $$;
revoke all on function public.factory_media_event(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.factory_media_event(uuid,uuid,uuid,text,jsonb) to service_role;
create index factory_event_entity on public.factory_events(organization_id,entity_id,id desc);

create function private.factory_apply(org uuid,op text,d jsonb,request uuid)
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
 perform 1 from public.worksites where id=site and organization_id=org and is_active for share;
 if not found then raise exception 'Select an active worksite'; end if;
 end if;
 if op='archive_batch' then
 for entry in select * from jsonb_to_recordset(d->'items') as picked(id uuid,version int) order by id loop
   perform 1 from public.worksites w join public.factory_work_items i on i.worksite_id=w.id
   where w.is_active and i.id=entry.id and i.organization_id=org and i.state='bin' and i.version=entry.version for share of w;
   if not found then raise exception 'Recycle bin changed. Refresh and review.'; end if;
   update public.factory_work_items set state='archive',version=version+1,updated_at=now(),updated_by=uid where id=entry.id;
 end loop;
 elsif op='site' then
 if not exists(select from pg_timezone_names where name=d->>'timezone') then raise exception 'Invalid timezone'; end if;
 if target is null then
 insert into public.worksites(organization_id,name,code,address,timezone) values(org,trim(d->>'name'),trim(d->>'code'),d->>'address',d->>'timezone') returning id into target;
 else
 update public.worksites set name=trim(d->>'name'),code=trim(d->>'code'),address=d->>'address',timezone=d->>'timezone',is_active=(d->>'active')::boolean
 where id=target and organization_id=org and is_active and updated_at=(d->>'updated_at')::timestamptz;
 if not found then raise exception 'Refresh worksite'; end if;
 end if;
 elsif op='reactivate' then
 update public.worksites set is_active=true where id=target and organization_id=org and not is_active;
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
 join public.factory_work_items i on i.id=q.item_id join public.worksites w on w.id=i.worksite_id
 where q.status_id=target and i.organization_id=org and i.state='live' and w.is_active) then
 raise exception 'Production changed. Refresh to review the transfer.'; end if;
 update public.factory_statuses set replacement=dest,is_default=false where id=target and organization_id=org and replacement is null;
 if not found then raise exception 'Status unavailable'; end if;
 if target=def then update public.factory_statuses set is_default=true where id=dest; end if;
 for entry in select i.id from public.factory_work_items i join public.worksites w on w.id=i.worksite_id
 join public.factory_item_status_quantities q on q.item_id=i.id where w.is_active and i.state='live' and q.status_id=target and q.units>0 for update of i loop
 perform private.factory_reconcile(org,entry.id);
 update public.factory_work_items set version=version+1,updated_at=now(),updated_by=uid where id=entry.id;
 end loop;
 else
 if op<>'create' then
 select i.* into item from public.factory_work_items i join public.worksites w on w.id=i.worksite_id where i.organization_id=org and i.id=target and w.is_active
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
-- Roll back the failed business change first. Keep the failure event outside
-- that subtransaction, without logging arbitrary request bodies.
create function public.factory_write(org uuid,op text,d jsonb,request uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not exists(select from public.organization_memberships m where m.user_id=auth.uid() and m.organization_id=org)
 then raise exception 'Access denied'; end if;
 begin
   result:=private.factory_apply(org,op,d,request);
   return result;
 exception when others then
   perform set_config('factory.request',request::text,true);
   perform private.factory_log(org,'Write failed',null,null,jsonb_build_object('operation',left(op,32),'code',sqlstate));
   return jsonb_build_object('failure',case when sqlstate='P0001' then sqlerrm
    when sqlstate='23505' then 'This value is already in use.'
    else 'Check your input and refresh before retrying.' end);
 end;
end $$;
revoke all on function private.factory_apply(uuid,text,jsonb,uuid) from public,anon,authenticated;
revoke all on function public.factory_access(),public.factory_read(uuid,text,uuid,bigint),public.factory_write(uuid,text,jsonb,uuid) from public,anon;
grant execute on function public.factory_access(),public.factory_read(uuid,text,uuid,bigint),public.factory_write(uuid,text,jsonb,uuid) to authenticated;
