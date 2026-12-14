-- Upload immutable originals with the caller's Supabase session.
-- Only rendered JPEG pages are readable by whitelisted supervisors.
create table private.factory_diagram_uploads (
  file_id uuid primary key,
  organization_id uuid not null,
  item_id uuid not null,
  actor_id uuid not null,
  created_at timestamptz not null default now(),
  pages int check(pages between 1 and 100),
  foreign key(item_id,organization_id) references public.factory_work_items(id,organization_id)
);
revoke all on private.factory_diagram_uploads from public,anon,authenticated;

create function public.factory_begin_diagram(org uuid,target uuid,file_key uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare path text:=org::text||'/'||file_key::text;
begin
  if not coalesce(private.factory_role(org) in ('admin','owner'),false)
    or not exists(select from public.factory_work_items i join public.worksites w on w.id=i.worksite_id
      where i.organization_id=org and i.id=target and i.state='live' and w.is_active)
  then raise exception 'Select an active work item.'; end if;
  if not exists(select from private.factory_diagram_uploads where file_id=file_key) then
    if (exists(select from public.factory_files where id=file_key)
      or exists(select from storage.objects where bucket_id='factory-private' and name=path))
      and not exists(select from public.factory_item_attachments where organization_id=org
        and item_id=target and file_id=file_key and kind='diagram' and removed_at is null)
    then raise exception 'File already exists.'; end if;
    insert into private.factory_diagram_uploads(file_id,organization_id,item_id,actor_id)
    values(file_key,org,target,auth.uid()) on conflict do nothing;
    if found then perform private.factory_log(org,'Started diagram upload',target,null,jsonb_build_object('file',file_key)); end if;
  end if;
  if not exists(select from private.factory_diagram_uploads where file_id=file_key
      and organization_id=org and item_id=target and actor_id=auth.uid())
  then raise exception 'Upload unavailable.'; end if;
  return jsonb_build_object('path',path,'stored',exists(select from storage.objects
    where bucket_id='factory-private' and name=path),'verified',(
    select jsonb_build_object('file',file_key,'size',(o.metadata->>'size')::int,'mime',o.metadata->>'mimetype')
    from storage.objects o join private.factory_diagram_uploads u on u.file_id=file_key
    where o.bucket_id='factory-private' and o.name=path and u.pages is not null));
end $$;

create function private.factory_storage_access(bucket text, object_name text, writing boolean)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare
  org uuid;
  file_key uuid;
  manager boolean;
  page_no int;
  uploading boolean;
begin
  if bucket is distinct from 'factory-private' or auth.uid() is null
    or object_name !~ '^[a-f0-9-]{36}/[a-f0-9-]{36}(/preview/[1-9][0-9]{0,2}[.]jpg)?$'
  then return false; end if;
  org:=split_part(object_name,'/',1)::uuid;
  file_key:=split_part(object_name,'/',2)::uuid;
  manager:=private.factory_role(org) in ('owner','admin');
  if manager is null or (writing and not manager) then return false; end if;
  if split_part(object_name,'/',3)='preview' then
    page_no:=split_part(split_part(object_name,'/',4),'.',1)::int;
    if page_no>100 then return false; end if;
  elsif not manager then return false; end if;
  select exists(
    select from private.factory_diagram_uploads u
    join public.factory_work_items i on i.id=u.item_id
    join public.worksites w on w.id=i.worksite_id
    where u.organization_id=org and u.file_id=file_key and u.actor_id=auth.uid()
    and i.state='live' and w.is_active and u.pages is null
  ) into uploading;
  if uploading and manager then return true; end if;
  if writing then return false; end if;
  return exists(
    select from public.factory_item_attachments a
    join public.factory_work_items i on i.id=a.item_id
    join public.worksites w on w.id=i.worksite_id
    left join private.factory_diagram_uploads u on u.file_id=a.file_id
    where a.organization_id=org and a.file_id=file_key and a.kind='diagram' and a.removed_at is null
      and i.state='live' and (manager or w.is_active) and (page_no is null or page_no<=u.pages)
  );
exception when invalid_text_representation then return false;
end $$;
revoke all on function private.factory_storage_access(text,text,boolean) from public,anon;
grant execute on function private.factory_storage_access(text,text,boolean) to authenticated;
create policy factory_diagram_insert on storage.objects for insert to authenticated
  with check(private.factory_storage_access(bucket_id,name,true));
create policy factory_diagram_select on storage.objects for select to authenticated
  using(private.factory_storage_access(bucket_id,name,false));

create function public.factory_finish_diagram(org uuid,target uuid,file_key uuid,page_count int)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  path text:=org::text||'/'||file_key::text;
  info jsonb;
  result jsonb;
  existing int;
begin
  if not coalesce(private.factory_role(org) in ('admin','owner'),false)
    or page_count is null or page_count not between 1 and 100 then raise exception 'Upload unavailable.'; end if;
  select u.pages into existing from private.factory_diagram_uploads u
    join public.factory_work_items i on i.id=u.item_id join public.worksites w on w.id=i.worksite_id
    where u.organization_id=org and u.item_id=target and u.file_id=file_key and u.actor_id=auth.uid()
      and i.state='live' and w.is_active for update of u;
  if not found or existing<>page_count then raise exception 'Upload unavailable.'; end if;
  select metadata into info from storage.objects where bucket_id='factory-private' and name=path;
  if not found or not coalesce((info->>'size')::int between 1 and 26214400,false)
    or not coalesce(info->>'mimetype' in ('image/jpeg','image/png','image/webp','image/heic','application/pdf'),false)
    or exists(select from generate_series(1,page_count) g where not exists(
      select from storage.objects where bucket_id='factory-private' and name=path||'/preview/'||g::text||'.jpg'
        and metadata->>'mimetype'='image/jpeg' and (metadata->>'size')::int>0))
  then raise exception 'Diagram upload is incomplete.'; end if;
  result:=jsonb_build_object('file',file_key,'mime',info->>'mimetype','size',(info->>'size')::int);
  if existing is null then
    update private.factory_diagram_uploads set pages=page_count where file_id=file_key;
    perform private.factory_log(org,'Upload verified',target,null,result);
  end if;
  return result;
end $$;

create function public.factory_diagram_preview(org uuid,target uuid,page_no int,thumbnail boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; page_count int; file_key uuid;
begin
  result:=public.factory_read(org,'Preview',target);
  file_key:=(result->>'file')::uuid;
  select pages into page_count from private.factory_diagram_uploads where file_id=file_key and organization_id=org;
  if page_no is null or page_no not between 1 and coalesce(page_count,100) then raise exception 'Invalid page.'; end if;
  perform private.factory_log(org,case when thumbnail then 'Requested thumbnail' else 'Requested diagram page' end,
    target,null,jsonb_build_object('page',page_no));
  return result||jsonb_build_object('pages',page_count,'can_prepare',private.factory_role(org) in ('admin','owner'));
end $$;
revoke all on function public.factory_begin_diagram(uuid,uuid,uuid),public.factory_finish_diagram(uuid,uuid,uuid,int),public.factory_diagram_preview(uuid,uuid,int,boolean) from public,anon;
grant execute on function public.factory_begin_diagram(uuid,uuid,uuid),public.factory_finish_diagram(uuid,uuid,uuid,int),public.factory_diagram_preview(uuid,uuid,int,boolean) to authenticated;
