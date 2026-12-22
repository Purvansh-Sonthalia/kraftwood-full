-- Record row-level inventory changes alongside the existing business events.
create or replace function private.inventory_audit_row() returns trigger
language plpgsql security definer set search_path='' as $$
declare
  before_value jsonb;
  after_value jsonb;
  row_value jsonb;
  org uuid;
  entity_text text;
  entity uuid;
begin
  if tg_op<>'INSERT' then before_value:=to_jsonb(old); end if;
  if tg_op<>'DELETE' then after_value:=to_jsonb(new); end if;
  row_value:=coalesce(after_value,before_value);
  org:=nullif(row_value->>'organization_id','')::uuid;
  entity_text:=coalesce(row_value->>'id',row_value->>'voucher_id',row_value->>'membership_id',
    row_value->>'variant_id',row_value->>'lot_id',row_value->>'location_id');
  if entity_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    entity:=entity_text::uuid;
  end if;
  insert into public.inventory_events(organization_id,actor,action,entity_id,before_data,after_data)
  values(org,coalesce(auth.uid(),'00000000-0000-0000-0000-000000000000'::uuid),
    'record '||tg_table_name||' '||lower(tg_op),entity,before_value,after_value);
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;

do $$
declare table_name text;
begin
  foreach table_name in array array[
    'inventory_grants','inventory_masters','inventory_settings','inventory_series',
    'inventory_vouchers','inventory_lines','inventory_lots','inventory_lot_stock',
    'inventory_balances','inventory_movements','inventory_costs','inventory_waste_links',
    'inventory_evidence','inventory_reports'
  ] loop
    execute format('drop trigger if exists inventory_row_audit on public.%I',table_name);
    execute format('create trigger inventory_row_audit after insert or update or delete on public.%I for each row execute function private.inventory_audit_row()',table_name);
  end loop;
end $$;
