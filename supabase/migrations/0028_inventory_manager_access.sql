create function private.inventory_operator(org uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce(exists(
  select from private.inventory_membership(org) m
  where m.id is not null and (
   m.role in ('owner','admin') or (
    private.factory_role(org)='supervisor' and exists(
     select from public.inventory_grants g where g.organization_id=org and g.membership_id=m.id and g.enabled
    )
   )
  )
 ),false)
$$;
revoke all on function private.inventory_operator(uuid) from public,anon,authenticated;

create or replace function private.inventory_assert(org uuid, managing boolean default false) returns void
language plpgsql stable security definer set search_path='' as $$
begin
 if managing then
  if not coalesce((private.inventory_membership(org)).role in ('owner','admin'),false) then
   raise exception 'Inventory access denied.' using errcode='42501';
  end if;
 elsif not private.inventory_operator(org) then
  raise exception 'Inventory access denied.' using errcode='42501';
 end if;
end $$;

create or replace function public.inventory_access() returns table(id uuid,name text,operator boolean,managing boolean)
language sql stable security definer set search_path='' as $$
 select o.id,o.name,true,m.role in ('owner','admin')
 from public.organizations o
 cross join lateral private.inventory_membership(o.id) m
 where m.id is not null and private.inventory_operator(o.id)
 order by o.name
$$;

create function private.inventory_seed_organization(org uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 insert into public.inventory_settings(organization_id) values(org) on conflict do nothing;
 if not exists(select from public.inventory_masters m where m.organization_id=org) then
  insert into public.inventory_masters(organization_id,kind,name,code,properties)
  values(org,'location','Main Store','MAIN','{"posting":true}'),(org,'unit','Sheet','sheet','{"precision":0}')
  on conflict do nothing;
 end if;
end $$;
revoke all on function private.inventory_seed_organization(uuid) from public,anon,authenticated;

create function private.inventory_seed_on_organization_insert() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 perform private.inventory_seed_organization(new.id);
 return new;
end $$;
revoke all on function private.inventory_seed_on_organization_insert() from public,anon,authenticated;
create trigger inventory_organization_defaults after insert on public.organizations
for each row execute function private.inventory_seed_on_organization_insert();

do $$
declare org uuid;
begin
 for org in select o.id from public.organizations o
  where not exists(select from public.inventory_masters m where m.organization_id=o.id)
 loop
  perform private.inventory_seed_organization(org);
 end loop;
end $$;
