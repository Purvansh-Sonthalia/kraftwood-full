-- Existing opening vouchers remain in the ledger. Unposted entries use receipts.
update public.inventory_vouchers
set kind='receipt', details=details||'{"kind":"receipt"}', version=version+1
where state='draft' and kind='opening';

update public.inventory_masters
set properties=properties||'{"movement":"receipt"}', version=version+1
where kind='preset' and properties->>'movement'='opening';

alter table public.inventory_masters add constraint inventory_presets_use_receipts
 check(kind<>'preset' or properties->>'movement' is distinct from 'opening');
alter table public.inventory_vouchers add constraint inventory_drafts_use_receipts
 check(state<>'draft' or kind<>'opening');

alter function public.inventory_save_draft(uuid,uuid,int,jsonb) set schema private;
revoke all on function private.inventory_save_draft(uuid,uuid,int,jsonb) from public,anon,authenticated;

create function public.inventory_save_draft(org uuid,target uuid,expected int,body jsonb) returns jsonb
language sql security definer set search_path='' as $$
 select private.inventory_save_draft(org,target,expected,
  case when body->>'kind'='opening' then body||'{"kind":"receipt"}' else body end)
$$;
revoke all on function public.inventory_save_draft(uuid,uuid,int,jsonb) from public,anon;
grant execute on function public.inventory_save_draft(uuid,uuid,int,jsonb) to authenticated;
