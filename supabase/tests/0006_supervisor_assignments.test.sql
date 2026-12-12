begin;
select plan(4);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'admin_assign_supervisor_worksite'),
  'admin_assign_supervisor_worksite exists'
);

select ok(
  (select count(*) = 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'admin_revoke_supervisor_worksite'),
  'admin_revoke_supervisor_worksite exists'
);

select ok(
  (select count(*) = 0 from information_schema.routine_privileges
   where routine_schema = 'public' and routine_name = 'admin_assign_supervisor_worksite'
     and grantee in ('anon', 'public') and privilege_type = 'EXECUTE'),
  'admin_assign not granted to anon'
);

select ok(
  exists (
    select 1 from pg_constraint c
    join pg_class t on t.oid = c.conrelid
    where t.relname = 'supervisor_worksite_assignments'
      and c.contype = 'u'
      and pg_get_constraintdef(c.oid) like '%worksite_id%supervisor_user_id%'
  ),
  'unique worksite_id supervisor_user_id'
);

select * from finish();
rollback;
