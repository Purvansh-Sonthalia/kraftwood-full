/**
 * One-off builder: concat v3 archive into v4 migration files (minus 0007/0010, patched).
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const archive = path.join(root, "supabase/migrations_archive/v3");
const out = path.join(root, "supabase/migrations");

function read(name) {
  return fs.readFileSync(path.join(archive, name), "utf8");
}

function stripAttendanceSummary(sql) {
  return sql
    .replace(
      /create or replace function public\.get_attendance_summary[\s\S]*?\$\$;\r?\n\r?\n/,
      "-- omitted get_attendance_summary (v4)\n\n",
    )
    .replace(/revoke all on function public\.get_attendance_summary[^\n]+\n/g, "")
    .replace(/grant execute on function public\.get_attendance_summary[^\n]+\n/g, "");
}

function patchFoundation(sql) {
  return sql
    .replace(
      /-- Kraftwood Attendance v3 — foundation[\s\S]*?\n\n/,
      "-- Kraftwood Attendance v4 — foundation (multi-supervisor per worksite).\n\n",
    )
    .replace(
      /unique \(worksite_id\)\s*\n\)/,
      "unique (worksite_id, supervisor_user_id)\n);",
    )
    .replace(
      "create index audit_logs_org_created on public.audit_logs(organization_id, created_at desc);",
      `create index audit_logs_org_created on public.audit_logs(organization_id, created_at desc);
create index supervisor_worksite_assignments_active_user
  on public.supervisor_worksite_assignments (supervisor_user_id)
  where is_active;
create index supervisor_worksite_assignments_worksite_active
  on public.supervisor_worksite_assignments (worksite_id)
  where is_active;`,
    )
    .replace(
      "  check (\n    units = 0\n    or (proof_image_path is not null and length(trim(proof_image_path)) > 0)\n  )\n);",
      `  check (
    units = 0
    or (proof_image_path is not null and length(trim(proof_image_path)) > 0)
  ),
  corrected_at timestamptz,
  last_corrected_by uuid references auth.users(id) on delete restrict,
  row_version bigint not null default 1
);`,
    )
    .concat(`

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
`);
}

function patchRls(sql) {
  return sql
    .replace(
      /grant insert, update, delete on public\.supervisor_worksite_assignments to authenticated;\r?\n/,
      "-- supervisor assignment DML via RPC for clients; service_role for provision/edge\ngrant insert, update on public.supervisor_worksite_assignments to service_role;\n",
    )
    .replace(
      /create policy supervisor_worksite_assignments_admin_write[\s\S]*?with check \(private\.has_org_role\(organization_id, array\['owner','admin'\]::public\.organization_role\[\]\)\);\r?\n\r?\n/,
      "",
    );
}

const SUPERVISOR_RPCS = `
-- Admin supervisor ↔ worksite assignments (multi-supervisor).

create or replace function public.admin_assign_supervisor_worksite(
  p_organization_id uuid,
  p_supervisor_membership_id uuid,
  p_worksite_id uuid
) returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_membership public.organization_memberships%rowtype;
  v_assignment_id uuid;
begin
  if auth.uid() is not null
    and not private.has_org_role(p_organization_id, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  select * into v_membership
  from public.organization_memberships m
  where m.id = p_supervisor_membership_id
    and m.organization_id = p_organization_id
    and m.is_active
    and m.role = 'supervisor';

  if not found then
    raise exception 'invalid supervisor membership' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.worksites w
    where w.id = p_worksite_id and w.organization_id = p_organization_id and w.is_active
  ) then
    raise exception 'invalid worksite' using errcode = '22023';
  end if;

  insert into public.supervisor_worksite_assignments (
    organization_id,
    supervisor_membership_id,
    supervisor_user_id,
    worksite_id,
    is_active
  ) values (
    p_organization_id,
    v_membership.id,
    v_membership.user_id,
    p_worksite_id,
    true
  )
  on conflict (worksite_id, supervisor_user_id) do update set
    supervisor_membership_id = excluded.supervisor_membership_id,
    is_active = true
  returning id into v_assignment_id;

  return v_assignment_id;
end;
$$;

create or replace function public.admin_revoke_supervisor_worksite(
  p_assignment_id uuid
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
begin
  select organization_id into v_org
  from public.supervisor_worksite_assignments
  where id = p_assignment_id;

  if v_org is null then
    raise exception 'assignment not found' using errcode = '22023';
  end if;
  if auth.uid() is not null
    and not private.has_org_role(v_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;

  update public.supervisor_worksite_assignments
  set is_active = false
  where id = p_assignment_id;
end;
$$;

revoke all on function public.admin_assign_supervisor_worksite(uuid, uuid, uuid) from public, anon;
grant execute on function public.admin_assign_supervisor_worksite(uuid, uuid, uuid) to authenticated, service_role;

revoke all on function public.admin_revoke_supervisor_worksite(uuid) from public, anon;
grant execute on function public.admin_revoke_supervisor_worksite(uuid) to authenticated, service_role;
`;

if (!fs.existsSync(out)) fs.mkdirSync(out, { recursive: true });

const f1 = patchFoundation(read("0001_v3_foundation.sql"));
const f2 = patchRls(read("0002_v3_rls.sql"));
const f3 = [
  stripAttendanceSummary(read("0003_v3_rpcs.sql")),
  read("0005_v3_remove_employee_from_session.sql"),
  read("0006_v3_reassign_assignment_overlap_fix.sql"),
  read("0014_v3_attendance_corrections.sql"),
  read("0015_v3_idempotency_indexes_history_pagination.sql"),
  read("0016_v3_attendance_concurrency.sql"),
].join("\n\n");
function stripPlatformAdminsTable(sql) {
  return sql.replace(
    /create table public\.platform_admins[\s\S]*?alter table public\.platform_admins enable row level security;\r?\n\r?\n/,
    "",
  );
}

function read0012ReassignOnly() {
  const sql = read("0012_v3_admin_reassign_and_membership_guard.sql");
  const idx = sql.indexOf("create or replace function private.guard_membership_owner_role");
  return (idx === -1 ? sql : sql.slice(0, idx)).trimEnd();
}

const OWNER_GUARD_TRIGGER = `
drop trigger if exists organization_memberships_guard_owner on public.organization_memberships;
create trigger organization_memberships_guard_owner
  before insert or update on public.organization_memberships
  for each row
  execute function private.guard_membership_owner_role();
`;

const f4 = [
  read("0008_v3_admin_data_purge.sql"),
  read("0009_v3_retention_purge_audit.sql"),
  stripPlatformAdminsTable(read("0011_v3_platform_admin.sql")),
  read0012ReassignOnly(),
  read("0013_v3_membership_owner_guard_platform_bypass.sql"),
  OWNER_GUARD_TRIGGER,
  SUPERVISOR_RPCS,
].join("\n\n");
const f5 = read("0004_v3_audit_storage_realtime.sql");
const f6 = [
  read("0017_v3_reporting_rpcs.sql"),
  read("0018_v3_report_monthly_marked_days_fix.sql"),
].join("\n\n");

const files = [
  ["0001_v4_foundation.sql", f1],
  ["0002_v4_rls_policies.sql", f2],
  ["0003_v4_attendance_rpcs.sql", f3],
  ["0004_v4_admin_platform.sql", f4],
  ["0005_v4_audit_storage_realtime.sql", f5],
  ["0006_v4_reporting_rpcs.sql", f6],
];

for (const [name, body] of files) {
  fs.writeFileSync(path.join(out, name), body.trimEnd() + "\n");
}
console.log("Wrote", files.map((f) => f[0]).join(", "));
