create or replace function public.inventory_access() returns table(id uuid,name text,operator boolean,managing boolean)
language sql stable security definer set search_path='' as $$
 select o.id,o.name,true,m.role in ('owner','admin')
 from public.organizations o
 cross join lateral private.inventory_membership(o.id) m
 where m.id is not null and private.inventory_operator(o.id)
 union all
 select o.id,o.name,false,false
 from public.organizations o
 where o.is_active and private.is_platform_admin()
   and not exists(
    select from private.inventory_membership(o.id) m
    where m.id is not null and private.inventory_operator(o.id)
   )
 order by 2
$$;

create function public.inventory_reset(org uuid,confirmation text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare org_name text; voucher_count bigint; master_count bigint; report_count bigint; evidence_count bigint;
begin
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 select o.name into org_name from public.organizations o where o.id=org and o.is_active;
 if org_name is null then raise exception 'Organization unavailable.'; end if;
 if confirmation is distinct from org_name then raise exception 'Type the organization name exactly to confirm the reset.'; end if;

 perform pg_advisory_xact_lock(hashtextextended(org::text,0));
 if not private.is_platform_admin() then raise exception 'Platform administrator access required.' using errcode='42501'; end if;
 select count(*) into voucher_count from public.inventory_vouchers v where v.organization_id=org;
 select count(*) into master_count from public.inventory_masters m where m.organization_id=org;
 select count(*) into report_count from public.inventory_reports r where r.organization_id=org;
 select count(*) into evidence_count from public.inventory_evidence e where e.organization_id=org;

 delete from storage.objects o where o.bucket_id='inventory-private' and o.name like org::text||'/%';
 delete from public.inventory_evidence e where e.organization_id=org;
 delete from public.inventory_costs c where c.organization_id=org;
 delete from public.inventory_waste_links w where w.organization_id=org;
 delete from public.inventory_movements m where m.organization_id=org;
 delete from public.inventory_lot_stock s where s.organization_id=org;
 delete from public.inventory_lots l where l.organization_id=org;
 delete from public.inventory_balances b where b.organization_id=org;
 delete from public.inventory_lines l where l.organization_id=org;
 delete from public.inventory_vouchers v where v.organization_id=org;
 delete from public.inventory_reports r where r.organization_id=org;
 delete from public.inventory_requests r where r.organization_id=org;
 delete from public.inventory_series s where s.organization_id=org;
 delete from public.inventory_events e where e.organization_id=org;
 update public.inventory_masters m set parent_id=null where m.organization_id=org;
 delete from public.inventory_masters m where m.organization_id=org;
 perform private.inventory_seed_organization(org);
 update public.inventory_settings s set opening_closed=false,closed_through=null where s.organization_id=org;
 perform private.inventory_audit(org,'inventory reset',null,
  jsonb_build_object('vouchers',voucher_count,'masters',master_count,'reports',report_count,'evidence',evidence_count),
  jsonb_build_object('defaults_restored',true));
 return jsonb_build_object('vouchers',voucher_count,'masters',master_count,'reports',report_count,'evidence',evidence_count);
end $$;
revoke all on function public.inventory_reset(uuid,text) from public,anon;
grant execute on function public.inventory_reset(uuid,text) to authenticated;
