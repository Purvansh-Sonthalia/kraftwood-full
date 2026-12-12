-- Public admin RPC for dated employee–worksite assignments (uses overlap-safe private helper).
-- Trigger: only owners may grant or change role to owner.

create or replace function public.admin_reassign_employee_worksite(
  p_employee_id uuid,
  p_worksite_id uuid,
  p_effective_from date,
  p_effective_to date default null
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_org uuid;
  v_assignment_id uuid;
  v_to date;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select e.organization_id into v_org
  from public.employees e
  where e.id = p_employee_id and e.status = 'active';

  if v_org is null then
    raise exception 'invalid employee' using errcode = '22023';
  end if;

  if not private.has_org_role(v_org, array['owner', 'admin']::public.organization_role[]) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.worksites w
    where w.id = p_worksite_id and w.organization_id = v_org and w.is_active
  ) then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  v_to := p_effective_to;
  if v_to is not null and v_to < p_effective_from then
    raise exception 'effective_to must be on or after effective_from' using errcode = '22023';
  end if;

  v_assignment_id := private.reassign_employee_worksite(
    v_org, p_employee_id, p_worksite_id, p_effective_from, v_uid
  );

  if v_to is not null then
    update public.employee_worksite_assignments wa
    set effective_to = v_to
    where wa.id = v_assignment_id;
  end if;

  return v_assignment_id;
end;
$$;

grant execute on function public.admin_reassign_employee_worksite(uuid, uuid, date, date) to authenticated;

create or replace function private.guard_membership_owner_role()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.role = 'owner'::public.organization_role then
    if tg_op = 'INSERT' or (tg_op = 'UPDATE' and old.role is distinct from new.role) then
      if not private.has_org_role(
        new.organization_id,
        array['owner']::public.organization_role[]
      ) then
        raise exception 'only owners can grant or change role to owner'
          using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists organization_memberships_guard_owner on public.organization_memberships;

create trigger organization_memberships_guard_owner
  before insert or update on public.organization_memberships
  for each row
  execute function private.guard_membership_owner_role();
