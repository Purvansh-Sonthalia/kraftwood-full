begin;
select plan(2);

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

select * from finish();
rollback;
