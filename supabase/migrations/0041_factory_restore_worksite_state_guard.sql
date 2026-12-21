-- Match the UI rule that work items can only be restored to active, open worksites.
create or replace function public.factory_recycle_action(org uuid,action text,kind text,target uuid,expected_version int default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); parent_item_id uuid; site_id uuid;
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
    select i.worksite_id into site_id from public.factory_work_items i where i.organization_id=org and i.id=target;
    if site_id is null then raise exception 'Work item unavailable'; end if;
    if action='trash' then
      update public.factory_work_items set state='bin',binned_at=now(),binned_by=uid,version=version+1,updated_at=now(),updated_by=uid
       where organization_id=org and id=target and state='live' and version=expected_version
         and not exists(select from public.factory_worksites w where w.id=site_id and w.deleted_at is not null);
    else
      perform 1 from public.factory_work_items i where i.organization_id=org and i.id=target and i.state='bin'
        and i.version=expected_version and i.purging_at is null
        and exists(select from public.factory_worksites w where w.id=site_id and w.is_active and w.completed_at is null and w.deleted_at is null)
        for update;
      if not found then raise exception 'Recycle bin entry changed, or its worksite must be active and open. Refresh and try again.'; end if;
      perform private.factory_reconcile(org,target);
      update public.factory_work_items set state='live',binned_at=null,binned_by=null,version=version+1,updated_at=now(),updated_by=uid
       where organization_id=org and id=target and state='bin' and version=expected_version and purging_at is null
         and exists(select from public.factory_worksites w where w.id=site_id and w.is_active and w.completed_at is null and w.deleted_at is null);
    end if;
  else
    select a.item_id,i.worksite_id into parent_item_id,site_id
      from public.factory_item_attachments a
      join public.factory_work_items i on i.id=a.item_id
      where a.organization_id=org and a.id=target;
    if parent_item_id is null then raise exception 'Attachment unavailable'; end if;
    if action='trash' then
      update public.factory_item_attachments a set removed_at=now(),removed_by=uid
       where a.organization_id=org and a.id=target and a.removed_at is null and a.purging_at is null
         and exists(select from public.factory_work_items i where i.id=parent_item_id and i.state='live')
         and exists(select from public.factory_worksites w where w.id=site_id and w.deleted_at is null);
    else
      update public.factory_item_attachments a set removed_at=null,removed_by=null
       where a.organization_id=org and a.id=target and a.removed_at is not null and a.purging_at is null
         and exists(select from public.factory_work_items i where i.id=parent_item_id and i.state<>'archive')
         and exists(select from public.factory_worksites w where w.id=site_id and w.deleted_at is null);
    end if;
  end if;
  if not found then raise exception 'Recycle bin entry changed. Refresh and try again.'; end if;
  if kind='attachment' then
    update public.factory_work_items i set version=i.version+1,updated_at=now(),updated_by=uid where i.id=parent_item_id and i.organization_id=org;
  end if;
  perform private.factory_log(org,case action when 'trash' then 'Moved to recycle bin' else 'Restored from recycle bin' end,target,null,
    jsonb_build_object('kind',kind));
  return jsonb_build_object('id',target,'kind',kind,'action',action);
end $$;
revoke all on function public.factory_recycle_action(uuid,text,text,uuid,int) from public,anon;
grant execute on function public.factory_recycle_action(uuid,text,text,uuid,int) to authenticated;
