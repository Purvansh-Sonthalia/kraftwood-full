create or replace function private.inventory_assert(org uuid, managing boolean default false) returns void
language plpgsql stable security definer set search_path='' as $$
declare m public.organization_memberships:=private.inventory_membership(org);
begin
 if m.id is null or (managing and m.role not in ('owner','admin')) or
   (not managing and (private.factory_role(org) is distinct from 'supervisor' or not exists(
     select from public.inventory_grants g where g.organization_id=org and g.membership_id=m.id and g.enabled)))
 then raise exception 'Inventory access denied.' using errcode='42501'; end if;
end $$;

create or replace function public.inventory_access() returns table(id uuid,name text,operator boolean,managing boolean)
language sql stable security definer set search_path='' as $$
 select o.id,o.name,coalesce(g.enabled and private.factory_role(o.id)='supervisor',false),m.role in ('owner','admin')
 from public.organizations o
 cross join lateral private.inventory_membership(o.id) m
 left join public.inventory_grants g on g.organization_id=o.id and g.membership_id=m.id
 where m.id is not null and (m.role in ('owner','admin') or (g.enabled and private.factory_role(o.id)='supervisor'))
 order by o.name
$$;

revoke all on function public.inventory_grant(uuid,uuid,boolean) from public,anon,authenticated;
drop function public.inventory_members(uuid);

create function private.inventory_sync_factory_revocation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_op='DELETE' or not new.enabled then
  update public.inventory_grants g set enabled=false
   where g.organization_id=old.organization_id and g.membership_id=old.membership_id and g.enabled;
  if found and auth.uid() is not null then
   perform private.inventory_audit(old.organization_id,'operator grant',old.membership_id,
    '{"enabled":true}', '{"enabled":false,"reason":"Factory access revoked"}');
  end if;
 end if;
 return null;
end $$;
revoke all on function private.inventory_sync_factory_revocation() from public,anon,authenticated;
create trigger inventory_sync_factory_revocation
 after update of enabled or delete on public.factory_supervisor_access
 for each row execute function private.inventory_sync_factory_revocation();

update public.inventory_grants g set enabled=false where g.enabled and not exists(
 select from public.organization_memberships m join public.factory_supervisor_access a
  on a.organization_id=m.organization_id and a.membership_id=m.id and a.user_id=m.user_id and a.enabled
 where m.organization_id=g.organization_id and m.id=g.membership_id and m.role='supervisor' and m.is_active);

create function public.factory_access_roster(org uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare roster jsonb:=public.factory_read(org,'Access roster'); rows jsonb;
begin
 select coalesce(jsonb_agg(entry.row||jsonb_build_object('inventory_enabled',
  coalesce((entry.row->>'enabled')::boolean and g.enabled,false)) order by entry.position),'[]')
 into rows
 from jsonb_array_elements(roster->'rows') with ordinality entry(row,position)
 left join public.inventory_grants g on g.organization_id=org and g.membership_id=(entry.row->>'id')::uuid;
 return jsonb_set(roster,'{rows}',rows);
end $$;
revoke all on function public.factory_access_roster(uuid) from public,anon;
grant execute on function public.factory_access_roster(uuid) to authenticated;

create or replace function public.factory_save_access(org uuid,changes jsonb,request uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare prior public.factory_requests; change record; current_enabled boolean; current_inventory boolean; result jsonb;
begin
 if not coalesce(private.factory_role(org) in ('admin','owner'),false) then raise exception 'Access denied'; end if;
 perform pg_advisory_xact_lock(hashtextextended(org::text,0));
 if not coalesce(private.factory_role(org) in ('admin','owner'),false) then raise exception 'Access denied'; end if;
 perform set_config('factory.request',request::text,true);
 perform set_config('factory.operation','access',true);
 select * into prior from public.factory_requests where organization_id=org and actor_id=auth.uid() and request_id=request;
 if found then
  if prior.payload<>jsonb_build_array('access_batch',changes) then raise exception 'Request mismatch'; end if;
  return prior.result;
 end if;
 if changes is null or jsonb_typeof(changes)<>'array' or jsonb_array_length(changes)=0
   or (select count(distinct entry->>'id') from jsonb_array_elements(changes) entry)<>jsonb_array_length(changes)
 then raise exception 'Choose supervisors to update.'; end if;
 for change in select * from jsonb_to_recordset(changes)
  as x(id uuid,enabled boolean,expected boolean,inventory boolean,expected_inventory boolean) order by id loop
  select coalesce(a.enabled,false),coalesce(a.enabled and g.enabled,false) into current_enabled,current_inventory
  from public.organization_memberships m join public.user_profiles p on p.id=m.user_id
  left join public.factory_supervisor_access a on a.organization_id=org and a.membership_id=m.id and a.user_id=m.user_id
  left join public.inventory_grants g on g.organization_id=org and g.membership_id=m.id
  where m.id=change.id and m.organization_id=org and m.role='supervisor' and m.is_active and p.is_active for update of m;
  if not found or current_enabled is distinct from change.expected or change.enabled is null or
     (change.inventory is not null and current_inventory is distinct from change.expected_inventory)
  then raise exception 'Access changed since you opened this page. Refresh and review before saving.'; end if;
  if change.inventory and not change.enabled then raise exception 'Enable Factory access before granting Inventory access.'; end if;
  if current_enabled<>change.enabled then
   insert into public.factory_supervisor_access(organization_id,membership_id,user_id,enabled)
   select org,m.id,m.user_id,change.enabled from public.organization_memberships m where m.id=change.id
   on conflict(membership_id) do update set enabled=excluded.enabled,changed_at=now(),changed_by=auth.uid();
  end if;
  if change.enabled and change.inventory is not null and current_inventory<>change.inventory then
   perform public.inventory_grant(org,change.id,change.inventory);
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
