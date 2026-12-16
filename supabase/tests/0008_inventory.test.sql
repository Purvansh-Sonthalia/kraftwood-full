begin;
select plan(1);

create function pg_temp.book(org uuid,body jsonb,request uuid default gen_random_uuid()) returns jsonb language plpgsql as $$
declare draft jsonb; preview jsonb;
begin
 draft:=public.inventory_save_draft(org,null,null,body);
 preview:=public.inventory_preview(org,(draft->>'id')::uuid,(draft->>'version')::int);
 return public.inventory_post(org,(draft->>'id')::uuid,(draft->>'version')::int,request,preview->>'review_token');
end $$;

do $$
declare
 org uuid:=gen_random_uuid(); stranger_org uuid:=gen_random_uuid(); owner_id uuid:=gen_random_uuid();
 operator_id uuid:=gen_random_uuid(); admin_id uuid:=gen_random_uuid(); owner_member uuid:=gen_random_uuid(); operator_member uuid:=gen_random_uuid();
 site uuid; item uuid; loc uuid; second uuid; unit_id uuid; family uuid; variant uuid; other uuid;
 draft jsonb; preview jsonb; posted jsonb; issue_id uuid; r jsonb; request uuid:=gen_random_uuid(); balance jsonb; id uuid;
 issue_line jsonb; receipt_line jsonb; movement text; transfer_id uuid; count_line jsonb; reverse_request uuid:=gen_random_uuid();
 evidence jsonb; replacement jsonb; evidence_id uuid; layer_id uuid;
begin
 insert into public.organizations(id,name) values(org,'Inventory test'),(stranger_org,'Another org');
 insert into auth.users(id) values(owner_id),(operator_id),(admin_id);
 insert into public.user_profiles(id,username,full_name) values(owner_id,'inventory_owner','Inventory owner'),
  (operator_id,'inventory_staff','Inventory staff'),(admin_id,'inventory_admin','Inventory admin');
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 insert into public.organization_memberships(id,organization_id,user_id,role) values
 (owner_member,org,owner_id,'owner'),(operator_member,org,operator_id,'supervisor'),(gen_random_uuid(),org,admin_id,'admin');
 perform set_config('request.jwt.claims','{"role":"authenticated"}',true);
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 assert (select operator and managing from public.inventory_access() a where a.id=org);
 assert jsonb_array_length(public.inventory_masters_page(org))=2;
 assert not has_function_privilege('authenticated','public.inventory_grant(uuid,uuid,boolean)','EXECUTE');
 assert to_regprocedure('public.inventory_members(uuid)') is null;
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',false,'enabled',false,'expected_inventory',false,'inventory',true)),gen_random_uuid()) ? 'failure';
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',false,'enabled',true,'expected_inventory',false,'inventory',true)),gen_random_uuid())->>'saved'='1';
 assert (public.factory_access_roster(org)->'rows'->0->>'inventory_enabled')::boolean;
 site:=(public.factory_write(org,'site','{"name":"Site","code":"SITE","timezone":"Asia/Kolkata"}',gen_random_uuid())->>'id')::uuid;
 item:=(public.factory_write(org,'create',jsonb_build_object('site',site,'name','Cabinet','quantity',5),gen_random_uuid())->>'id')::uuid;
 assert item is not null;
 perform set_config('request.jwt.claim.sub',operator_id::text,true);
 assert private.factory_role(org)='supervisor';
 assert (select operator from public.inventory_access() a where a.id=org);
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',true,'enabled',true,'expected_inventory',true,'inventory',false)),gen_random_uuid()) ? 'failure';
 assert jsonb_array_length(public.inventory_targets(org,'cabinet'))=1;
 begin
  perform public.inventory_masters_page(stranger_org);
  raise exception 'Cross-org inventory read accepted.';
 exception when insufficient_privilege then null; end;

 select m.id into loc from public.inventory_masters m where organization_id=org and code='MAIN';
 select m.id into unit_id from public.inventory_masters m where organization_id=org and code='sheet';
 second:=(public.inventory_save_master(org,null,null,'location','Rack 2','RACK2',null,true,'{"posting":true}')->>'id')::uuid;
 family:=(public.inventory_save_master(org,null,null,'family','Plywood',null,null,true,'{"sheet":true,"interchangeable":true}')->>'id')::uuid;
 variant:=(public.inventory_save_master(org,null,null,'variant','18 mm ply','18MM',family,true,
  jsonb_build_object('unit',unit_id,'length',2440,'width',1220,'thickness',18))->>'id')::uuid;
 other:=(public.inventory_save_master(org,null,null,'variant','12 mm ply','12MM',family,true,
  jsonb_build_object('unit',unit_id,'length',2440,'width',1220,'thickness',12))->>'id')::uuid;
 assert jsonb_array_length(public.inventory_masters_page(org,'variant','2440 x 1220 x 18'))=1;
 begin
  perform public.inventory_save_master(org,null,null,'variant','Duplicate',null,family,true,
   jsonb_build_object('unit',unit_id,'length',122,'width',244,'thickness',1.8,'dimension_unit','cm'));
  raise exception 'An equivalent dimension variant was accepted.';
 exception when unique_violation then null; end;

 receipt_line:=jsonb_build_object('variant_id',variant,'destination_id',loc,'quantity','20','rate','1000');
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 assert (pg_temp.book(org,jsonb_build_object('kind','receipt','lines',jsonb_build_array(receipt_line)))->>'kind')='receipt';
 perform set_config('request.jwt.claim.sub',admin_id::text,true);
 assert (select operator and managing from public.inventory_access() a where a.id=org);
 assert not exists(select from public.inventory_grants g join public.organization_memberships m on m.id=g.membership_id
  where g.organization_id=org and m.user_id in (owner_id,admin_id));
 perform public.inventory_period(org,null,false,'Verify administrator period access');
 assert (pg_temp.book(org,jsonb_build_object('kind','opening','lines',jsonb_build_array(receipt_line||'{"quantity":"10","rate":"1200"}')))->>'kind')='receipt';
 perform set_config('request.jwt.claim.sub',operator_id::text,true);
 begin
  perform public.inventory_period(org,null,false,'Supervisor cannot edit period settings');
  raise exception 'Supervisor changed Inventory period settings.';
 exception when insufficient_privilege then null; end;
 assert (public.inventory_balance(org,variant,loc)->>'quantity')::numeric=30;
 issue_line:=jsonb_build_object('variant_id',variant,'source_id',loc,'quantity','25','site_id',site,'item_id',item);
 draft:=public.inventory_save_draft(org,null,null,jsonb_build_object('kind','issue','lines',jsonb_build_array(issue_line)));
 id:=(draft->>'id')::uuid;
 preview:=public.inventory_preview(org,id,1);
 assert (preview->>'value')::numeric=26000;
 assert (public.inventory_balance(org,variant,loc)->>'quantity')::numeric=30;
 posted:=public.inventory_post(org,id,1,request,preview->>'review_token');
 issue_id:=id;
 assert posted=public.inventory_post(org,id,1,request,preview->>'review_token');
 r:=pg_temp.book(org,jsonb_build_object('kind','job_return','reason','Unused','lines',
  jsonb_build_array(jsonb_build_object('variant_id',variant,'destination_id',loc,'quantity','2','linked_voucher_id',issue_id,'linked_line_no',1))));
 assert (r->>'value')::numeric=-2400;
 balance:=public.inventory_balance(org,variant,loc);
 assert (balance->>'quantity')::numeric=7 and (balance->>'value')::numeric=8400;
 assert (public.inventory_balance(org,other,loc)->>'quantity')::numeric=0;
 assert (select sum(amount)=23600 from public.inventory_costs c where c.organization_id=org and c.item_id=item);
 assert jsonb_array_length(public.inventory_report_facts(org,'costs'))=3;

 r:=pg_temp.book(org,jsonb_build_object('kind','transfer','lines',jsonb_build_array(jsonb_build_object('variant_id',variant,'source_id',loc,'destination_id',second,'quantity','3'))));
 transfer_id:=(r->>'id')::uuid;
 assert (r->>'value')::numeric=0;
 assert (public.inventory_balance(org,variant,second)->>'value')::numeric=3600;
 assert jsonb_array_length(public.inventory_report_facts(org,'stock'))=2;
 assert jsonb_array_length(public.inventory_vouchers_page(org,'posted',null,null,'transfer',r->>'number'))=1;
 foreach movement in array array['movements','vouchers','receipts','ageing','layers','reorder','counts','waste'] loop
  assert jsonb_typeof(public.inventory_report_facts(org,movement))='array';
 end loop;

 begin
  perform pg_temp.book(org,jsonb_build_object('kind','issue','lines',jsonb_build_array(issue_line||'{"quantity":"1"}',issue_line||'{"quantity":"800"}')));
  raise exception 'Oversell accepted.';
 exception when raise_exception then
  if sqlerrm not like '%insufficient stock%' then raise; end if;
 end;
 assert (public.inventory_balance(org,variant,loc)->>'quantity')::numeric=4;
 begin
  perform public.inventory_reverse(org,issue_id,'Dependent return',gen_random_uuid());
  raise exception 'The issue with a posted return was reversed.';
 exception when raise_exception then
  if sqlerrm not like '%dependent returns%' then raise; end if;
 end;
 count_line:=jsonb_build_object('variant_id',variant,'source_id',loc,'quantity','4',
  'count_version',public.inventory_balance(org,variant,loc)->>'version');
 draft:=public.inventory_save_draft(org,null,null,jsonb_build_object('kind','count','reason','Cycle count','lines',jsonb_build_array(count_line)));
 id:=(draft->>'id')::uuid;
 preview:=public.inventory_preview(org,id,1);
 r:=public.inventory_reverse(org,transfer_id,'Stock returned to shelf',reverse_request);
 assert r=public.inventory_reverse(org,transfer_id,'Stock returned to shelf',reverse_request);
 assert (public.inventory_balance(org,variant,loc)->>'quantity')::numeric=7;
 assert (public.inventory_balance(org,variant,second)->>'quantity')::numeric=0;
 begin
  perform public.inventory_post(org,id,1,gen_random_uuid(),preview->>'review_token');
  raise exception 'A stale preview could post.';
 exception when raise_exception then
  if sqlerrm not like '%changed since the preview%' then raise; end if;
 end;
 begin
  perform public.inventory_preview(org,id,1);
  raise exception 'A stale count could be previewed.';
 exception when raise_exception then
  if sqlerrm not like '%stock changed since the count%' then raise; end if;
 end;
 r:=pg_temp.book(org,jsonb_build_object('kind','count','reason','Cycle count','lines',jsonb_build_array(
  count_line||jsonb_build_object('quantity','8','rate','1200','count_version',public.inventory_balance(org,variant,loc)->>'version'))));
 assert (public.inventory_balance(org,variant,loc)->>'value')::numeric=9600;
 assert jsonb_array_length(public.inventory_report_facts(org,'counts'))=1;
 assert (public.inventory_report_facts(org,'counts')->0->>'book_quantity')::numeric=7;
 layer_id:=(public.inventory_count_layers(org,variant,loc)->-1->>'id')::uuid;
 perform pg_temp.book(org,jsonb_build_object('kind','count','reason','One damaged sheet in the newest layer','lines',jsonb_build_array(
  count_line||jsonb_build_object('quantity','7','lot_label',layer_id,'count_version',public.inventory_balance(org,variant,loc)->>'version'))));
 assert (select s.quantity=0 from public.inventory_lot_stock s where s.organization_id=org and s.lot_id=layer_id and s.location_id=loc);
 assert jsonb_array_length(public.inventory_report_facts(org,'costs',null,null,'posting',jsonb_build_object('item_id',item)))=3;
 assert (public.inventory_gateway(org)->>'draft_count')::int=1;
 perform pg_temp.book(org,jsonb_build_object('kind','waste','reason','Damaged after issue','lines',
  jsonb_build_array(jsonb_build_object('variant_id',variant,'quantity','1','linked_voucher_id',issue_id,'linked_line_no',1))));
 assert public.inventory_report_facts(org,'waste')->0->>'already_charged'='Yes';
 assert (select sum(amount)=23600 from public.inventory_costs c where c.organization_id=org and c.item_id=item);
 evidence:=public.inventory_evidence_begin(org,issue_id,'photo.png','image/png',100);
 evidence_id:=(evidence->>'id')::uuid;
 assert private.inventory_storage_access(evidence->>'path',true);
 assert not private.inventory_storage_access(evidence->>'path',false);
 insert into storage.objects(bucket_id,name,metadata) values('inventory-private',evidence->>'path','{"mimetype":"image/png","size":"100"}');
 perform public.inventory_evidence_finish(org,evidence_id);
 assert private.inventory_storage_access(evidence->>'path',false);
 replacement:=public.inventory_evidence_begin(org,issue_id,'replacement.png','image/png',100,evidence_id);
 insert into storage.objects(bucket_id,name,metadata) values('inventory-private',replacement->>'path','{"mimetype":"image/png","size":"100"}');
 perform public.inventory_evidence_finish(org,(replacement->>'id')::uuid);
 assert jsonb_array_length(public.inventory_evidence_list(org,issue_id))=2;
 assert not private.inventory_storage_access(evidence->>'path',false);
 assert private.inventory_storage_access(replacement->>'path',false);
 update public.factory_work_items w set name='Renamed cabinet' where w.organization_id=org and w.id=item;
 assert (public.inventory_report_facts(org,'costs')->0->>'item')='Cabinet';
 assert jsonb_array_length(public.inventory_report_facts(org,'activity'))>0;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',true,'enabled',true,'expected_inventory',true,'inventory',false)),gen_random_uuid())->>'saved'='1';
 assert not (public.factory_access_roster(org)->'rows'->0->>'inventory_enabled')::boolean;
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',true,'enabled',true,'expected_inventory',false,'inventory',true)),gen_random_uuid())->>'saved'='1';
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',true,'enabled',false)),gen_random_uuid())->>'saved'='1';
 assert not (select g.enabled from public.inventory_grants g where g.organization_id=org and g.membership_id=operator_member);
 assert public.factory_save_access(org,jsonb_build_array(jsonb_build_object(
  'id',operator_member,'expected',false,'enabled',true)),gen_random_uuid())->>'saved'='1';
 perform set_config('request.jwt.claim.sub',operator_id::text,true);
 assert private.factory_role(org)='supervisor';
 assert not exists(select from public.inventory_access() a where a.id=org);
 assert not private.inventory_storage_access(replacement->>'path',false);
 begin
  perform public.inventory_report_facts(org,'costs');
  raise exception 'Revoked operator read costs.';
 exception when insufficient_privilege then null; end;
end $$;

set constraints all immediate;
select pass('Inventory grants, dimension identity, FIFO, atomic posting, linked returns, transfers, reports and revocation');
select * from finish();
rollback;
