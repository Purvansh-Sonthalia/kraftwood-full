create function private.inventory_movement_display(org uuid,target uuid,is_preview boolean default false) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(m)||jsonb_build_object(
  'quantity',m.quantity::text,
  'value',m.value::text,
  'stock_layer',coalesce(nullif(trim(a.label),''),case
   when is_preview and a.voucher_id=target then 'New '||initcap(replace(layer_voucher.kind,'_',' '))||' layer, line '||a.line_no
   else coalesce(nullif(layer_voucher.number,''),initcap(replace(layer_voucher.kind,'_',' ')))||', line '||a.line_no
  end),
  'location_name',loc.name,
  'location_code',loc.code
 ) order by m.id),'[]')
 from public.inventory_movements m
 join public.inventory_lots a on a.organization_id=m.organization_id and a.id=m.lot_id
 join public.inventory_vouchers layer_voucher on layer_voucher.organization_id=a.organization_id and layer_voucher.id=a.voucher_id
 join public.inventory_masters loc on loc.organization_id=m.organization_id and loc.id=m.location_id
 where m.organization_id=org and m.voucher_id=target
$$;
revoke all on function private.inventory_movement_display(uuid,uuid,boolean) from public,anon,authenticated;

create or replace function public.inventory_preview(org uuid,target uuid,expected int) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb; review_key text;
begin
 perform private.inventory_lock(org);
 review_key:=private.inventory_preview_key(org,target,expected);
 begin
  result:=private.inventory_post_locked(org,target,expected,gen_random_uuid());
  result:=result-'number'-'posted_at'-'posted_by'||jsonb_build_object(
   'review_token',review_key,
   'movements',private.inventory_movement_display(org,target,true));
  raise exception using errcode='IV001',message='Inventory preview rollback';
 exception when sqlstate 'IV001' then return result;
 end;
end $$;
revoke all on function public.inventory_preview(uuid,uuid,int) from public,anon;
grant execute on function public.inventory_preview(uuid,uuid,int) to authenticated;

create or replace function public.inventory_voucher(org uuid,target uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 perform private.inventory_assert(org);
 select to_jsonb(v)||jsonb_build_object(
  'lines',coalesce((select jsonb_agg(to_jsonb(l)||jsonb_build_object(
   'quantity',l.entered_quantity::text,
   'base_quantity',l.quantity::text,
   'amount',case when v.kind='count' then null else l.supplier_amount::text end,
   'rate',case when v.kind='count' then l.supplier_amount::text end,
   'landed_amount',l.amount::text,
   'freight_share',case when v.kind='receipt' then (l.amount-l.supplier_amount)::text end,
   'variant_name',m.name)
   order by l.line_no)
   from public.inventory_lines l join public.inventory_masters m
    on m.organization_id=l.organization_id and m.id=l.variant_id
   where l.organization_id=org and l.voucher_id=target),'[]'),
  'movements',private.inventory_movement_display(org,target,false),
  'reversed',exists(select from public.inventory_vouchers rv where rv.organization_id=org and rv.reverses_id=target))
 into result from public.inventory_vouchers v where v.organization_id=org and v.id=target;
 if result is null then raise exception 'Voucher not found.'; end if;
 return result;
end $$;
revoke all on function public.inventory_voucher(uuid,uuid) from public,anon;
grant execute on function public.inventory_voucher(uuid,uuid) to authenticated;
