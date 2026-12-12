begin;
select plan(3);

-- correct_attendance_item must not be executable anonymously.
select ok(
  (
    select count(*) = 0
    from information_schema.routine_privileges
    where routine_schema = 'public'
      and routine_name = 'correct_attendance_item'
      and grantee in ('anon', 'public')
      and privilege_type = 'EXECUTE'
  ),
  'correct_attendance_item is not granted to anon/public'
);

-- attendance_records exposes correction columns.
select has_column('public', 'attendance_records', 'corrected_at', 'corrected_at column exists');
select has_column('public', 'attendance_records', 'last_corrected_by', 'last_corrected_by column exists');

select * from finish();
rollback;
