begin;
select plan(5);

-- Anonymous role must not read tenant organizations when RLS is enabled.
set local role anon;
select is_empty(
  $$ select 1 from public.organizations limit 1 $$,
  'anon cannot read organizations'
);

reset role;

-- Attendance tables must not grant direct write to authenticated clients.
select ok(
  not has_table_privilege('authenticated', 'public.attendance_sessions', 'INSERT'),
  'authenticated cannot insert attendance_sessions directly'
);

select ok(
  not has_table_privilege('authenticated', 'public.attendance_records', 'INSERT'),
  'authenticated cannot insert attendance_records directly'
);

select ok(
  to_regclass('public.shift_definitions') is null,
  'v3 schema has no shift_definitions table'
);

select * from finish();
rollback;
