create table private.platform_backup_runs (
 id uuid primary key default gen_random_uuid(),
 actor_id uuid not null,
 purpose text not null check(purpose in ('snapshot','restore')),
 created_at timestamptz not null default clock_timestamp(),
 manifest jsonb not null default '{}'::jsonb
);
create table private.platform_backup_tables (
 run_id uuid not null references private.platform_backup_runs(id) on delete cascade,
 schema_name text not null,
 table_name text not null,
 row_count bigint not null,
 primary key(run_id,schema_name,table_name)
);
create table private.platform_backup_rows (
 run_id uuid not null references private.platform_backup_runs(id) on delete cascade,
 schema_name text not null,
 table_name text not null,
 row_number bigint not null,
 row_data jsonb not null,
 primary key(run_id,schema_name,table_name,row_number)
);
revoke all on private.platform_backup_runs,private.platform_backup_tables,private.platform_backup_rows from public,anon,authenticated;
grant select,insert,update,delete on private.platform_backup_runs,private.platform_backup_tables,private.platform_backup_rows to postgres;

create function public.platform_backup_start() returns uuid
language plpgsql security definer set search_path='' as $$
declare run_id uuid; t record; inserted bigint;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 delete from private.platform_backup_runs where created_at<clock_timestamp()-interval '24 hours';
 insert into private.platform_backup_runs(actor_id,purpose) values(auth.uid(),'snapshot') returning id into run_id;
 for t in select schemaname,tablename from pg_catalog.pg_tables
  where schemaname in ('public','private') and tablename not in ('platform_backup_runs','platform_backup_tables','platform_backup_rows')
  order by schemaname,tablename
 loop
  execute format('insert into private.platform_backup_rows(run_id,schema_name,table_name,row_number,row_data) select $1,$2,$3,row_number() over(order by to_jsonb(r)::text),to_jsonb(r) from %I.%I r',t.schemaname,t.tablename)
   using run_id,t.schemaname,t.tablename;
  get diagnostics inserted = row_count;
  insert into private.platform_backup_tables values(run_id,t.schemaname,t.tablename,inserted);
 end loop;
 return run_id;
end $$;

create function public.platform_backup_manifest(p_run_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 if not exists(select from private.platform_backup_runs r where r.id=p_run_id and r.actor_id=auth.uid() and r.purpose='snapshot') then
  raise exception 'Backup snapshot is unavailable.' using errcode='42501';
 end if;
 return coalesce((select jsonb_agg(jsonb_build_object('schema',t.schema_name,'table',t.table_name,'rows',t.row_count) order by t.schema_name,t.table_name)
  from private.platform_backup_tables t where t.run_id=p_run_id),'[]'::jsonb);
end $$;

create function public.platform_backup_page(p_run_id uuid,p_schema text,p_table text,p_offset bigint,p_limit integer default 250) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 if p_offset<0 or p_limit not between 1 and 500 or not exists(select from private.platform_backup_tables t
   where t.run_id=p_run_id and t.schema_name=p_schema and t.table_name=p_table) then
  raise exception 'Invalid backup page.';
 end if;
 -- Return each row as text so browser JSON parsing cannot round large bigint/numeric values.
 select coalesce(jsonb_agg(to_jsonb(x.row_data::text) order by x.row_number),'[]'::jsonb) into result
 from (select r.row_data,r.row_number from private.platform_backup_rows r
  where r.run_id=p_run_id and r.schema_name=p_schema and r.table_name=p_table
  order by r.row_number offset p_offset limit p_limit) x;
 return result;
end $$;

create function public.platform_backup_storage_manifest(p_offset bigint default 0,p_limit integer default 500) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 if p_offset<0 or p_limit not between 1 and 500 then raise exception 'Invalid Storage manifest page.'; end if;
 return jsonb_build_object(
  'buckets',(select coalesce(jsonb_agg(to_jsonb(b) order by b.id),'[]'::jsonb) from storage.buckets b),
  'objects',(select coalesce(jsonb_agg(to_jsonb(x) order by x.bucket_id,x.name),'[]'::jsonb) from
   (select o.* from storage.objects o order by o.bucket_id,o.name offset p_offset limit p_limit) x)
 );
end $$;

create function public.platform_backup_snapshot_time(p_run_id uuid) returns timestamptz
language plpgsql stable security definer set search_path='' as $$
declare snapshot_time timestamptz;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 select r.created_at into snapshot_time from private.platform_backup_runs r where r.id=p_run_id and r.actor_id=auth.uid() and r.purpose='snapshot';
 if snapshot_time is null then raise exception 'Backup snapshot is unavailable.' using errcode='42501'; end if;
 return snapshot_time;
end $$;

create function public.platform_backup_restore_start(p_tables jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare run_id uuid; actual jsonb; expected jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 if jsonb_typeof(p_tables)<>'array' or jsonb_array_length(p_tables)>1000 then raise exception 'Invalid backup table manifest.'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('schema',schemaname,'table',tablename) order by schemaname,tablename),'[]'::jsonb) into actual
 from pg_catalog.pg_tables where schemaname in ('public','private') and tablename not in ('platform_backup_runs','platform_backup_tables','platform_backup_rows');
 select coalesce(jsonb_agg(jsonb_build_object('schema',x.schema_name,'table',x.table_name) order by x.schema_name,x.table_name),'[]'::jsonb) into expected
 from (select distinct value->>'schema' schema_name,value->>'table' table_name from jsonb_array_elements(p_tables)) x;
 if actual is distinct from expected then raise exception 'Backup tables do not match this application schema. Use a backup from the same app version.'; end if;
 delete from private.platform_backup_runs where created_at<clock_timestamp()-interval '24 hours';
 insert into private.platform_backup_runs(actor_id,purpose,manifest) values(auth.uid(),'restore',p_tables) returning id into run_id;
 return run_id;
end $$;

create function public.platform_backup_restore_append(p_run_id uuid,p_schema text,p_table text,p_offset bigint,p_rows jsonb) returns integer
language plpgsql security definer set search_path='' as $$
declare added integer;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>250 or p_offset<0 or
  not exists(select from private.platform_backup_runs r where r.id=p_run_id and r.actor_id=auth.uid() and r.purpose='restore') or
  not exists(select from private.platform_backup_runs r,jsonb_array_elements(r.manifest) t
    where r.id=p_run_id and t.value->>'schema'=p_schema and t.value->>'table'=p_table) then
  raise exception 'Invalid restore data.';
 end if;
 if p_offset<>(select count(*) from private.platform_backup_rows r where r.run_id=p_run_id and r.schema_name=p_schema and r.table_name=p_table) then
  raise exception 'Restore pages must be uploaded in order.';
 end if;
 insert into private.platform_backup_rows(run_id,schema_name,table_name,row_number,row_data)
 select p_run_id,p_schema,p_table,p_offset+x.ordinality,x.value::text::jsonb
 from jsonb_array_elements_text(p_rows) with ordinality x(value,ordinality);
 get diagnostics added=row_count;
 return added;
end $$;

create function public.platform_backup_restore_finish(p_run_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare t record; fk record; all_tables text; seq text; max_value bigint;
 invalid_reference boolean;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 if not exists(select from private.platform_backup_runs r where r.id=p_run_id and r.actor_id=auth.uid() and r.purpose='restore') then
  raise exception 'Restore session is unavailable.' using errcode='42501';
 end if;
 if exists(select from private.platform_backup_runs r,jsonb_array_elements(r.manifest) x where r.id=p_run_id and
   (select count(*) from private.platform_backup_rows d where d.run_id=p_run_id and d.schema_name=x.value->>'schema' and d.table_name=x.value->>'table')<>coalesce((x.value->>'rows')::bigint,-1)) then
  raise exception 'Backup data is incomplete; no live data was changed.';
 end if;
 select string_agg(format('%I.%I',schemaname,tablename),',') into all_tables from pg_catalog.pg_tables
  where schemaname in ('public','private') and tablename not in ('platform_backup_runs','platform_backup_tables','platform_backup_rows');
 if all_tables is not null then execute 'truncate table '||all_tables||' restart identity cascade'; end if;
 perform set_config('session_replication_role','replica',true);
 -- FK triggers are disabled for this transaction; restore each table directly, then validate every FK below.
 for t in select schemaname schema_name,tablename table_name from pg_catalog.pg_tables
   where schemaname in ('public','private') and tablename not in ('platform_backup_runs','platform_backup_tables','platform_backup_rows')
   order by schemaname,tablename
 loop
  execute format('insert into %I.%I overriding system value select (jsonb_populate_record(null::%I.%I,d.row_data)).* from private.platform_backup_rows d where d.run_id=$1 and d.schema_name=$2 and d.table_name=$3 order by d.row_number',t.schema_name,t.table_name,t.schema_name,t.table_name)
   using p_run_id,t.schema_name,t.table_name;
 end loop;
 perform set_config('session_replication_role','origin',true);
 for fk in select c.conname,cs.nspname child_schema,child.relname child_table,ps.nspname parent_schema,parent.relname parent_table,
   string_agg(format('c.%I = p.%I',ca.attname,pa.attname),' and ' order by child_key.ord) join_sql,
   string_agg(format('c.%I is not null',ca.attname),' and ' order by child_key.ord) required_sql
  from pg_catalog.pg_constraint c
  join pg_catalog.pg_class child on child.oid=c.conrelid join pg_catalog.pg_namespace cs on cs.oid=child.relnamespace
  join pg_catalog.pg_class parent on parent.oid=c.confrelid join pg_catalog.pg_namespace ps on ps.oid=parent.relnamespace
  cross join lateral unnest(c.conkey) with ordinality child_key(attnum,ord)
  join lateral unnest(c.confkey) with ordinality parent_key(attnum,ord) on parent_key.ord=child_key.ord
  join pg_catalog.pg_attribute ca on ca.attrelid=child.oid and ca.attnum=child_key.attnum
  join pg_catalog.pg_attribute pa on pa.attrelid=parent.oid and pa.attnum=parent_key.attnum
  where c.contype='f' and cs.nspname in ('public','private') and ps.nspname in ('public','private','auth')
  group by c.conname,cs.nspname,child.relname,ps.nspname,parent.relname
 loop
  execute format('select exists(select from %I.%I c where %s and not exists(select from %I.%I p where %s))',
   fk.child_schema,fk.child_table,fk.required_sql,fk.parent_schema,fk.parent_table,fk.join_sql) into invalid_reference;
  if invalid_reference then
   raise exception 'Restored data violates foreign key %.% (%). Check that referenced application and Auth accounts still exist.',fk.child_schema,fk.child_table,fk.conname;
  end if;
 end loop;
 for t in select n.nspname schema_name,c.relname table_name,a.attname column_name
   from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace
   join pg_catalog.pg_attribute a on a.attrelid=c.oid and a.attnum>0 and not a.attisdropped
   where n.nspname in ('public','private') and c.relkind='r'
    and (a.attidentity<>'' or pg_catalog.pg_get_expr((select d.adbin from pg_catalog.pg_attrdef d where d.adrelid=c.oid and d.adnum=a.attnum),c.oid) like 'nextval(%')
 loop
  seq:=pg_catalog.pg_get_serial_sequence(format('%I.%I',t.schema_name,t.table_name),t.column_name);
  if seq is not null then
   execute format('select max(%I)::bigint from %I.%I',t.column_name,t.schema_name,t.table_name) into max_value;
   if max_value is null then perform pg_catalog.setval(seq,1,false); else perform pg_catalog.setval(seq,max_value,true); end if;
  end if;
 end loop;
 delete from private.platform_backup_runs where id=p_run_id;
end $$;

create function public.platform_backup_discard(p_run_id uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 delete from private.platform_backup_runs where id=p_run_id and actor_id=auth.uid();
end $$;

grant execute on function public.platform_backup_start() to authenticated;
grant execute on function public.platform_backup_manifest(uuid) to authenticated;
grant execute on function public.platform_backup_page(uuid,text,text,bigint,integer) to authenticated;
grant execute on function public.platform_backup_storage_manifest(bigint,integer) to authenticated;
grant execute on function public.platform_backup_snapshot_time(uuid) to authenticated;
grant execute on function public.platform_backup_restore_start(jsonb) to authenticated;
grant execute on function public.platform_backup_restore_append(uuid,text,text,bigint,jsonb) to authenticated;
grant execute on function public.platform_backup_restore_finish(uuid) to authenticated;
grant execute on function public.platform_backup_discard(uuid) to authenticated;
revoke all on function public.platform_backup_start() from public,anon;
revoke all on function public.platform_backup_manifest(uuid) from public,anon;
revoke all on function public.platform_backup_page(uuid,text,text,bigint,integer) from public,anon;
revoke all on function public.platform_backup_storage_manifest(bigint,integer) from public,anon;
revoke all on function public.platform_backup_snapshot_time(uuid) from public,anon;
revoke all on function public.platform_backup_restore_start(jsonb) from public,anon;
revoke all on function public.platform_backup_restore_append(uuid,text,text,bigint,jsonb) from public,anon;
revoke all on function public.platform_backup_restore_finish(uuid) from public,anon;
revoke all on function public.platform_backup_discard(uuid) from public,anon;

create policy platform_backup_storage_read on storage.objects for select to authenticated
 using(private.is_platform_admin());
create policy platform_backup_storage_insert on storage.objects for insert to authenticated
 with check(private.is_platform_admin());
create policy platform_backup_storage_update on storage.objects for update to authenticated
 using(private.is_platform_admin()) with check(private.is_platform_admin());
create policy platform_backup_storage_delete on storage.objects for delete to authenticated
 using(private.is_platform_admin());
create policy platform_backup_bucket_read on storage.buckets for select to authenticated
 using(private.is_platform_admin());
create policy platform_backup_bucket_insert on storage.buckets for insert to authenticated
 with check(private.is_platform_admin());
create policy platform_backup_bucket_update on storage.buckets for update to authenticated
 using(private.is_platform_admin()) with check(private.is_platform_admin());
create policy platform_backup_bucket_delete on storage.buckets for delete to authenticated
 using(private.is_platform_admin());
