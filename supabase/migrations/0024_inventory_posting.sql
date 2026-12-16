create function public.inventory_save_draft(org uuid,target uuid,expected int,body jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare v public.inventory_vouchers; l jsonb; n int:=0; m public.inventory_masters; u public.inventory_masters;
 variant uuid; qty numeric; factor numeric; input_unit text; material_value numeric; freight numeric;
 method text; denominator numeric; remaining numeric; amount_delta numeric; line public.inventory_lines; preset public.inventory_masters;
begin
 perform private.inventory_lock(org);
 if jsonb_typeof(body->'lines') is distinct from 'array' or jsonb_array_length(body->'lines') not between 1 and 100
   or octet_length(body::text)>250000 then raise exception 'Enter between 1 and 100 voucher lines.'; end if;
 if target is not null then
  select * into v from public.inventory_vouchers where organization_id=org and id=target;
  if not found or v.version is distinct from expected or v.state<>'draft' then raise exception 'Draft changed. Reload and retry.'; end if;
  delete from public.inventory_lines where organization_id=org and voucher_id=target;
 else
  insert into public.inventory_vouchers(organization_id,kind,created_by) values(org,body->>'kind',auth.uid()) returning id into target;
 end if;
 if body->>'kind'='reversal' or body->>'kind' is null then raise exception 'Use the reversal action on the posted voucher.'; end if;
 if nullif(body->>'preset_id','') is not null then
  preset:=private.inventory_master(org,(body->>'preset_id')::uuid,'preset');
  if preset.properties->>'movement' is distinct from body->>'kind' then raise exception 'The preset does not match the voucher type.'; end if;
  if preset.properties->>'require_reference'='true' and nullif(trim(body->>'reference'),'') is null then raise exception 'The preset requires a document reference.'; end if;
 end if;
 update public.inventory_vouchers set kind=body->>'kind',document_date=nullif(body->>'document_date','')::date,
  reason=nullif(trim(body->>'reason'),''),supplier_id=nullif(body->>'supplier_id','')::uuid,reference=nullif(trim(body->>'reference'),''),
  series=nullif(body->>'series',''),notes=body->>'notes',details=(body-'lines')||jsonb_build_object('saved_at',clock_timestamp()),version=coalesce(v.version,0)+1
 where organization_id=org and id=target returning * into v;
 if v.supplier_id is not null then perform private.inventory_master(org,v.supplier_id,'supplier'); end if;
 if v.series is not null and not exists(select from public.inventory_masters s where s.organization_id=org and s.kind='series' and s.code=v.series and s.active)
 then raise exception 'Choose an active numbering series.'; end if;
 for l in select value from jsonb_array_elements(body->'lines') loop
  n:=n+1;
  variant:=(l->>'variant_id')::uuid;
  m:=private.inventory_master(org,variant,'variant',v.kind in ('opening','receipt','issue','transfer') );
  u:=private.inventory_master(org,(m.properties->>'unit')::uuid,'unit',false);
  input_unit:=coalesce(nullif(l->>'unit',''),u.code,u.name);
  factor:=case when input_unit=coalesce(u.code,u.name) then 1 else (m.properties->'conversions'->>input_unit)::numeric end;
  if factor is null or factor<=0 or (v.kind='count' and factor<>1) then raise exception 'Line %: choose a valid unit; counts use the base unit.',n; end if;
  qty:=(l->>'quantity')::numeric;
  if qty is null or qty::text in ('NaN','Infinity','-Infinity') or qty<0 or (v.kind<>'count' and qty=0) or qty*factor>1000000000000
   or round(qty*factor,coalesce((m.properties->>'precision')::int,0))<>qty*factor
  then raise exception 'Line %: enter a valid quantity for this unit.',n; end if;
  material_value:=coalesce(nullif(l->>'amount','')::numeric,
   nullif(l->>'rate','')::numeric*case when v.kind='count' then 1 else qty end);
  if material_value is not null and (material_value::text in ('NaN','Infinity','-Infinity') or material_value<0 or material_value>1000000000000)
  then raise exception 'Line %: enter a valid material value.',n; end if;
  if (v.kind in ('opening','receipt') or (v.kind='count' and material_value is not null))
    and (material_value is null or (material_value=0 and coalesce(nullif(trim(l->>'reason'),''),v.reason) is null))
  then raise exception 'Line %: enter a cost, or confirm zero with a reason.',n; end if;
  insert into public.inventory_lines values(org,target,n,variant,nullif(l->>'source_id','')::uuid,nullif(l->>'destination_id','')::uuid,
   qty,input_unit,factor,qty*factor,round(material_value,6),round(material_value,6),nullif(trim(l->>'lot_label'),''),nullif(l->>'received_on','')::date,nullif(l->>'count_version','')::bigint,
   nullif(l->>'item_id','')::uuid,nullif(l->>'site_id','')::uuid,nullif(l->>'linked_voucher_id','')::uuid,nullif(l->>'linked_line_no','')::int,
   nullif(trim(l->>'reason'),''));
 end loop;
 freight:=coalesce(nullif(body->>'freight','')::numeric,0);
 if freight::text in ('NaN','Infinity','-Infinity') or freight<0 or freight>1000000000000 then raise exception 'Invalid additional cost.'; end if;
 if freight>0 then
  if v.kind<>'receipt' then raise exception 'Additional cost applies to receipts.'; end if;
  method:=coalesce(body->>'allocation','value');
  if method='quantity' then
   if (select count(distinct m.properties->>'unit') from public.inventory_lines l join public.inventory_masters m on m.organization_id=l.organization_id and m.id=l.variant_id
      where l.organization_id=org and l.voucher_id=target)<>1 then raise exception 'Allocate by quantity only for matching base units.'; end if;
  elsif method not in ('value','manual') then raise exception 'Invalid cost allocation method.'; end if;
  select sum(case when method='quantity' then x.quantity else x.supplier_amount end) into denominator
   from public.inventory_lines x where x.organization_id=org and x.voucher_id=target;
  if method<>'manual' and denominator<=0 then raise exception 'Choose a different allocation method for zero-value stock.'; end if;
  remaining:=round(freight,6);
  for line in select * from public.inventory_lines x where x.organization_id=org and x.voucher_id=target order by x.line_no loop
   amount_delta:=case when method='manual' then coalesce(nullif(body->'lines'->(line.line_no-1)->>'freight_share','')::numeric,0)
     when line.line_no=n then remaining else least(remaining,round(freight*(case when method='quantity' then line.quantity else line.supplier_amount end)/denominator,6)) end;
   if amount_delta::text in ('NaN','Infinity','-Infinity') or amount_delta<0 or amount_delta>remaining then raise exception 'Additional cost shares must match the total.'; end if;
   remaining:=remaining-amount_delta;
   update public.inventory_lines x set amount=x.supplier_amount+amount_delta where x.organization_id=org and x.voucher_id=target and x.line_no=line.line_no;
  end loop;
  if remaining<>0 then raise exception 'Additional cost shares must match the total.'; end if;
 end if;
 perform private.inventory_audit(org,'draft saved',target,null,jsonb_build_object('version',v.version,'kind',v.kind));
 return to_jsonb(v);
end $$;

create function private.inventory_location(org uuid, target uuid, available boolean, require_active boolean default true) returns void
language plpgsql stable security definer set search_path='' as $$
declare m public.inventory_masters:=private.inventory_master(org,target,'location',require_active);
begin
 if require_active and not coalesce((m.properties->>'posting')::boolean,false) then raise exception 'Select a posting location.'; end if;
 if available and coalesce((m.properties->>'unavailable')::boolean,false) then raise exception 'This location is unavailable for issues.'; end if;
end $$;
create function private.inventory_leg(org uuid, voucher uuid, line int, variant uuid, lot uuid, location uuid, qty numeric, cost numeric) returns bigint
language plpgsql set search_path='' as $$
declare movement bigint;
begin
 if qty=0 then raise exception 'A stock movement must have a nonzero quantity.'; end if;
 update public.inventory_lot_stock s set quantity=s.quantity+qty,value=s.value+cost
 where s.organization_id=org and s.lot_id=lot and s.location_id=location
 and s.quantity+qty>=0 and s.value+cost>=0 and (s.quantity+qty<>0 or s.value+cost=0);
 if not found then
  if qty<0 then raise exception 'Insufficient stock or dependent stock movements.'; end if;
  insert into public.inventory_lot_stock values(org,lot,location,qty,cost);
 end if;
 update public.inventory_balances b set quantity=b.quantity+qty,value=b.value+cost,version=b.version+1
 where b.organization_id=org and b.variant_id=variant and b.location_id=location;
 if not found then insert into public.inventory_balances values(org,variant,location,qty,cost,1); end if;
 insert into public.inventory_movements(organization_id,voucher_id,line_no,lot_id,location_id,variant_id,quantity,value)
 values(org,voucher,line,lot,location,variant,qty,cost) returning id into movement;
 return movement;
end $$;

create function private.inventory_post_locked(org uuid,target uuid,expected int,request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare v public.inventory_vouchers; l public.inventory_lines; settings public.inventory_settings; existing public.inventory_requests;
 w public.factory_worksites; i public.factory_work_items; b public.inventory_balances;
 r record; original record; lot uuid; movement bigint; remaining numeric; portion numeric; cost numeric;
 polarity int; dst uuid; job_site uuid; site_label text; job_label text; related public.inventory_vouchers;
 seq bigint; series_code text; result jsonb; request_body jsonb:=jsonb_build_array('post',target,expected);
 today date:=timezone('Asia/Kolkata',now())::date; used numeric; waste_qty numeric; anchor uuid; warnings jsonb:='[]';
begin
 if request_id is null then raise exception 'Request ID is required.'; end if;
 select * into existing from public.inventory_requests x where x.organization_id=org and x.request_id=inventory_post_locked.request_id;
 if found then
  if existing.actor<>auth.uid() or existing.payload<>request_body then raise exception 'Request ID was already used.'; end if;
  return existing.result;
 end if;
 select * into v from public.inventory_vouchers where organization_id=org and id=target;
 if not found or v.state<>'draft' or v.version is distinct from expected then raise exception 'Draft changed. Reload and retry.'; end if;
 select * into settings from public.inventory_settings where organization_id=org;
 if settings.closed_through>=today then raise exception 'This inventory period is closed.'; end if;
 if v.kind='opening' and settings.opening_closed then raise exception 'Opening stock is closed. Use a receipt or adjustment.'; end if;
 if v.kind='receipt' and v.supplier_id is not null and v.reference is not null and exists(
   select from public.inventory_vouchers d where d.organization_id=org and d.state='posted' and d.kind='receipt'
    and d.supplier_id=v.supplier_id and lower(d.reference)=lower(v.reference))
 then
   warnings:=jsonb_build_array('A receipt already uses this supplier reference.');
   if not coalesce((v.details->>'confirm_duplicate')::boolean,false) then raise exception 'Supplier reference already received. Confirm a partial receipt before posting.'; end if;
 end if;
 for l in select * from public.inventory_lines x where x.organization_id=org and x.voucher_id=target order by x.line_no loop
  job_site:=null; site_label:=null; job_label:=null; remaining:=l.quantity; dst:=l.destination_id; anchor:=null;
  perform private.inventory_master(org,l.variant_id,'variant',v.kind in ('opening','receipt','issue','transfer'));
  if v.kind in ('issue','waste') and coalesce(l.item_id,l.site_id) is not null and l.linked_voucher_id is null then
   if l.item_id is not null then
    select * into i from public.factory_work_items where organization_id=org and id=l.item_id and state='live';
    if not found or l.site_id is null or l.site_id<>i.worksite_id then raise exception 'Line %: work item has moved or is no longer eligible.',l.line_no; end if;
    job_label:=i.name;
   end if;
   select * into w from public.factory_worksites where organization_id=org and id=l.site_id and is_active and not history_only and completed_at is null;
   if not found then raise exception 'Line %: worksite is unavailable.',l.line_no; end if;
   job_site:=w.id; site_label:=w.name;
  elsif v.kind not in ('issue','waste') and coalesce(l.item_id,l.site_id) is not null then
   raise exception 'Line %: this movement does not accept a job target.',l.line_no;
  end if;
  if l.linked_voucher_id is not null then
   select * into related from public.inventory_vouchers x where x.organization_id=org and x.id=l.linked_voucher_id and x.state='posted';
   if not found or exists(select from public.inventory_vouchers x where x.organization_id=org and x.reverses_id=l.linked_voucher_id and x.state='posted')
   then raise exception 'Line %: the original voucher is unavailable.',l.line_no; end if;
   if not exists(select from public.inventory_lines x where x.organization_id=org and x.voucher_id=l.linked_voucher_id
    and x.line_no=l.linked_line_no and x.variant_id=l.variant_id) then raise exception 'Line %: the linked stock variant does not match.',l.line_no; end if;
  end if;
  if v.kind='count' then
   perform private.inventory_location(org,l.source_id,false);
   select * into b from public.inventory_balances x where x.organization_id=org and x.variant_id=l.variant_id and x.location_id=l.source_id;
   if coalesce(b.version,0) is distinct from l.count_version then raise exception 'Line %: stock changed since the count. Review again.',l.line_no; end if;
   if nullif(coalesce(l.reason,v.reason),'') is null then raise exception 'Line %: enter a count reason.',l.line_no; end if;
   remaining:=l.quantity-coalesce(b.quantity,0); dst:=l.source_id;
   if l.lot_label is not null then
    if remaining>=0 then raise exception 'Line %: select a stock layer only for a shortage.',l.line_no; end if;
    anchor:=l.lot_label::uuid;
    if not exists(select from public.inventory_lot_stock q join public.inventory_lots a on a.organization_id=q.organization_id and a.id=q.lot_id
     where q.organization_id=org and q.location_id=l.source_id and a.variant_id=l.variant_id and a.id=anchor and q.quantity>0)
    then raise exception 'Line %: the selected layer is no longer available at this location.',l.line_no; end if;
   end if;
   if remaining=0 then continue; end if;
  end if;
  if v.kind in ('opening','receipt') or (v.kind='count' and remaining>0) then
   perform private.inventory_location(org,dst,false);
   if l.amount is null or (l.amount=0 and nullif(coalesce(l.reason,v.reason),'') is null) then raise exception 'Line %: enter an approved stock value.',l.line_no; end if;
   if l.received_on>today then raise exception 'Line %: receipt date cannot be in the future.',l.line_no; end if;
   insert into public.inventory_lots(organization_id,variant_id,voucher_id,line_no,received_on,label)
   values(org,l.variant_id,target,l.line_no,case when v.kind='opening' then l.received_on else coalesce(l.received_on,v.document_date,today) end,l.lot_label)
   returning id into lot;
   perform private.inventory_leg(org,target,l.line_no,l.variant_id,lot,dst,remaining,
     case when v.kind='count' then round(remaining*l.amount,6) else l.amount end);
   continue;
  end if;
  if v.kind='waste' and l.linked_voucher_id is not null then
   if related.kind<>'issue' or nullif(coalesce(l.reason,v.reason),'') is null then raise exception 'Link a posted issue and enter a waste reason.'; end if;
   select coalesce(sum(c.quantity),0) into used from public.inventory_costs c where c.organization_id=org and
    ((c.voucher_id=l.linked_voucher_id and c.line_no=l.linked_line_no)
     or c.returned_from in (select x.movement_id from public.inventory_costs x where x.organization_id=org and x.voucher_id=l.linked_voucher_id and x.line_no=l.linked_line_no));
   select coalesce(sum(a.quantity),0) into waste_qty from public.inventory_waste_links a where a.organization_id=org
    and a.issue_voucher_id=l.linked_voucher_id and a.issue_line_no=l.linked_line_no
    and not exists(select from public.inventory_vouchers rv where rv.organization_id=org and rv.reverses_id=a.voucher_id and rv.state='posted');
   if l.quantity+waste_qty>used then raise exception 'Waste exceeds outstanding issued stock.'; end if;
   insert into public.inventory_waste_links values(org,target,l.line_no,l.linked_voucher_id,l.linked_line_no,l.quantity);
   continue;
  end if;
  if v.kind='job_return' then
   if l.linked_voucher_id is null or related.kind<>'issue' or nullif(coalesce(l.reason,v.reason),'') is null then raise exception 'Link a posted issue and enter a return reason.'; end if;
   perform private.inventory_location(org,dst,false);
   select coalesce(sum(a.quantity),0) into waste_qty from public.inventory_waste_links a where a.organization_id=org
    and a.issue_voucher_id=l.linked_voucher_id and a.issue_line_no=l.linked_line_no
    and not exists(select from public.inventory_vouchers rv where rv.organization_id=org and rv.reverses_id=a.voucher_id and rv.state='posted');
   for r in
     select c.*,m.lot_id,
      c.quantity+coalesce((select sum(x.quantity) from public.inventory_costs x where x.organization_id=org and x.returned_from=c.movement_id),0) as qty_left,
      c.amount+coalesce((select sum(x.amount) from public.inventory_costs x where x.organization_id=org and x.returned_from=c.movement_id),0) as cost_left
     from public.inventory_costs c join public.inventory_movements m on m.organization_id=c.organization_id and m.id=c.movement_id
     where c.organization_id=org and c.voucher_id=l.linked_voucher_id and c.line_no=l.linked_line_no and c.quantity>0
     order by c.movement_id desc
   loop
    exit when remaining<=0;
    if r.qty_left<=0 then continue; end if;
    portion:=least(remaining,r.qty_left);
    cost:=case when portion=r.qty_left then r.cost_left else round(r.cost_left*portion/r.qty_left,6) end;
    movement:=private.inventory_leg(org,target,l.line_no,l.variant_id,r.lot_id,dst,portion,cost);
    insert into public.inventory_costs values(org,movement,target,l.line_no,l.variant_id,r.item_id,r.site_id,r.item_name,r.site_name,-portion,-cost,r.movement_id,null);
    remaining:=remaining-portion;
   end loop;
   if remaining>0 or waste_qty>coalesce((select sum(c.quantity) from public.inventory_costs c where c.organization_id=org and
      ((c.voucher_id=l.linked_voucher_id and c.line_no=l.linked_line_no) or c.returned_from in
         (select x.movement_id from public.inventory_costs x where x.organization_id=org and x.voucher_id=l.linked_voucher_id and x.line_no=l.linked_line_no))),0)
   then raise exception 'Line %: return exceeds outstanding, non-wasted stock.',l.line_no; end if;
   continue;
  end if;
  if v.kind='supplier_return' then
   if l.linked_voucher_id is null or related.kind<>'receipt' or nullif(coalesce(l.reason,v.reason),'') is null then raise exception 'Link a receipt and enter a supplier return reason.'; end if;
   select id into anchor from public.inventory_lots where organization_id=org and voucher_id=l.linked_voucher_id and line_no=l.linked_line_no;
   if anchor is null then raise exception 'Receipt has no stock layer.'; end if;
  elsif v.kind='waste' and nullif(coalesce(l.reason,v.reason),'') is null then raise exception 'Enter a waste reason.';
  elsif v.kind='issue' and job_site is null and nullif(coalesce(l.reason,v.reason),'') is null then raise exception 'Enter a purpose for non-job stock.';
  end if;
  if v.kind not in ('issue','transfer','supplier_return','waste','count') then raise exception 'Unsupported movement.'; end if;
  perform private.inventory_location(org,l.source_id,v.kind='issue');
  if v.kind='transfer' then
   perform private.inventory_location(org,dst,false);
   if dst=l.source_id then raise exception 'Choose different transfer locations.'; end if;
  end if;
  remaining:=abs(remaining);
  for r in
    select s.lot_id,s.quantity,s.value from public.inventory_lot_stock s
    join public.inventory_lots a on a.organization_id=s.organization_id and a.id=s.lot_id
    where s.organization_id=org and s.location_id=l.source_id and a.variant_id=l.variant_id and s.quantity>0
     and (anchor is null or a.id=anchor)
    order by a.sequence,a.id
  loop
   exit when remaining<=0;
   portion:=least(r.quantity,remaining);
   cost:=case when portion=r.quantity then r.value else round(r.value*portion/r.quantity,6) end;
   movement:=private.inventory_leg(org,target,l.line_no,l.variant_id,r.lot_id,l.source_id,-portion,-cost);
   if v.kind='transfer' then
    perform private.inventory_leg(org,target,l.line_no,l.variant_id,r.lot_id,dst,portion,cost);
   elsif v.kind='issue' or (v.kind='waste' and job_site is not null) then
    insert into public.inventory_costs values(org,movement,target,l.line_no,l.variant_id,l.item_id,job_site,job_label,site_label,portion,cost,null,null);
   end if;
   remaining:=remaining-portion;
  end loop;
  if remaining>0 then raise exception 'Line %: insufficient stock at the source.',l.line_no; end if;
 end loop;
 series_code:=coalesce(v.series,upper(v.kind));
 insert into public.inventory_series values(org,series_code,1)
 on conflict(organization_id,series) do update set last_number=public.inventory_series.last_number+1 returning last_number into seq;
 update public.inventory_vouchers set state='posted',version=v.version+1,number=series_code||'-'||lpad(seq::text,greatest(5,length(seq::text)),'0'),posted_at=clock_timestamp(),posting_day=today,posted_by=auth.uid()
 where organization_id=org and id=target returning * into v;
 result:=to_jsonb(v)||jsonb_build_object('warnings',warnings,'value',coalesce((select sum(c.amount) from public.inventory_costs c
  where c.organization_id=org and c.voucher_id=target and c.site_id is not null),0)::text);
 insert into public.inventory_requests values(org,request_id,auth.uid(),request_body,result);
 perform private.inventory_audit(org,'voucher posted',target,null,result);
 return result;
end $$;
create function private.inventory_preview_key(org uuid,target uuid,expected int) returns text
language sql stable set search_path='' as $$
 select md5(jsonb_build_array(org,target,expected,timezone('Asia/Kolkata',now())::date,
  (select max(id) from public.inventory_movements where organization_id=org),
  (select max(id) from public.inventory_events where organization_id=org and action in ('voucher posted','voucher reversed','period settings','master location')))::text)
$$;
create function public.inventory_post(org uuid,target uuid,expected int,request_id uuid,reviewed_preview text) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 perform private.inventory_lock(org);
 if not exists(select from public.inventory_requests x where x.organization_id=org and x.request_id=inventory_post.request_id)
  and reviewed_preview is distinct from private.inventory_preview_key(org,target,expected)
 then raise exception 'Inventory changed since the preview. Preview again before posting.'; end if;
 return private.inventory_post_locked(org,target,expected,request_id);
end $$;
create function public.inventory_preview(org uuid,target uuid,expected int) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb; review_key text;
begin
 perform private.inventory_lock(org);
 review_key:=private.inventory_preview_key(org,target,expected);
 begin
   result:=private.inventory_post_locked(org,target,expected,gen_random_uuid());
   result:=result-'number'-'posted_at'-'posted_by'||jsonb_build_object('review_token',review_key,
    'movements',coalesce((select jsonb_agg(to_jsonb(m)||jsonb_build_object('quantity',m.quantity::text,'value',m.value::text) order by m.id) from public.inventory_movements m where m.organization_id=org and m.voucher_id=target),'[]'));
   raise exception using errcode='IV001',message='Inventory preview rollback';
 exception when sqlstate 'IV001' then return result;
 end;
end $$;
create function public.inventory_cancel(org uuid,target uuid,expected int) returns void
language plpgsql security definer set search_path='' as $$
begin
 perform private.inventory_lock(org);
 update public.inventory_vouchers v set state='cancelled',version=v.version+1 where v.organization_id=org and v.id=target and v.state='draft' and v.version=expected;
 if not found then raise exception 'Draft changed. Reload and retry.'; end if;
 perform private.inventory_audit(org,'draft cancelled',target,null,null);
end $$;
create function public.inventory_reverse(org uuid,target uuid,reason text,request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare v public.inventory_vouchers; rev public.inventory_vouchers; reused public.inventory_requests; r record; c public.inventory_costs;
 movement bigint; id_new uuid:=gen_random_uuid(); seq bigint; today date:=timezone('Asia/Kolkata',now())::date; result jsonb;
 payload jsonb:=jsonb_build_array('reverse',target,trim(reason));
begin
 perform private.inventory_lock(org);
 if nullif(trim(reason),'') is null or request_id is null then raise exception 'A reason and request ID are required.'; end if;
 select * into reused from public.inventory_requests x where x.organization_id=org and x.request_id=inventory_reverse.request_id;
 if found then
  if reused.actor<>auth.uid() or reused.payload<>payload then raise exception 'Request ID was already used.'; end if;
  return reused.result;
 end if;
 select * into v from public.inventory_vouchers x where x.organization_id=org and x.id=target and x.state='posted' and x.kind<>'reversal';
 if not found or exists(select from public.inventory_vouchers x where x.organization_id=org and x.reverses_id=target)
 then raise exception 'This voucher cannot be reversed.'; end if;
 if exists(select from public.inventory_settings s where s.organization_id=org and s.closed_through>=today) then raise exception 'This inventory period is closed.'; end if;
 if exists(select from public.inventory_vouchers x join public.inventory_lines l on l.organization_id=x.organization_id and l.voucher_id=x.id
   where x.organization_id=org and x.state='posted' and l.linked_voucher_id=target and not exists(select from public.inventory_vouchers z where z.organization_id=org and z.reverses_id=x.id))
 then raise exception 'Reverse dependent returns or waste entries first.'; end if;
 if exists(select from public.inventory_movements m join public.inventory_movements later on later.organization_id=m.organization_id and later.lot_id=m.lot_id
   and later.location_id=m.location_id and later.id>m.id and later.voucher_id<>target and later.quantity<0
   where m.organization_id=org and m.voucher_id=target and m.quantity>0
    and not exists(select from public.inventory_vouchers z where z.organization_id=org and z.reverses_id=later.voucher_id))
 then raise exception 'Dependent stock was used. Use an audited stock correction.'; end if;
 insert into public.inventory_series values(org,'REVERSAL',1)
 on conflict(organization_id,series) do update set last_number=public.inventory_series.last_number+1 returning last_number into seq;
 insert into public.inventory_vouchers(organization_id,id,kind,state,number,posted_at,posting_day,created_by,posted_by,reason,reverses_id)
 values(org,id_new,'reversal','posted','REVERSAL-'||lpad(seq::text,greatest(5,length(seq::text)),'0'),clock_timestamp(),today,auth.uid(),auth.uid(),trim(reason),target)
 returning * into rev;
 insert into public.inventory_lines
 select organization_id,id_new,line_no,variant_id,destination_id,source_id,entered_quantity,entered_unit,conversion,quantity,amount,supplier_amount,
  lot_label,received_on,null,item_id,site_id,null,null,trim(inventory_reverse.reason)
 from public.inventory_lines where organization_id=org and voucher_id=target;
 for r in select * from public.inventory_movements m where m.organization_id=org and m.voucher_id=target order by m.id desc loop
  movement:=private.inventory_leg(org,id_new,r.line_no,r.variant_id,r.lot_id,r.location_id,-r.quantity,-r.value);
  select * into c from public.inventory_costs where organization_id=org and movement_id=r.id;
  if found then
   insert into public.inventory_costs values(org,movement,id_new,r.line_no,r.variant_id,c.item_id,c.site_id,c.item_name,c.site_name,-c.quantity,-c.amount,c.returned_from,r.id);
  end if;
 end loop;
 result:=to_jsonb(rev);
 insert into public.inventory_requests values(org,request_id,auth.uid(),payload,result);
 perform private.inventory_audit(org,'voucher reversed',id_new,to_jsonb(v),result);
 return result;
end $$;
create function public.inventory_voucher(org uuid,target uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 perform private.inventory_assert(org);
 select to_jsonb(v)||jsonb_build_object('lines',coalesce((select jsonb_agg(to_jsonb(l)||jsonb_build_object(
   'quantity',l.entered_quantity::text,'base_quantity',l.quantity::text,
   'amount',case when v.kind='count' then null else l.supplier_amount::text end,
   'rate',case when v.kind='count' then l.supplier_amount::text end,'landed_amount',l.amount::text,
   'freight_share',case when v.kind='receipt' then (l.amount-l.supplier_amount)::text end,'variant_name',m.name)
   order by l.line_no) from public.inventory_lines l join public.inventory_masters m on m.organization_id=l.organization_id and m.id=l.variant_id
   where l.organization_id=org and l.voucher_id=target),'[]'),
  'movements',coalesce((select jsonb_agg(to_jsonb(m)||jsonb_build_object('quantity',m.quantity::text,'value',m.value::text) order by m.id)
   from public.inventory_movements m where m.organization_id=org and m.voucher_id=target),'[]'),
  'reversed',exists(select from public.inventory_vouchers rv where rv.organization_id=org and rv.reverses_id=target))
 into result from public.inventory_vouchers v where v.organization_id=org and v.id=target;
 if result is null then raise exception 'Voucher not found.'; end if;
 return result;
end $$;
create function public.inventory_vouchers_page(org uuid, state_filter text default '', before_created timestamptz default null,before_id uuid default null,
 movement_filter text default '', search text default '')
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_agg(to_jsonb(v) order by v.sort_time desc,v.id desc) from (
   select x.*,coalesce(x.posted_at,(x.details->>'saved_at')::timestamptz,'epoch') as sort_time
   from public.inventory_vouchers x where x.organization_id=org and (state_filter='' or x.state=state_filter)
    and (movement_filter='' or x.kind=movement_filter)
    and (trim(search)='' or strpos(lower(concat_ws(' ',x.number,x.reference)),lower(trim(search)))>0)
    and (before_created is null or (coalesce(x.posted_at,(x.details->>'saved_at')::timestamptz,'epoch'),x.id)<(before_created,before_id))
   order by sort_time desc,x.id desc limit 50
 ) v),'[]');
end $$;
create function public.inventory_balance(org uuid,variant uuid,location uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 perform private.inventory_master(org,variant,'variant',false);
 perform private.inventory_master(org,location,'location',false);
 return coalesce((select jsonb_build_object('quantity',b.quantity::text,'value',b.value::text,'version',b.version)
 from public.inventory_balances b where b.organization_id=org and b.variant_id=variant and b.location_id=location),
 '{"quantity":"0","value":"0","version":0}');
end $$;
create function public.inventory_count_layers(org uuid,variant uuid,location uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_agg(to_jsonb(r) order by r.sequence) from (
   select a.id,a.sequence,a.received_on,a.label,q.quantity::text,v.number
   from public.inventory_lot_stock q join public.inventory_lots a on a.organization_id=q.organization_id and a.id=q.lot_id
   join public.inventory_vouchers v on v.organization_id=a.organization_id and v.id=a.voucher_id
   where q.organization_id=org and a.variant_id=variant and q.location_id=location and q.quantity>0
   order by a.sequence limit 100) r),'[]');
end $$;
do $$
declare fn regprocedure;
begin
 for fn in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='private' and p.proname like 'inventory_%' loop
  execute format('revoke all on function %s from public,anon,authenticated',fn);
 end loop;
 for fn in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like 'inventory_%' loop
  execute format('revoke all on function %s from public,anon',fn);
  execute format('grant execute on function %s to authenticated',fn);
 end loop;
end $$;
