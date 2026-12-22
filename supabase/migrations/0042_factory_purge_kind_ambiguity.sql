-- Qualify the purge kind inside SQL so it cannot collide with attachments.kind.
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
    select coalesce(array_agg(i.id),'{}') into item_ids from public.factory_work_items i where i.organization_id=org and i.worksite_id=target;
  else raise exception 'Invalid recycle kind'; end if;
  if kind in ('site','item') then
    update public.factory_work_items i set purging_at=coalesce(i.purging_at,now()) where i.id=any(item_ids);
    update public.factory_item_attachments a set purging_at=coalesce(a.purging_at,now()) where a.item_id=any(item_ids);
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
    delete from public.factory_item_attachments a where a.organization_id=org and a.id=target and a.purging_at is not null;
    delete from private.factory_diagram_uploads u where u.file_id=any(file_ids)
      and not exists(select from public.factory_item_attachments a where a.file_id=u.file_id);
  elsif kind in ('item','site') then
    if kind='item' then
      select i.worksite_id into site_id from public.factory_work_items i where i.organization_id=org and i.id=target and i.state='bin' and i.purging_at is not null;
      if site_id is null then raise exception 'Purge was not prepared'; end if;
      item_ids:=array[target];
    else
      if not exists(select from public.factory_worksites w where w.organization_id=org and w.id=target and w.deleted_at is not null and w.purging_at is not null) then raise exception 'Purge was not prepared'; end if;
      site_id:=target;
      select coalesce(array_agg(i.id),'{}') into item_ids from public.factory_work_items i where i.organization_id=org and i.worksite_id=target;
    end if;
    select coalesce(array_agg(distinct x.file_id),'{}') into file_ids from (
      select a.file_id from public.factory_item_attachments a where a.item_id=any(item_ids)
      union select u.file_id from private.factory_diagram_uploads u where u.item_id=any(item_ids)) x;
    delete from private.factory_diagram_uploads u where u.item_id=any(item_ids);
    delete from public.factory_item_status_quantities q where q.organization_id=org and q.item_id=any(item_ids);
    delete from public.factory_work_item_materials m where m.organization_id=org and m.item_id=any(item_ids);
    delete from public.factory_item_attachments a where a.organization_id=org and a.item_id=any(item_ids);
    delete from public.factory_item_sites s where s.organization_id=org and s.item_id=any(item_ids);
    if kind='site' then delete from public.factory_item_sites s where s.organization_id=org and s.worksite_id=site_id; end if;
    delete from public.factory_work_items i where i.organization_id=org and i.id=any(item_ids);
    if kind='site' then delete from public.factory_worksites w where w.id=site_id and w.organization_id=org and w.purging_at is not null; end if;
  else raise exception 'Invalid recycle kind'; end if;
  delete from public.factory_files f where f.organization_id=org and f.id=any(file_ids)
    and not exists(select from public.factory_item_attachments a where a.file_id=f.id);
  perform private.factory_log(org,'Permanently deleted recycle bin entry',target,null,jsonb_build_object('kind',kind));
  return jsonb_build_object('id',target,'kind',kind,'files',file_ids);
end $$;
revoke all on function public.factory_recycle_finish_purge(uuid,text,uuid) from public,anon;
grant execute on function public.factory_recycle_finish_purge(uuid,text,uuid) to authenticated;
