-- Keep organization owners' visibility while preventing all direct and RPC-backed writes.
create or replace function private.block_owner_writes() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  row_value jsonb;
  organization_key uuid;
begin
  if tg_op<>'INSERT' then row_value:=to_jsonb(old); end if;
  if tg_op<>'DELETE' then row_value:=coalesce(to_jsonb(new),row_value); end if;
  organization_key:=nullif(row_value->>'organization_id','')::uuid;
  if organization_key is null and tg_table_name='organizations' then
    organization_key:=nullif(row_value->>'id','')::uuid;
  end if;
  if organization_key is not null and private.factory_role(organization_key)='owner' then
    raise exception 'Organization owners have read-only access.' using errcode='42501';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;

do $$
declare table_name text;
begin
  for table_name in
    select c.relname from pg_class c
    join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relkind in ('r','p')
      and exists(select from pg_attribute a where a.attrelid=c.oid and a.attname='organization_id' and not a.attisdropped)
      and c.relname not in ('audit_logs','factory_events','inventory_events')
  loop
    execute format('drop trigger if exists owner_readonly_guard on public.%I',table_name);
    execute format('create trigger owner_readonly_guard before insert or update or delete on public.%I for each row execute function private.block_owner_writes()',table_name);
  end loop;
  drop trigger if exists owner_readonly_guard on public.organizations;
  create trigger owner_readonly_guard before update or delete on public.organizations
    for each row execute function private.block_owner_writes();
end $$;

create or replace function private.block_owner_storage_writes() returns trigger
language plpgsql security definer set search_path='' as $$
declare object_key text; organization_key uuid;
begin
  object_key:=case when tg_op='DELETE' then old.name else new.name end;
  if object_key ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/' then
    organization_key:=split_part(object_key,'/',1)::uuid;
    if private.factory_role(organization_key)='owner' then
      raise exception 'Organization owners have read-only access.' using errcode='42501';
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;

drop trigger if exists owner_readonly_storage_guard on storage.objects;
create trigger owner_readonly_storage_guard before insert or update or delete on storage.objects
  for each row execute function private.block_owner_storage_writes();

drop function public.inventory_access();
create function public.inventory_access()
returns table(id uuid,name text,operator boolean,managing boolean,read_only boolean)
language sql stable security definer set search_path='' as $$
 select o.id,o.name,true,m.role in ('owner','admin'),m.role='owner'
 from public.organizations o
 cross join lateral private.inventory_membership(o.id) m
 where m.id is not null and private.inventory_operator(o.id)
 union all
 select o.id,o.name,true,false,false
 from public.organizations o
 where o.is_active and private.is_platform_admin()
   and not exists(select from private.inventory_membership(o.id) m where m.id is not null and private.inventory_operator(o.id))
 order by 2
$$;
revoke all on function public.inventory_access() from public,anon;
grant execute on function public.inventory_access() to authenticated;
