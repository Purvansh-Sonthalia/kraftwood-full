create or replace function public.factory_recycle_preview(org uuid,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; file_key uuid; page_count int;
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  select jsonb_build_object('file',f.id,'mime',f.mime,'item',i.id,'name',f.name),f.id
    into result,file_key
    from public.factory_item_attachments a join public.factory_files f on f.id=a.file_id
    join public.factory_work_items i on i.id=a.item_id join public.factory_worksites w on w.id=i.worksite_id
    where a.organization_id=org and a.id=target and a.removed_at is not null and a.purging_at is null
      and i.state='live' and w.deleted_at is null;
  if result is null then raise exception 'Recycle bin attachment unavailable'; end if;
  select pages into page_count from private.factory_diagram_uploads where organization_id=org and file_id=file_key;
  return result||jsonb_build_object('pages',page_count);
end $$;
revoke all on function public.factory_recycle_preview(uuid,uuid) from public,anon;
grant execute on function public.factory_recycle_preview(uuid,uuid) to authenticated;

create or replace function private.factory_recycle_storage_access(bucket text,object_name text)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare org uuid; file_key uuid; page_no int; manager boolean;
begin
  if bucket is distinct from 'factory-private' or auth.uid() is null
    or object_name !~ '^[a-f0-9-]{36}/[a-f0-9-]{36}(/preview/[1-9][0-9]{0,2}[.]jpg)?$' then return false; end if;
  org:=split_part(object_name,'/',1)::uuid;
  file_key:=split_part(object_name,'/',2)::uuid;
  manager:=private.factory_role(org) in ('owner','admin');
  if manager is distinct from true then return false; end if;
  if split_part(object_name,'/',3)='preview' then
    page_no:=split_part(split_part(object_name,'/',4),'.',1)::int;
    if page_no>100 then return false; end if;
  end if;
  return exists(
    select from public.factory_item_attachments a
    join public.factory_work_items i on i.id=a.item_id
    join public.factory_worksites w on w.id=i.worksite_id
    left join private.factory_diagram_uploads u on u.file_id=a.file_id
    where a.organization_id=org and a.file_id=file_key
      and (a.removed_at is not null or i.state='bin' or w.deleted_at is not null
        or a.purging_at is not null or i.purging_at is not null or w.purging_at is not null)
      and (page_no is null or page_no<=u.pages)
  );
exception when invalid_text_representation then return false;
end $$;
revoke all on function private.factory_recycle_storage_access(text,text) from public,anon;
grant execute on function private.factory_recycle_storage_access(text,text) to authenticated;
drop policy if exists factory_recycle_media_select on storage.objects;
create policy factory_recycle_media_select on storage.objects for select to authenticated
  using(private.factory_recycle_storage_access(bucket_id,name));
