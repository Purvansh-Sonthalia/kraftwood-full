-- Avoid PL/pgSQL resolving the item_id column against the local item_id variable.
create or replace function public.factory_recycle_purge(org uuid,kind text,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare file_ids uuid[]:='{}'; item_ids uuid[]:='{}'; site_id uuid; selected_item_id uuid;
begin
  if private.factory_role(org) is distinct from 'owner' and private.factory_role(org) is distinct from 'admin' then raise exception 'Access denied'; end if;
  perform pg_advisory_xact_lock(hashtextextended(org::text,0));
  if kind='attachment' then
    select a.item_id into selected_item_id
      from public.factory_item_attachments a
      join public.factory_work_items i on i.id=a.item_id
      join public.factory_worksites w on w.id=i.worksite_id
      where a.id=target and a.organization_id=org and a.removed_at is not null and i.state='live' and w.deleted_at is null;
    if selected_item_id is null then raise exception 'Recycle bin entry changed'; end if;
    select array_agg(a.file_id) into file_ids from public.factory_item_attachments a where a.id=target;
    delete from public.factory_item_attachments a where a.id=target and a.organization_id=org and a.removed_at is not null;
  elsif kind='item' then
    select i.worksite_id into site_id
      from public.factory_work_items i join public.factory_worksites w on w.id=i.worksite_id
      where i.id=target and i.organization_id=org and i.state='bin' and w.deleted_at is null;
    if site_id is null then raise exception 'Recycle bin entry changed'; end if;
    item_ids:=array[target];
  elsif kind='site' then
    if not exists(select from public.factory_worksites w where w.id=target and w.organization_id=org and w.deleted_at is not null) then raise exception 'Recycle bin entry changed'; end if;
    site_id:=target;
    select coalesce(array_agg(i.id),'{}') into item_ids from public.factory_work_items i where i.organization_id=org and i.worksite_id=target;
  else raise exception 'Invalid recycle kind'; end if;
  if kind in ('site','item') then
    select coalesce(array_agg(distinct a.file_id),'{}') into file_ids
      from public.factory_item_attachments a where a.item_id=any(item_ids);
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
