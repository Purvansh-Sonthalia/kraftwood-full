-- Kraftwood Attendance v4 — foundation (multi-supervisor per worksite).

create extension if not exists pgcrypto with schema extensions;
create extension if not exists btree_gist with schema extensions;
create extension if not exists citext with schema extensions;

create type public.organization_role as enum ('owner', 'admin', 'supervisor');
create type public.employee_status as enum ('active', 'inactive', 'terminated');
create type public.attendance_source as enum ('manual', 'biometric');

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 160),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.user_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username extensions.citext not null check (username::text ~ '^[a-z0-9][a-z0-9._-]{2,31}$'),
  full_name text not null check (length(trim(full_name)) between 1 and 160),
  phone text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint user_profiles_username_lower unique (username)
);

create unique index user_profiles_username_lower_idx on public.user_profiles (lower(username::text));

create table public.organization_memberships (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete restrict,
  user_id uuid not null references public.user_profiles(id) on delete restrict,
  role public.organization_role not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (organization_id, user_id),
  unique (user_id, organization_id),
  unique (id, organization_id),
  unique (id, organization_id, user_id)
);

create table public.worksites (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete restrict,
  name text not null check (length(trim(name)) between 1 and 160),
  code text not null check (length(trim(code)) between 1 and 40),
  address text,
  timezone text not null default 'Asia/Kolkata',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (organization_id, code),
  unique (id, organization_id)
);

create table public.employees (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete restrict,
  full_name text not null check (length(trim(full_name)) between 1 and 160),
  status public.employee_status not null default 'active',
  profile_photo_path text,
  profile_photo_captured_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id)
);

create table public.employee_worksite_assignments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  employee_id uuid not null,
  worksite_id uuid not null,
  effective_from date not null,
  effective_to date,
  created_at timestamptz not null default now(),
  check (effective_to is null or effective_to >= effective_from),
  foreign key (employee_id, organization_id) references public.employees(id, organization_id) on delete restrict,
  foreign key (worksite_id, organization_id) references public.worksites(id, organization_id) on delete restrict,
  exclude using gist (
    employee_id with =,
    daterange(effective_from, coalesce(effective_to + 1, 'infinity'::date), '[)') with &&
  )
);

create table public.supervisor_worksite_assignments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  supervisor_membership_id uuid not null,
  supervisor_user_id uuid not null,
  worksite_id uuid not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  foreign key (supervisor_membership_id, organization_id, supervisor_user_id)
    references public.organization_memberships(id, organization_id, user_id) on delete restrict,
  foreign key (worksite_id, organization_id) references public.worksites(id, organization_id) on delete restrict,
  unique (worksite_id, supervisor_user_id)
);;

create table public.attendance_sessions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  worksite_id uuid not null,
  work_date date not null,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (worksite_id, organization_id) references public.worksites(id, organization_id) on delete restrict,
  unique (worksite_id, work_date),
  unique (id, organization_id)
);

create table public.attendance_records (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  session_id uuid not null,
  employee_id uuid not null,
  units numeric(8,1) not null default 0,
  source public.attendance_source not null default 'manual',
  remarks text check (remarks is null or length(remarks) <= 1000),
  proof_image_path text,
  proof_captured_at timestamptz,
  marked_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (session_id, organization_id) references public.attendance_sessions(id, organization_id) on delete restrict,
  foreign key (employee_id, organization_id) references public.employees(id, organization_id) on delete restrict,
  unique (session_id, employee_id),
  unique (id, organization_id),
  check (units >= 0),
  check (units * 2 = floor(units * 2)),
  check (
    units = 0
    or (proof_image_path is not null and length(trim(proof_image_path)) > 0)
  ),
  corrected_at timestamptz,
  last_corrected_by uuid references auth.users(id) on delete restrict,
  row_version bigint not null default 1
);

create table public.attendance_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  attendance_id uuid not null,
  event_type text not null check (event_type in (
    'created', 'units_changed', 'remarks_changed', 'corrected', 'proof_changed'
  )),
  old_values jsonb,
  new_values jsonb not null,
  actor_id uuid not null references auth.users(id) on delete restrict,
  reason text,
  created_at timestamptz not null default now(),
  foreign key (attendance_id, organization_id) references public.attendance_records(id, organization_id) on delete restrict
);

create table public.audit_logs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete restrict,
  actor_id uuid not null references auth.users(id) on delete restrict,
  action text not null,
  entity_type text not null,
  entity_id uuid,
  before_data jsonb,
  after_data jsonb,
  created_at timestamptz not null default now()
);

create unique index employee_one_open_worksite_assignment
  on public.employee_worksite_assignments (employee_id)
  where effective_to is null;

create index employee_assignments_lookup on public.employee_worksite_assignments(worksite_id, effective_from, effective_to);
create index attendance_session_date on public.attendance_sessions(organization_id, work_date desc);
create index attendance_records_employee on public.attendance_records(employee_id, session_id);
create index attendance_records_marked on public.attendance_records(session_id)
  where units > 0 and proof_image_path is not null and length(trim(proof_image_path)) > 0;
create index audit_logs_org_created on public.audit_logs(organization_id, created_at desc);
create index supervisor_worksite_assignments_active_user
  on public.supervisor_worksite_assignments (supervisor_user_id)
  where is_active;
create index supervisor_worksite_assignments_worksite_active
  on public.supervisor_worksite_assignments (worksite_id)
  where is_active;

do $$
declare t text;
begin
  foreach t in array array[
    'organizations','user_profiles','organization_memberships','worksites','employees',
    'employee_worksite_assignments','supervisor_worksite_assignments',
    'attendance_sessions','attendance_records','attendance_events','audit_logs'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
  end loop;
end $$;

grant usage on schema public to authenticated;
grant select on public.organizations, public.user_profiles, public.organization_memberships,
  public.worksites, public.employees, public.employee_worksite_assignments,
  public.supervisor_worksite_assignments, public.attendance_sessions, public.attendance_records,
  public.attendance_events, public.audit_logs to authenticated;

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger organizations_updated before update on public.organizations
  for each row execute function public.set_updated_at();
create trigger worksites_updated before update on public.worksites
  for each row execute function public.set_updated_at();
create trigger employees_updated before update on public.employees
  for each row execute function public.set_updated_at();
create trigger attendance_sessions_updated before update on public.attendance_sessions
  for each row execute function public.set_updated_at();
create trigger attendance_records_updated before update on public.attendance_records
  for each row execute function public.set_updated_at();


create table public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

alter table public.platform_admins enable row level security;
revoke all on table public.platform_admins from anon, authenticated;
grant select on public.platform_admins to authenticated;

create table private.attendance_idempotency (
  idempotency_key text primary key,
  organization_id uuid not null references public.organizations(id) on delete cascade,
  attendance_id uuid not null,
  created_at timestamptz not null default now()
);

revoke all on table private.attendance_idempotency from public, anon, authenticated;
create index attendance_idempotency_org_created
  on private.attendance_idempotency (organization_id, created_at desc);
