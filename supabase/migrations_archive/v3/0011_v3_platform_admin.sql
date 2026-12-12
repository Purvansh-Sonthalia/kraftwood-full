-- Platform (hyper) admins: cross-organization management.

create table public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

alter table public.platform_admins enable row level security;

create or replace function private.is_platform_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.platform_admins pa
    join public.user_profiles p on p.id = pa.user_id
    where pa.user_id = auth.uid() and p.is_active
  );
$$;

revoke all on function private.is_platform_admin() from public, anon;
grant execute on function private.is_platform_admin() to authenticated;

create policy platform_admins_self_read on public.platform_admins for select to authenticated
  using (user_id = auth.uid() or private.is_platform_admin());

drop policy if exists organizations_read on public.organizations;
create policy organizations_read on public.organizations for select to authenticated
  using (
    private.is_platform_admin()
    or private.has_org_role(id, array['owner','admin','supervisor']::public.organization_role[])
  );

drop policy if exists memberships_read on public.organization_memberships;
create policy memberships_read on public.organization_memberships for select to authenticated
  using (
    user_id = auth.uid()
    or private.has_org_role(organization_id, array['owner','admin']::public.organization_role[])
    or private.is_platform_admin()
  );

drop policy if exists profiles_read on public.user_profiles;
create policy profiles_read on public.user_profiles for select to authenticated
  using (
    user_profiles.id = auth.uid()
    or private.is_platform_admin()
    or exists (
      select 1 from public.organization_memberships mine
      join public.organization_memberships target on target.organization_id = mine.organization_id
      where mine.user_id = auth.uid() and mine.is_active and target.user_id = user_profiles.id and target.is_active
        and private.has_org_role(mine.organization_id, array['owner','admin']::public.organization_role[])
    )
  );

create or replace function public.platform_is_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_platform_admin();
$$;

grant execute on function public.platform_is_admin() to authenticated;
revoke all on function public.platform_is_admin() from public, anon;

create or replace function private.platform_assert()
returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.is_platform_admin() then
    raise exception 'platform access denied' using errcode = '42501';
  end if;
end;
$$;

create or replace function public.platform_list_organizations()
returns table (
  id uuid,
  name text,
  is_active boolean,
  created_at timestamptz,
  member_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  return query
  select
    o.id,
    o.name,
    o.is_active,
    o.created_at,
    count(m.id)::bigint
  from public.organizations o
  left join public.organization_memberships m
    on m.organization_id = o.id and m.is_active
  group by o.id
  order by o.name;
end;
$$;

create or replace function public.platform_create_organization(p_name text)
returns uuid
language plpgsql security definer
set search_path = ''
as $$
declare
  v_name text := trim(coalesce(p_name, ''));
  v_id uuid;
begin
  perform private.platform_assert();
  if length(v_name) < 1 or length(v_name) > 160 then
    raise exception 'organization name must be 1–160 characters' using errcode = '22023';
  end if;
  insert into public.organizations (name) values (v_name) returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.platform_set_organization_active(
  p_organization_id uuid,
  p_is_active boolean
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  update public.organizations o
  set is_active = p_is_active, updated_at = now()
  where o.id = p_organization_id;
  if not found then
    raise exception 'organization not found' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.platform_list_memberships(p_organization_id uuid)
returns table (
  membership_id uuid,
  user_id uuid,
  username text,
  full_name text,
  role public.organization_role,
  membership_active boolean,
  profile_active boolean
)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  return query
  select
    m.id,
    m.user_id,
    p.username::text,
    p.full_name,
    m.role,
    m.is_active,
    p.is_active
  from public.organization_memberships m
  join public.user_profiles p on p.id = m.user_id
  where m.organization_id = p_organization_id
  order by p.username;
end;
$$;

create or replace function public.platform_set_membership_active(
  p_membership_id uuid,
  p_is_active boolean
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  update public.organization_memberships m
  set is_active = p_is_active
  where m.id = p_membership_id;
  if not found then
    raise exception 'membership not found' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.platform_set_membership_role(
  p_membership_id uuid,
  p_role public.organization_role
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  if p_role is null then
    raise exception 'invalid role' using errcode = '22023';
  end if;
  update public.organization_memberships m
  set role = p_role
  where m.id = p_membership_id;
  if not found then
    raise exception 'membership not found' using errcode = '22023';
  end if;
end;
$$;

create or replace function public.platform_set_profile_active(
  p_user_id uuid,
  p_is_active boolean
) returns void
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.platform_assert();
  update public.user_profiles p
  set is_active = p_is_active, updated_at = now()
  where p.id = p_user_id;
  if not found then
    raise exception 'user not found' using errcode = '22023';
  end if;
end;
$$;

revoke all on function public.platform_list_organizations() from public, anon;
revoke all on function public.platform_create_organization(text) from public, anon;
revoke all on function public.platform_set_organization_active(uuid, boolean) from public, anon;
revoke all on function public.platform_list_memberships(uuid) from public, anon;
revoke all on function public.platform_set_membership_active(uuid, boolean) from public, anon;
revoke all on function public.platform_set_membership_role(uuid, public.organization_role) from public, anon;
revoke all on function public.platform_set_profile_active(uuid, boolean) from public, anon;

grant execute on function public.platform_list_organizations() to authenticated;
grant execute on function public.platform_create_organization(text) to authenticated;
grant execute on function public.platform_set_organization_active(uuid, boolean) to authenticated;
grant execute on function public.platform_list_memberships(uuid) to authenticated;
grant execute on function public.platform_set_membership_active(uuid, boolean) to authenticated;
grant execute on function public.platform_set_membership_role(uuid, public.organization_role) to authenticated;
grant execute on function public.platform_set_profile_active(uuid, boolean) to authenticated;

grant select on public.platform_admins to authenticated;
