begin;
select plan(6);

select has_column(
  'public',
  'attendance_records',
  'row_version',
  'row_version column exists on attendance_records'
);

select ok(
  (
    select count(*) = 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'save_attendance_item'
      and pg_get_function_identity_arguments(p.oid) like '%bigint%'
      and pg_get_function_identity_arguments(p.oid) like '%timestamp with time zone%'
  ),
  'save_attendance_item accepts version concurrency arguments'
);

select ok(
  (
    select count(*) = 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'correct_attendance_item'
      and pg_get_function_identity_arguments(p.oid) like '%bigint%'
  ),
  'correct_attendance_item accepts version concurrency arguments'
);

select ok(
  (
    select count(*) = 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    join pg_type t on t.oid = p.prorettype
    where n.nspname = 'public'
      and p.proname = 'get_session_workers'
  ),
  'get_session_workers exists after concurrency migration'
);

select has_column(
  'public',
  'attendance_records',
  'updated_at',
  'updated_at still present for concurrency tokens'
);

select ok(
  (
    select count(*) = 1
    from pg_trigger
    where tgname = 'attendance_records_updated'
      and tgrelid = 'public.attendance_records'::regclass
  ),
  'attendance_records_updated trigger exists'
);

select * from finish();
rollback;
