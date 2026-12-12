-- Fix: owner-role guard must allow platform admins and service-role provisioning
-- (platform-manage / provision scripts), not only org owners via auth.uid().

create or replace function private.guard_membership_owner_role()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jwt_role text := coalesce(auth.jwt() ->> 'role', '');
begin
  if new.role = 'owner'::public.organization_role then
    if tg_op = 'INSERT' or (tg_op = 'UPDATE' and old.role is distinct from new.role) then
      if v_jwt_role = 'service_role' then
        return new;
      end if;
      if private.is_platform_admin() then
        return new;
      end if;
      if private.has_org_role(
        new.organization_id,
        array['owner']::public.organization_role[]
      ) then
        return new;
      end if;
      raise exception 'only owners can grant or change role to owner'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
