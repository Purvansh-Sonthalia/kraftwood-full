create or replace function private.factory_role(org uuid) returns text
language sql stable security definer set search_path='' as $$
 select case
  when private.is_platform_admin() and exists(select from public.organizations o where o.id=org and o.is_active) then 'admin'
  else (
   select m.role::text from public.organization_memberships m
   join public.organizations o on o.id=m.organization_id
   join public.user_profiles p on p.id=m.user_id
   where m.organization_id=org and m.user_id=auth.uid() and m.is_active and p.is_active and o.is_active
    and (m.role in ('owner','admin') or exists(select from public.factory_supervisor_access a
     where a.organization_id=org and a.membership_id=m.id and a.user_id=m.user_id and a.enabled))
  )
 end
$$;

create or replace function private.inventory_assert(org uuid,managing boolean default false) returns void
language plpgsql stable security definer set search_path='' as $$
begin
 if managing then
  if not coalesce((private.inventory_membership(org)).role in ('owner','admin'),false) then
   raise exception 'Inventory access denied.' using errcode='42501';
  end if;
 elsif not private.inventory_operator(org) and not private.is_platform_admin() then
  raise exception 'Inventory access denied.' using errcode='42501';
 end if;
end $$;

create or replace function public.inventory_access() returns table(id uuid,name text,operator boolean,managing boolean)
language sql stable security definer set search_path='' as $$
 select o.id,o.name,true,m.role in ('owner','admin')
 from public.organizations o
 cross join lateral private.inventory_membership(o.id) m
 where m.id is not null and private.inventory_operator(o.id)
 union all
 select o.id,o.name,true,false
 from public.organizations o
 where o.is_active and private.is_platform_admin()
   and not exists(
    select from private.inventory_membership(o.id) m
    where m.id is not null and private.inventory_operator(o.id)
   )
 order by 2
$$;
