begin;
select plan(9);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_daily_attendance'),
  'report_daily_attendance exists'
);

select ok(
  (select count(*) = 0 from information_schema.routine_privileges
   where routine_schema = 'public' and routine_name = 'report_daily_attendance'
     and grantee in ('anon', 'public') and privilege_type = 'EXECUTE'),
  'report_daily_attendance not granted to anon'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_monthly_attendance'),
  'report_monthly_attendance exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_employee_productivity'),
  'report_employee_productivity exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_worksite_productivity'),
  'report_worksite_productivity exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_missing_attendance'),
  'report_missing_attendance exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_attendance_corrections'),
  'report_attendance_corrections exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_unit_distribution'),
  'report_unit_distribution exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'report_assignment_history'),
  'report_assignment_history exists'
);

select * from finish();
rollback;
