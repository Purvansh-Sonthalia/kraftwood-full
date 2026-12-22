-- Keep deleted worksites and attachments recoverable until an explicit purge.
alter table public.factory_worksites
  add column if not exists deleted_at timestamptz,
  add column if not exists deleted_by uuid;
create unique index factory_worksite_code_recycle_safe
  on public.factory_worksites(organization_id,lower(trim(code)))
  where not history_only or deleted_at is not null;
alter table public.factory_work_items
  add column if not exists binned_at timestamptz,
  add column if not exists binned_by uuid;
alter table public.factory_item_attachments
  add column if not exists removed_by uuid,
  add column if not exists purging_at timestamptz;
alter table public.factory_work_items add column if not exists purging_at timestamptz;
alter table public.factory_worksites add column if not exists purging_at timestamptz;

create or replace function private.factory_bin_stamp() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='factory_work_items' then
    if new.state is distinct from old.state then
      if new.state='bin' then new.binned_at:=now(); new.binned_by:=auth.uid();
      elsif old.state='bin' then new.binned_at:=null; new.binned_by:=null; end if;
    end if;
  elsif tg_table_name='factory_item_attachments' then
    if new.removed_at is distinct from old.removed_at then
      if new.removed_at is null then new.removed_by:=null;
      elsif old.removed_at is null then new.removed_by:=auth.uid(); end if;
    end if;
  end if;
  return new;
end $$;
create trigger factory_item_bin_stamp before update of state on public.factory_work_items
 for each row execute function private.factory_bin_stamp();
create trigger factory_attachment_bin_stamp before update of removed_at on public.factory_item_attachments
 for each row execute function private.factory_bin_stamp();

create or replace function private.factory_block_archive() returns trigger
language plpgsql set search_path='' as $$
begin
  if old.purging_at is not null and new.state is distinct from old.state then
    raise exception 'Permanent deletion is already in progress.';
  end if;
  if new.state='archive' and old.state is distinct from 'archive' then
    raise exception 'Permanently delete items from the Recycle Bin.';
  end if;
  return new;
end $$;
create trigger factory_items_must_use_recycle_bin before update of state on public.factory_work_items
 for each row execute function private.factory_block_archive();

-- Entries previously cleared by the old archive action become recoverable.
update public.factory_work_items set state='bin' where state='archive';

create or replace function public.factory_recycle_bin(org uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  select jsonb_build_object(
    'sites',coalesce((select jsonb_agg(jsonb_build_object('id',w.id,'name',w.name,'code',w.code,
      'deleted_at',w.deleted_at,'deleted_by',w.deleted_by,'purging_at',w.purging_at,
      'items',(select count(*) from public.factory_work_items i where i.worksite_id=w.id and i.organization_id=org and i.state<>'archive'))
      order by w.deleted_at desc,w.name)
      from public.factory_worksites w where w.organization_id=org and w.deleted_at is not null),'[]'),
    'items',coalesce((select jsonb_agg(to_jsonb(i)||jsonb_build_object('worksite_name',w.name,'deleted_at',i.binned_at,'deleted_by',i.binned_by,
      'balances',(select coalesce(jsonb_object_agg(q.status_id,q.units),'{}') from public.factory_item_status_quantities q where q.item_id=i.id and q.units>0))
      order by i.binned_at desc,i.id desc)
      from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
      where i.organization_id=org and i.state='bin' and w.deleted_at is null),'[]'),
    'attachments',coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'item_id',i.id,'item_name',i.name,
      'worksite_name',w.name,'kind',a.kind,'caption',a.caption,'mime',f.mime,'name',f.name,'deleted_at',a.removed_at,'deleted_by',a.removed_by,'purging_at',a.purging_at)
      order by a.removed_at desc,a.id desc)
      from public.factory_item_attachments a join public.factory_work_items i on i.id=a.item_id
      join public.factory_worksites w on w.id=i.worksite_id join public.factory_files f on f.id=a.file_id
      where a.organization_id=org and a.removed_at is not null and i.state='live' and w.deleted_at is null),'[]'))
  into result;
  perform private.factory_log(org,'Viewed recycle bin',null,null,null);
  return result;
end $$;
revoke all on function public.factory_recycle_bin(uuid) from public,anon;
grant execute on function public.factory_recycle_bin(uuid) to authenticated;

create or replace function public.factory_recycle_action(org uuid,action text,kind text,target uuid,expected_version int default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); result jsonb; parent_item_id uuid; site_id uuid;
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  if action not in ('trash','restore') or kind not in ('site','item','attachment') then raise exception 'Invalid recycle action'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if kind='site' then
    if action='trash' then
      update public.factory_worksites set deleted_at=now(),deleted_by=uid,history_only=true
        where organization_id=org and id=target and deleted_at is null and not history_only;
    else
      update public.factory_worksites set deleted_at=null,deleted_by=null,history_only=false
        where organization_id=org and id=target and deleted_at is not null and purging_at is null;
    end if;
  elsif kind='item' then
    select worksite_id into site_id from public.factory_work_items where organization_id=org and id=target;
    if site_id is null then raise exception 'Work item unavailable'; end if;
    if action='trash' then
      update public.factory_work_items set state='bin',binned_at=now(),binned_by=uid,version=version+1,updated_at=now(),updated_by=uid
       where organization_id=org and id=target and state='live' and version=expected_version
         and not exists(select from public.factory_worksites where id=site_id and deleted_at is not null);
    else
      perform 1 from public.factory_work_items where organization_id=org and id=target and state='bin'
        and version=expected_version and purging_at is null
        and not exists(select from public.factory_worksites where id=site_id and deleted_at is not null) for update;
      if not found then raise exception 'Recycle bin entry changed. Refresh and try again.'; end if;
      perform private.factory_reconcile(org,target);
      update public.factory_work_items set state='live',binned_at=null,binned_by=null,version=version+1,updated_at=now(),updated_by=uid
       where organization_id=org and id=target and state='bin' and version=expected_version and purging_at is null
         and not exists(select from public.factory_worksites where id=site_id and deleted_at is not null);
    end if;
  else
    select a.item_id,i.worksite_id into parent_item_id,site_id from public.factory_item_attachments a
      join public.factory_work_items i on i.id=a.item_id where a.organization_id=org and a.id=target;
    if parent_item_id is null then raise exception 'Attachment unavailable'; end if;
    if action='trash' then
      update public.factory_item_attachments set removed_at=now(),removed_by=uid
       where organization_id=org and id=target and removed_at is null and purging_at is null
         and exists(select from public.factory_work_items i where i.id=parent_item_id and i.state='live')
         and exists(select from public.factory_worksites w where w.id=site_id and w.deleted_at is null);
    else
      update public.factory_item_attachments set removed_at=null,removed_by=null
       where organization_id=org and id=target and removed_at is not null and purging_at is null
         and exists(select from public.factory_work_items i where i.id=parent_item_id and i.state<>'archive')
         and exists(select from public.factory_worksites w where w.id=site_id and w.deleted_at is null);
    end if;
  end if;
  if not found then raise exception 'Recycle bin entry changed. Refresh and try again.'; end if;
  if kind='attachment' then
    update public.factory_work_items set version=version+1,updated_at=now(),updated_by=uid where id=parent_item_id and organization_id=org;
  end if;
  perform private.factory_log(org,case action when 'trash' then 'Moved to recycle bin' else 'Restored from recycle bin' end,target,null,
    jsonb_build_object('kind',kind));
  return jsonb_build_object('id',target,'kind',kind,'action',action);
end $$;
revoke all on function public.factory_recycle_action(uuid,text,text,uuid,int) from public,anon;
grant execute on function public.factory_recycle_action(uuid,text,text,uuid,int) to authenticated;

create or replace function public.factory_recycle_purge(org uuid,kind text,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare file_ids uuid[]:='{}'; item_ids uuid[]:='{}'; site_id uuid; selected_item_id uuid;
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if kind='attachment' then
    select a.item_id into selected_item_id from public.factory_item_attachments a join public.factory_work_items i on i.id=a.item_id
      join public.factory_worksites w on w.id=i.worksite_id
      where a.id=target and a.organization_id=org and a.removed_at is not null and i.state='live' and w.deleted_at is null;
    if selected_item_id is null then raise exception 'Recycle bin entry changed'; end if;
    select array_agg(a.file_id) into file_ids from public.factory_item_attachments a where a.id=target;
    delete from public.factory_item_attachments a where a.id=target and a.organization_id=org and a.removed_at is not null;
  elsif kind='item' then
    select i.worksite_id into site_id from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
      where i.id=target and i.organization_id=org and i.state='bin' and w.deleted_at is null;
    if site_id is null then raise exception 'Recycle bin entry changed'; end if;
    item_ids:=array[target];
  elsif kind='site' then
    if not exists(select from public.factory_worksites w where w.id=target and w.organization_id=org and w.deleted_at is not null) then raise exception 'Recycle bin entry changed'; end if;
    site_id:=target;
    select coalesce(array_agg(i.id),'{}') into item_ids from public.factory_work_items i where i.organization_id=org and i.worksite_id=target;
  else raise exception 'Invalid recycle kind'; end if;
  if kind in ('site','item') then
    select coalesce(array_agg(distinct a.file_id),'{}') into file_ids from public.factory_item_attachments a where a.item_id=any(item_ids);
    delete from public.factory_item_status_quantities q where q.organization_id=org and q.item_id=any(item_ids);
    delete from public.factory_work_item_materials m where m.organization_id=org and m.item_id=any(item_ids);
    delete from public.factory_item_attachments a where a.organization_id=org and a.item_id=any(item_ids);
    delete from public.factory_item_sites s where s.organization_id=org and s.item_id=any(item_ids);
    delete from public.factory_work_items i where i.organization_id=org and i.id=any(item_ids);
    if kind='site' then delete from public.factory_worksites w where w.id=site_id and w.organization_id=org and w.deleted_at is not null; end if;
  end if;
  delete from public.factory_files f where f.organization_id=org and f.id=any(file_ids)
    and not exists(select from public.factory_item_attachments a where a.file_id=f.id);
  select coalesce(array_agg(x),'{}') into file_ids from unnest(file_ids) x
    where not exists(select from public.factory_item_attachments a where a.file_id=x);
  perform private.factory_log(org,'Permanently deleted recycle bin entry',target,null,jsonb_build_object('kind',kind,'files',file_ids));
  return jsonb_build_object('id',target,'kind',kind,'files',file_ids);
end $$;
revoke all on function public.factory_recycle_purge(uuid,text,uuid) from public,anon;
grant execute on function public.factory_recycle_purge(uuid,text,uuid) to authenticated;

create or replace function public.factory_recycle_prepare_purge(org uuid,kind text,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare item_ids uuid[]:='{}'; site_id uuid; files jsonb;
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if kind='attachment' then
    update public.factory_item_attachments set purging_at=coalesce(purging_at,now()) where organization_id=org and id=target and removed_at is not null and purging_at is null;
    if not found and not exists(select from public.factory_item_attachments where organization_id=org and id=target and purging_at is not null) then raise exception 'Recycle bin entry changed'; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id',f.id,'pages',coalesce(u.pages,0))),'[]') into files
      from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id
      left join private.factory_diagram_uploads u on u.file_id=f.id
      where a.id=target and not exists(select from public.factory_item_attachments x where x.file_id=f.id and x.id<>a.id);
  elsif kind='item' then
    update public.factory_work_items set purging_at=coalesce(purging_at,now()) where organization_id=org and id=target and state='bin' and purging_at is null;
    if not found and not exists(select from public.factory_work_items where organization_id=org and id=target and state='bin' and purging_at is not null) then raise exception 'Recycle bin entry changed'; end if;
    item_ids:=array[target];
  elsif kind='site' then
    update public.factory_worksites set purging_at=coalesce(purging_at,now()) where organization_id=org and id=target and deleted_at is not null and purging_at is null;
    if not found and not exists(select from public.factory_worksites where organization_id=org and id=target and deleted_at is not null and purging_at is not null) then raise exception 'Recycle bin entry changed'; end if;
    site_id:=target;
    select coalesce(array_agg(id),'{}') into item_ids from public.factory_work_items where organization_id=org and worksite_id=target;
  else raise exception 'Invalid recycle kind'; end if;
  if kind in ('site','item') then
    update public.factory_work_items set purging_at=coalesce(purging_at,now()) where id=any(item_ids);
    update public.factory_item_attachments set purging_at=coalesce(purging_at,now()) where item_id=any(item_ids);
  end if;
  if kind<>'attachment' then
    select coalesce(jsonb_agg(jsonb_build_object('id',x.file_id,'pages',coalesce(u.pages,0))),'[]') into files
      from (select a.file_id from public.factory_item_attachments a where a.item_id=any(item_ids)
            union select u.file_id from private.factory_diagram_uploads u where u.item_id=any(item_ids)) x
      left join private.factory_diagram_uploads u on u.file_id=x.file_id
      where not exists(select from public.factory_item_attachments a join public.factory_work_items i on i.id=a.item_id
        where a.file_id=x.file_id and case when $2='site' then i.worksite_id<>site_id else i.id<>target end);
  end if;
  return jsonb_build_object('files',coalesce(files,'[]'));
end $$;
revoke all on function public.factory_recycle_prepare_purge(uuid,text,uuid) from public,anon;
grant execute on function public.factory_recycle_prepare_purge(uuid,text,uuid) to authenticated;

create or replace function public.factory_recycle_finish_purge(org uuid,kind text,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare item_ids uuid[]:='{}'; site_id uuid; file_id uuid; file_ids uuid[]:='{}';
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if kind='attachment' then
    select a.file_id into file_id from public.factory_item_attachments a where a.organization_id=org and a.id=target and a.removed_at is not null and a.purging_at is not null;
    if not found then raise exception 'Purge was not prepared'; end if;
    file_ids:=array[file_id];
    delete from public.factory_item_attachments where organization_id=org and id=target and purging_at is not null;
    delete from private.factory_diagram_uploads u where u.file_id=any(file_ids)
      and not exists(select from public.factory_item_attachments a where a.file_id=u.file_id);
  elsif kind in ('item','site') then
    if kind='item' then
      select worksite_id into site_id from public.factory_work_items where organization_id=org and id=target and state='bin' and purging_at is not null;
      if site_id is null then raise exception 'Purge was not prepared'; end if;
      item_ids:=array[target];
    else
      if not exists(select from public.factory_worksites where organization_id=org and id=target and deleted_at is not null and purging_at is not null) then raise exception 'Purge was not prepared'; end if;
      site_id:=target;
      select coalesce(array_agg(id),'{}') into item_ids from public.factory_work_items where organization_id=org and worksite_id=target;
    end if;
    select coalesce(array_agg(distinct x.file_id),'{}') into file_ids from (
      select a.file_id from public.factory_item_attachments a where a.item_id=any(item_ids)
      union select u.file_id from private.factory_diagram_uploads u where u.item_id=any(item_ids)) x;
    delete from private.factory_diagram_uploads where item_id=any(item_ids);
    delete from public.factory_item_status_quantities where organization_id=org and item_id=any(item_ids);
    delete from public.factory_work_item_materials where organization_id=org and item_id=any(item_ids);
    delete from public.factory_item_attachments where organization_id=org and item_id=any(item_ids);
    delete from public.factory_item_sites where organization_id=org and item_id=any(item_ids);
    if kind='site' then delete from public.factory_item_sites where organization_id=org and worksite_id=site_id; end if;
    delete from public.factory_work_items where organization_id=org and id=any(item_ids);
    if kind='site' then delete from public.factory_worksites where id=site_id and organization_id=org and purging_at is not null; end if;
  else raise exception 'Invalid recycle kind'; end if;
  delete from public.factory_files f where f.organization_id=org and f.id=any(file_ids) and not exists(select from public.factory_item_attachments a where a.file_id=f.id);
  perform private.factory_log(org,'Permanently deleted recycle bin entry',target,null,jsonb_build_object('kind',kind));
  return jsonb_build_object('id',target,'kind',kind,'files',file_ids);
end $$;
revoke all on function public.factory_recycle_finish_purge(uuid,text,uuid) from public,anon;
grant execute on function public.factory_recycle_finish_purge(uuid,text,uuid) to authenticated;

create or replace function private.factory_storage_access(bucket text, object_name text, writing boolean)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare org uuid; file_key uuid; page_no int; uploading boolean; manager boolean;
begin
  if bucket is distinct from 'factory-private' or auth.uid() is null
    or object_name !~ '^[a-f0-9-]{36}/[a-f0-9-]{36}(/preview/[1-9][0-9]{0,2}[.]jpg)?$' then return false; end if;
  org:=split_part(object_name,'/',1)::uuid; file_key:=split_part(object_name,'/',2)::uuid;
  manager:=private.factory_role(org) in ('owner','admin');
  if manager is null then return false; end if;
  if split_part(object_name,'/',3)='preview' then
    page_no:=split_part(split_part(object_name,'/',4),'.',1)::int;
    if page_no>100 then return false; end if;
  end if;
  if not manager and page_no is null then return false; end if;
  if writing then
    if not manager then return false; end if;
    return exists(select from public.factory_item_attachments a join public.factory_work_items i on i.id=a.item_id
      join public.factory_worksites w on w.id=i.worksite_id where a.organization_id=org and a.file_id=file_key
      and (a.purging_at is not null or i.purging_at is not null or w.purging_at is not null))
      or exists(select from private.factory_diagram_uploads u join public.factory_work_items i on i.id=u.item_id
      join public.factory_worksites w on w.id=i.worksite_id where u.organization_id=org and u.file_id=file_key
      and ((u.actor_id=auth.uid() and u.pages is null and i.state='live' and w.is_active and w.completed_at is null and not w.history_only)
        or (i.purging_at is not null or w.purging_at is not null)));
  end if;
  select exists(select from private.factory_diagram_uploads u join public.factory_work_items i on i.id=u.item_id
    join public.factory_worksites w on w.id=i.worksite_id where u.organization_id=org and u.file_id=file_key
    and u.actor_id=auth.uid() and i.state='live' and w.is_active and w.completed_at is null and not w.history_only and u.pages is null) into uploading;
  if uploading then return true; end if;
  return exists(select from public.factory_item_attachments a join public.factory_work_items i on i.id=a.item_id
    join public.factory_worksites w on w.id=i.worksite_id left join private.factory_diagram_uploads u on u.file_id=a.file_id
    where a.organization_id=org and a.file_id=file_key and a.removed_at is null and i.state='live'
      and (manager or w.is_active) and not w.history_only and (page_no is null or page_no<=u.pages));
exception when invalid_text_representation then return false;
end $$;
create policy factory_recycle_media_delete on storage.objects for delete to authenticated
  using(private.factory_storage_access(bucket_id,name,true));

drop function public.factory_recycle_purge(uuid,text,uuid);
