create table public.inventory_evidence (
 organization_id uuid not null, id uuid not null default gen_random_uuid(), voucher_id uuid not null,
 filename text not null, mime text not null check(mime in ('application/pdf','image/jpeg','image/png','image/webp')),
 size_bytes bigint not null check(size_bytes between 1 and 26214400), uploader uuid not null default auth.uid(),
 created_at timestamptz not null default now(), confirmed_at timestamptz, removed_at timestamptz, replaces_id uuid,
 primary key(organization_id,id),
 foreign key(organization_id,voucher_id) references public.inventory_vouchers(organization_id,id),
 foreign key(organization_id,replaces_id) references public.inventory_evidence(organization_id,id)
);
alter table public.inventory_evidence enable row level security;
revoke all on public.inventory_evidence from public,anon,authenticated;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('inventory-private','inventory-private',false,26214400,array['application/pdf','image/jpeg','image/png','image/webp']);

create function private.inventory_storage_access(object_key text, writing boolean) returns boolean
language plpgsql stable security definer set search_path='' as $$
declare org uuid; key_id uuid;
begin
 if object_key !~ '^[a-f0-9-]{36}/[a-f0-9-]{36}$' then return false; end if;
 org:=split_part(object_key,'/',1)::uuid; key_id:=split_part(object_key,'/',2)::uuid;
 perform private.inventory_assert(org);
 return exists(select from public.inventory_evidence e where e.organization_id=org and e.id=key_id and e.removed_at is null
   and case when writing then e.uploader=auth.uid() and e.confirmed_at is null and e.created_at>now()-interval '1 hour'
            else e.confirmed_at is not null end);
exception when insufficient_privilege or invalid_text_representation then return false;
end $$;
create function public.inventory_gateway(org uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare drafts jsonb; draft_count bigint; low_count bigint;
begin
 perform private.inventory_assert(org);
 select count(*) into draft_count from public.inventory_vouchers v where v.organization_id=org and v.state='draft';
 select public.inventory_vouchers_page(org,'draft') into drafts;
 select count(*) into low_count from public.inventory_masters r where r.organization_id=org and r.kind='threshold' and r.active
  and (r.properties->>'min')::numeric>coalesce((select sum(b.quantity) from public.inventory_balances b
   join public.inventory_masters l on l.organization_id=org and l.id=b.location_id and l.active and l.properties->>'unavailable' is distinct from 'true'
   where b.organization_id=org and b.variant_id=r.parent_id
    and (nullif(r.properties->>'location','') is null or b.location_id=(r.properties->>'location')::uuid)),0);
 return jsonb_build_object('drafts',drafts,'draft_count',draft_count,'low_count',low_count);
end $$;
revoke all on function public.inventory_gateway(uuid) from public,anon;
grant execute on function public.inventory_gateway(uuid) to authenticated;
revoke all on function private.inventory_storage_access(text,boolean) from public,anon;
grant execute on function private.inventory_storage_access(text,boolean) to authenticated;
create policy inventory_evidence_insert on storage.objects for insert to authenticated
 with check(bucket_id='inventory-private' and private.inventory_storage_access(name,true));
create policy inventory_evidence_select on storage.objects for select to authenticated
 using(bucket_id='inventory-private' and private.inventory_storage_access(name,false));
create function public.inventory_evidence_begin(org uuid,target uuid,filename text,mime text,size_bytes bigint,replace_id uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare document uuid;
begin
 perform private.inventory_lock(org);
 if not exists(select from public.inventory_vouchers v where v.organization_id=org and v.id=target and v.state<>'cancelled')
 then raise exception 'Voucher unavailable.'; end if;
 if char_length(filename) not between 1 and 200 then raise exception 'Invalid filename.'; end if;
 if replace_id is not null and not exists(select from public.inventory_evidence e where e.organization_id=org and e.voucher_id=target
   and e.id=replace_id and e.confirmed_at is not null and e.removed_at is null) then raise exception 'The original evidence is unavailable.'; end if;
 insert into public.inventory_evidence(organization_id,voucher_id,filename,mime,size_bytes,replaces_id)
 values(org,target,filename,mime,size_bytes,replace_id) returning id into document;
 return jsonb_build_object('id',document,'path',org||'/'||document);
end $$;
create function public.inventory_evidence_finish(org uuid,target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare e public.inventory_evidence; removed public.inventory_evidence;
begin
 perform private.inventory_lock(org);
 update public.inventory_evidence a set confirmed_at=now()
 where a.organization_id=org and a.id=target and a.uploader=auth.uid() and a.confirmed_at is null and a.removed_at is null
 and exists(select from storage.objects o where o.bucket_id='inventory-private' and o.name=org||'/'||target
   and o.metadata->>'mimetype'=a.mime and (o.metadata->>'size')::bigint=a.size_bytes)
 returning * into e;
 if not found then raise exception 'Evidence upload is incomplete.'; end if;
 if e.replaces_id is null then
  perform private.inventory_audit(org,'evidence added',e.voucher_id,null,to_jsonb(e));
 else
  update public.inventory_evidence a set removed_at=now() where a.organization_id=org and a.id=e.replaces_id
    and a.voucher_id=e.voucher_id and a.removed_at is null returning * into removed;
  if not found then raise exception 'The original evidence changed during the upload.'; end if;
  perform private.inventory_audit(org,'evidence replaced',e.voucher_id,to_jsonb(removed),to_jsonb(e));
 end if;
end $$;
create function public.inventory_evidence_remove(org uuid,target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare e public.inventory_evidence;
begin
 perform private.inventory_lock(org);
 update public.inventory_evidence a set removed_at=now()
 where a.organization_id=org and a.id=target and a.removed_at is null
 returning * into e;
 if not found then raise exception 'Evidence unavailable.'; end if;
 perform private.inventory_audit(org,'evidence removed',e.voucher_id,null,to_jsonb(e));
end $$;
create function public.inventory_evidence_list(org uuid,target uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_agg(to_jsonb(e) order by e.created_at) from public.inventory_evidence e
  where e.organization_id=org and e.voucher_id=target and e.confirmed_at is not null),'[]');
end $$;

-- Report facts are one row per explicitly chosen grain. Numeric values cross
-- the JavaScript boundary as decimal strings, never binary floats.
create function public.inventory_report_facts(org uuid,source text,from_day date default null,to_day date default null,
 basis text default 'posting',scope jsonb default '{}')
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
 variant_scope uuid:=nullif(scope->>'variant_id','')::uuid; location_scope uuid:=nullif(scope->>'location_id','')::uuid;
 site_scope uuid:=nullif(scope->>'site_id','')::uuid; item_scope uuid:=nullif(scope->>'item_id','')::uuid;
 voucher_scope uuid:=nullif(scope->>'voucher_id','')::uuid;
begin
 perform private.inventory_assert(org);
 if from_day>to_day then raise exception 'Choose a valid reporting period.'; end if;
 if basis not in ('posting','document') then raise exception 'Choose a valid date basis.'; end if;
 if source='activity' then
  select jsonb_agg(to_jsonb(r)) into result from (select e.id::text as id,
    timezone('Asia/Kolkata',e.occurred_at)::date as date,e.occurred_at,p.full_name as actor,e.action,e.entity_id,e.before_data,e.after_data
    from public.inventory_events e left join public.user_profiles p on p.id=e.actor
    where e.organization_id=org and (from_day is null or e.occurred_at>=from_day::timestamp at time zone 'Asia/Kolkata')
     and (to_day is null or e.occurred_at<(to_day+1)::timestamp at time zone 'Asia/Kolkata')
    order by e.id desc limit 20001) r;
 elsif source in ('costs','movements','receipts','counts','waste','vouchers') then
  select jsonb_agg(to_jsonb(r)) into result from (
   with v as (
    select x.* from public.inventory_vouchers x
    where x.organization_id=org and x.state='posted' and (voucher_scope is null or x.id=voucher_scope)
      and (from_day is null or (case when basis='document' then x.document_date else x.posting_day end)>=from_day)
      and (to_day is null or (case when basis='document' then x.document_date else x.posting_day end)<=to_day)
   ), grains as (
    select v.id as voucher_id,0 as line_no,null::uuid as variant_id,null::uuid as location_id,null::uuid as lot_id,
     null::bigint as movement_id,null::numeric as quantity,null::numeric as amount,null::uuid as site_id,null::uuid as item_id,
     null::text as item_name,null::text as site_name,null::numeric as entered_quantity,null::text as entered_unit,
     null::numeric as supplier_amount,null::numeric as counted_quantity,null::numeric as issued_quantity,null::numeric as returned_quantity,null::numeric as opening_quantity
    from v where source='vouchers'
    union all
    select v.id,l.line_no,l.variant_id,coalesce(l.destination_id,l.source_id),null,null,
      case when source='counts' then coalesce((select sum(m.quantity) from public.inventory_movements m where m.organization_id=org and m.voucher_id=v.id and m.line_no=l.line_no),0)
           when source='waste' then l.quantity else l.quantity end,
      case when source='counts' then coalesce((select sum(m.value) from public.inventory_movements m where m.organization_id=org and m.voucher_id=v.id and m.line_no=l.line_no),0)
           when source='waste' then -coalesce((select sum(m.value) from public.inventory_movements m where m.organization_id=org and m.voucher_id=v.id and m.line_no=l.line_no),0) else l.amount end,
      l.site_id,l.item_id,null,null,l.entered_quantity,l.entered_unit,l.supplier_amount,case when source='counts' then l.quantity end,null,null,null
    from v join public.inventory_lines l on l.organization_id=org and l.voucher_id=v.id
    where (source='receipts' and v.kind in ('opening','receipt')) or (source='counts' and v.kind='count') or (source='waste' and v.kind='waste')
    union all
    select v.id,m.line_no,m.variant_id,m.location_id,m.lot_id,m.id,m.quantity,m.value,
     l.site_id,l.item_id,null,null,l.entered_quantity,l.entered_unit,l.supplier_amount,null,null,null,null
    from v join public.inventory_movements m on m.organization_id=org and m.voucher_id=v.id
    join public.inventory_lines l on l.organization_id=org and l.voucher_id=v.id and l.line_no=m.line_no
    where source='movements'
    union all
    select v.id,c.line_no,c.variant_id,m.location_id,m.lot_id,m.id,c.quantity,c.amount,
     c.site_id,c.item_id,c.item_name,c.site_name,null,null,null,null,
     case when c.returned_from is null then c.quantity else 0 end,
     case when c.returned_from is not null then -c.quantity else 0 end,null
    from v join public.inventory_costs c on c.organization_id=org and c.voucher_id=v.id
    join public.inventory_movements m on m.organization_id=org and m.id=c.movement_id
    where source='costs'
   )
   select v.id as voucher_id,v.number,v.kind as movement,v.posting_day as date,v.document_date,v.reference,v.reason,p.full_name as actor,
    v.supplier_id,s.name as supplier,g.line_no,g.movement_id::text,g.lot_id,g.variant_id,ma.name as material,ma.code as sku,
    fam.name as family,grp.name as material_group,un.code as unit,ma.properties as specifications,
    g.location_id,loc.name as location,coalesce(g.site_id,original.site_id) as site_id,coalesce(g.site_name,original.site_name,w.name) as site,
    coalesce(g.item_id,original.item_id) as item_id,coalesce(g.item_name,original.item_name,i.name) as item,
    g.quantity::text,g.amount::text,g.counted_quantity::text,g.entered_quantity::text,g.entered_unit,g.supplier_amount::text,
    g.issued_quantity::text,g.returned_quantity::text,(g.counted_quantity-g.quantity)::text as book_quantity,
    case when source='waste' then case when wl.issue_voucher_id is not null then 'Yes' else 'No' end end as already_charged,
    prior.number as original_issue,
    case when g.quantity<>0 then round(g.amount/g.quantity,6)::text end as rate,
    case when g.supplier_amount is not null and g.entered_quantity<>0 then round(g.supplier_amount/g.entered_quantity,6)::text end as supplier_rate
   from grains g join v on v.id=g.voucher_id
   left join public.user_profiles p on p.id=v.posted_by
   left join public.inventory_masters s on s.organization_id=org and s.id=v.supplier_id
   left join public.inventory_masters ma on ma.organization_id=org and ma.id=g.variant_id
   left join public.inventory_masters fam on fam.organization_id=org and fam.id=ma.parent_id
   left join public.inventory_masters grp on grp.organization_id=org and grp.id=fam.parent_id
   left join public.inventory_masters un on un.organization_id=org and un.id=(ma.properties->>'unit')::uuid
   left join public.inventory_masters loc on loc.organization_id=org and loc.id=g.location_id
   left join public.factory_worksites w on w.organization_id=org and w.id=g.site_id
   left join public.factory_work_items i on i.organization_id=org and i.id=g.item_id
   left join public.inventory_waste_links wl on source='waste' and wl.organization_id=org and wl.voucher_id=g.voucher_id and wl.line_no=g.line_no
   left join public.inventory_vouchers prior on prior.organization_id=org and prior.id=wl.issue_voucher_id
   left join lateral (select c.site_id,c.site_name,c.item_id,c.item_name from public.inventory_costs c
    where c.organization_id=org and c.voucher_id=wl.issue_voucher_id and c.line_no=wl.issue_line_no order by c.movement_id limit 1) original on true
   where (variant_scope is null or g.variant_id=variant_scope) and (location_scope is null or g.location_id=location_scope)
     and (site_scope is null or coalesce(g.site_id,original.site_id)=site_scope)
     and (item_scope is null or coalesce(g.item_id,original.item_id)=item_scope)
   order by v.posted_at desc,v.id,g.line_no,g.movement_id limit 20001
  ) r;
 elsif source in ('stock','layers','ageing','reorder') then
  select jsonb_agg(to_jsonb(r)) into result from (
   with location_paths as (
    with recursive p as (
     select x.id,x.parent_id,x.name::text as path from public.inventory_masters x
     where x.organization_id=org and x.kind='location' and x.parent_id is null
     union all select m.id,m.parent_id,p.path||' / '||m.name from public.inventory_masters m join p on p.id=m.parent_id
      where m.organization_id=org and m.kind='location'
    ) select * from p
   ), history as (
    select m.variant_id,m.location_id,case when source in ('layers','ageing') then m.lot_id end as lot_id,
      sum(m.quantity) as quantity,sum(m.value) as amount,
      coalesce(sum(m.quantity) filter(where v.posting_day<from_day),0) as opening_quantity,
      coalesce(sum(m.quantity) filter(where m.quantity>0 and (from_day is null or v.posting_day>=from_day)),0) as inward,
      coalesce(sum(-m.quantity) filter(where m.quantity<0 and (from_day is null or v.posting_day>=from_day)),0) as outward,
      coalesce(sum(-m.quantity) filter(where m.quantity<0 and v.kind in ('issue','waste') and v.posting_day>coalesce(to_day,timezone('Asia/Kolkata',now())::date)-30),0) as recent_usage
    from public.inventory_movements m join public.inventory_vouchers v on v.organization_id=org and v.id=m.voucher_id
    where m.organization_id=org and (to_day is null or v.posting_day<=to_day)
     and (variant_scope is null or m.variant_id=variant_scope) and (location_scope is null or m.location_id=location_scope)
    group by m.variant_id,m.location_id,3
   ), positions as (
    select h.* from history h where source<>'reorder'
    union all
    select rule.parent_id,nullif(rule.properties->>'location','')::uuid,null,
      coalesce(sum(h.quantity),0),coalesce(sum(h.amount),0),coalesce(sum(h.opening_quantity),0),coalesce(sum(h.inward),0),coalesce(sum(h.outward),0),coalesce(sum(h.recent_usage),0)
    from public.inventory_masters rule left join history h on h.variant_id=rule.parent_id
     and (nullif(rule.properties->>'location','') is null or h.location_id=(rule.properties->>'location')::uuid)
    where source='reorder' and rule.organization_id=org and rule.kind='threshold' and rule.active
    group by rule.id,rule.parent_id,rule.properties
   )
   select x.variant_id,ma.name as material,ma.code as sku,f.name as family,g.name as material_group,x.location_id,
    coalesce(p.path,case when x.location_id is null then 'All locations' else loc.name end) as location,
    un.code as unit,ma.properties as specifications,x.lot_id,a.label as lot,a.received_on as date,
    case when a.received_on is not null then coalesce(to_day,timezone('Asia/Kolkata',now())::date)-a.received_on end as age_days,
    x.quantity::text,x.amount::text,x.opening_quantity::text,x.inward::text,x.outward::text,x.recent_usage::text,
    (case when x.location_id is null then greatest(x.quantity-coalesce((select sum(h.quantity) from history h join public.inventory_masters lm
         on lm.organization_id=org and lm.id=h.location_id where h.variant_id=x.variant_id and (not lm.active or lm.properties->>'unavailable'='true')),0),0)
       when not loc.active or loc.properties->>'unavailable'='true' then 0 else x.quantity end)::text as available,
    t.properties->>'min' as minimum,t.properties->>'target' as reorder_target,t.properties->>'order' as minimum_order
   from positions x join public.inventory_masters ma on ma.organization_id=org and ma.id=x.variant_id
   left join public.inventory_masters f on f.organization_id=org and f.id=ma.parent_id
   left join public.inventory_masters g on g.organization_id=org and g.id=f.parent_id
   left join public.inventory_masters loc on loc.organization_id=org and loc.id=x.location_id
   left join location_paths p on p.id=x.location_id
   left join public.inventory_masters un on un.organization_id=org and un.id=(ma.properties->>'unit')::uuid
   left join public.inventory_lots a on a.organization_id=org and a.id=x.lot_id
   left join lateral (select m.properties from public.inventory_masters m where m.organization_id=org and m.kind='threshold' and m.active and m.parent_id=x.variant_id
    and (nullif(m.properties->>'location','') is not distinct from x.location_id::text or (source<>'reorder' and nullif(m.properties->>'location','') is null))
    order by (nullif(m.properties->>'location','') is not distinct from x.location_id::text) desc,m.id limit 1) t on true
   where (source not in ('layers','ageing') or x.quantity>0)
    and (variant_scope is null or x.variant_id=variant_scope) and (location_scope is null or x.location_id=location_scope)
   order by ma.name,x.variant_id,x.location_id,a.sequence limit 20001
  ) r;
 else raise exception 'Unsupported report source.';
 end if;
 if jsonb_array_length(coalesce(result,'[]'))>20000 then raise exception 'This report exceeds 20,000 detail rows. Choose a shorter reporting period.'; end if;
 return coalesce(result,'[]');
end $$;

create function public.inventory_report_views(org uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_agg(to_jsonb(r) order by r.pinned desc,r.name,r.id) from public.inventory_reports r
 where r.organization_id=org and (r.shared or r.owner_id=auth.uid())),'[]');
end $$;
create function public.inventory_save_report(org uuid,target uuid,expected int,title text,shared boolean,pinned boolean,definition jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.inventory_reports; admin boolean:=coalesce((private.inventory_membership(org)).role in ('owner','admin'),false);
begin
 perform private.inventory_lock(org);
 if jsonb_typeof(definition) is distinct from 'object' or octet_length(definition::text)>50000 then raise exception 'Invalid report definition.'; end if;
 if target is null then
  insert into public.inventory_reports(organization_id,owner_id,name,shared,pinned,definition)
  values(org,auth.uid(),trim(title),shared,pinned,definition) returning * into r;
 else
  update public.inventory_reports x set name=trim(title),shared=inventory_save_report.shared,pinned=inventory_save_report.pinned,
    definition=inventory_save_report.definition,version=x.version+1
  where x.organization_id=org and x.id=target and x.version=expected and (x.owner_id=auth.uid() or (x.shared and admin)) returning * into r;
  if not found then raise exception 'Report changed or you cannot edit it.'; end if;
 end if;
 perform private.inventory_audit(org,'report saved',r.id,null,jsonb_build_object('name',r.name,'version',r.version));
 return to_jsonb(r);
end $$;
create function public.inventory_note_export(org uuid, format text, source text, row_count int) returns void
language plpgsql security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 if format not in ('csv','xlsx','pdf') or row_count not between 0 and 20000 then raise exception 'Invalid export.'; end if;
 perform private.inventory_audit(org,'report exported',null,null,jsonb_build_object('format',format,'source',left(source,40),'rows',row_count));
end $$;
do $$
declare fn regprocedure;
begin
 for fn in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like 'inventory_%' loop
  execute format('revoke all on function %s from public,anon',fn);
  execute format('grant execute on function %s to authenticated',fn);
 end loop;
end $$;
create function public.inventory_report_fields(org uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_object_agg('attribute:'||m.id,jsonb_build_object('label',m.name,'type',m.properties->>'type'))
  from public.inventory_masters m where m.organization_id=org and m.kind='field' and m.active
  and coalesce((m.properties->>'reportable')::boolean,true)),'{}');
end $$;
revoke all on function public.inventory_report_fields(uuid) from public,anon;
grant execute on function public.inventory_report_fields(uuid) to authenticated;
create function public.inventory_get_master(org uuid,target uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 perform private.inventory_assert(org);
 select to_jsonb(m) into result from public.inventory_masters m where m.organization_id=org and m.id=target;
 if result is null then raise exception 'Master unavailable.'; end if;
 return result;
end $$;
revoke all on function public.inventory_get_master(uuid,uuid) from public,anon;
grant execute on function public.inventory_get_master(uuid,uuid) to authenticated;
