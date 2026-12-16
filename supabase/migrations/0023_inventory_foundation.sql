-- Inventory is a separate grant and ledger in the shared Kraftwood database.
create table public.inventory_grants (
 organization_id uuid not null, membership_id uuid not null,
 enabled boolean not null, primary key (organization_id,membership_id),
 foreign key (membership_id,organization_id) references public.organization_memberships(id,organization_id) on delete cascade
);
create table public.inventory_masters (
 organization_id uuid not null references public.organizations(id), id uuid not null default gen_random_uuid(),
 kind text not null check (kind in ('group','family','variant','unit','location','supplier','reason','preset','series','field','threshold')),
 name text not null check (length(trim(name)) between 1 and 160),
 code text, parent_id uuid, active boolean not null default true, version int not null default 1,
 properties jsonb not null default '{}', identity_key jsonb,
 primary key (organization_id,id),
 foreign key (organization_id,parent_id) references public.inventory_masters(organization_id,id)
);
create unique index inventory_master_codes on public.inventory_masters(organization_id,kind,lower(code)) where code is not null;
create unique index inventory_variant_identity on public.inventory_masters(organization_id,parent_id,identity_key) where kind='variant';
create table public.inventory_settings (
 organization_id uuid primary key references public.organizations(id), opening_closed boolean not null default false,
 closed_through date
);
create table public.inventory_series (
 organization_id uuid not null references public.organizations(id), series text not null, last_number bigint not null,
 primary key (organization_id,series)
);
create table public.inventory_vouchers (
 organization_id uuid not null references public.organizations(id), id uuid not null default gen_random_uuid(),
 kind text not null check (kind in ('opening','receipt','issue','transfer','job_return','supplier_return','waste','count','reversal')),
 state text not null default 'draft' check (state in ('draft','cancelled','posted')),
 version int not null default 1, number text, document_date date, posted_at timestamptz, posting_day date,
 created_by uuid not null, posted_by uuid, reason text, supplier_id uuid, reference text, series text,
 notes text, details jsonb not null default '{}',
 reverses_id uuid, primary key (organization_id,id), unique (organization_id,number), unique (organization_id,reverses_id),
 foreign key (organization_id,supplier_id) references public.inventory_masters(organization_id,id),
 foreign key (organization_id,reverses_id) references public.inventory_vouchers(organization_id,id)
);
create index inventory_vouchers_recent on public.inventory_vouchers(organization_id,posted_at desc,id);
create table public.inventory_lines (
 organization_id uuid not null, voucher_id uuid not null, line_no int not null,
 variant_id uuid not null, source_id uuid, destination_id uuid, entered_quantity numeric not null,
 entered_unit text not null, conversion numeric not null check (conversion>0), quantity numeric not null check(quantity>=0),
 amount numeric check(amount>=0), supplier_amount numeric check(supplier_amount>=0), lot_label text, received_on date, count_version bigint,
 item_id uuid, site_id uuid, linked_voucher_id uuid, linked_line_no int, reason text,
 primary key (organization_id,voucher_id,line_no),
 foreign key (organization_id,voucher_id) references public.inventory_vouchers(organization_id,id),
 foreign key (organization_id,variant_id) references public.inventory_masters(organization_id,id),
 foreign key (organization_id,source_id) references public.inventory_masters(organization_id,id),
 foreign key (organization_id,destination_id) references public.inventory_masters(organization_id,id),
 foreign key (item_id,organization_id) references public.factory_work_items(id,organization_id),
 foreign key (site_id,organization_id) references public.factory_worksites(id,organization_id),
 foreign key (organization_id,linked_voucher_id,linked_line_no) references public.inventory_lines(organization_id,voucher_id,line_no)
);
create table public.inventory_lots (
 organization_id uuid not null, id uuid not null default gen_random_uuid(), sequence bigint generated always as identity,
 variant_id uuid not null, voucher_id uuid not null, line_no int not null, received_on date, label text,
 primary key (organization_id,id), unique (organization_id,voucher_id,line_no),
 foreign key (organization_id,voucher_id,line_no) references public.inventory_lines(organization_id,voucher_id,line_no),
 foreign key (organization_id,variant_id) references public.inventory_masters(organization_id,id)
);
create table public.inventory_lot_stock (
 organization_id uuid not null, lot_id uuid not null, location_id uuid not null,
 quantity numeric not null check(quantity>=0), value numeric not null check(value>=0),
 primary key (organization_id,lot_id,location_id), check(quantity<>0 or value=0),
 foreign key (organization_id,lot_id) references public.inventory_lots(organization_id,id),
 foreign key (organization_id,location_id) references public.inventory_masters(organization_id,id)
);
create table public.inventory_balances (
 organization_id uuid not null, variant_id uuid not null, location_id uuid not null,
 quantity numeric not null check(quantity>=0), value numeric not null check(value>=0), version bigint not null default 1,
 primary key (organization_id,variant_id,location_id),
 foreign key (organization_id,variant_id) references public.inventory_masters(organization_id,id),
 foreign key (organization_id,location_id) references public.inventory_masters(organization_id,id)
);
create table public.inventory_movements (
 organization_id uuid not null, id bigint generated always as identity, voucher_id uuid not null, line_no int not null,
 lot_id uuid not null, location_id uuid not null, variant_id uuid not null,
 quantity numeric not null, value numeric not null, primary key (organization_id,id),
 foreign key (organization_id,voucher_id,line_no) references public.inventory_lines(organization_id,voucher_id,line_no),
 foreign key (organization_id,lot_id) references public.inventory_lots(organization_id,id),
 foreign key (organization_id,location_id) references public.inventory_masters(organization_id,id),
 foreign key (organization_id,variant_id) references public.inventory_masters(organization_id,id)
);
create index inventory_movement_voucher on public.inventory_movements(organization_id,voucher_id,line_no,id);
create index inventory_movement_lot on public.inventory_movements(organization_id,lot_id,id);
create index inventory_movement_stock on public.inventory_movements(organization_id,variant_id,location_id,id);
create table public.inventory_costs (
 organization_id uuid not null, movement_id bigint not null, voucher_id uuid not null, line_no int not null,
 variant_id uuid not null, item_id uuid, site_id uuid, item_name text, site_name text,
 quantity numeric not null, amount numeric not null, returned_from bigint, reverses_movement_id bigint,
 primary key (organization_id,movement_id),
 foreign key (organization_id,movement_id) references public.inventory_movements(organization_id,id),
 foreign key (organization_id,voucher_id,line_no) references public.inventory_lines(organization_id,voucher_id,line_no),
 foreign key (organization_id,returned_from) references public.inventory_costs(organization_id,movement_id),
 foreign key (organization_id,reverses_movement_id) references public.inventory_costs(organization_id,movement_id),
 foreign key (item_id,organization_id) references public.factory_work_items(id,organization_id),
 foreign key (site_id,organization_id) references public.factory_worksites(id,organization_id)
);
create index inventory_cost_target on public.inventory_costs(organization_id,site_id,item_id,voucher_id);
create index inventory_cost_return on public.inventory_costs(organization_id,returned_from);
create table public.inventory_waste_links (
 organization_id uuid not null, voucher_id uuid not null, line_no int not null,
 issue_voucher_id uuid not null, issue_line_no int not null, quantity numeric not null check(quantity>0),
 primary key (organization_id,voucher_id,line_no),
 foreign key (organization_id,voucher_id,line_no) references public.inventory_lines(organization_id,voucher_id,line_no),
 foreign key (organization_id,issue_voucher_id,issue_line_no) references public.inventory_lines(organization_id,voucher_id,line_no)
);
create table public.inventory_events (
 organization_id uuid not null references public.organizations(id), id bigint generated always as identity,
 occurred_at timestamptz not null default clock_timestamp(), actor uuid not null, action text not null,
 entity_id uuid, before_data jsonb, after_data jsonb, primary key(organization_id,id)
);
create table public.inventory_requests (
 organization_id uuid not null, request_id uuid not null, actor uuid not null,
 payload jsonb not null, result jsonb not null, primary key(organization_id,request_id)
);
create table public.inventory_reports (
 organization_id uuid not null references public.organizations(id), id uuid not null default gen_random_uuid(),
 owner_id uuid not null, name text not null check(length(trim(name)) between 1 and 160),
 shared boolean not null default false, pinned boolean not null default false,
 definition jsonb not null, version int not null default 1, primary key(organization_id,id)
);
do $$
declare n text;
begin
 foreach n in array array['grants','masters','settings','series','vouchers','lines','lots','lot_stock','balances','movements','costs','waste_links','events','requests','reports'] loop
  execute format('alter table public.inventory_%I enable row level security',n);
  execute format('revoke all on public.inventory_%I from public,anon,authenticated',n);
 end loop;
end $$;

create function private.inventory_membership(org uuid) returns public.organization_memberships
language sql stable security definer set search_path='' as $$
 select m from public.organization_memberships m
 join public.organizations o on o.id=m.organization_id and o.is_active
 join public.user_profiles p on p.id=m.user_id and p.is_active
 where m.organization_id=org and m.user_id=auth.uid() and m.is_active
$$;
create function private.inventory_assert(org uuid, managing boolean default false) returns void
language plpgsql stable security definer set search_path='' as $$
declare m public.organization_memberships:=private.inventory_membership(org);
begin
 if m.id is null or (managing and m.role not in ('owner','admin')) or
   (not managing and not exists(select from public.inventory_grants g where g.organization_id=org and g.membership_id=m.id and g.enabled))
 then raise exception 'Inventory access denied.' using errcode='42501'; end if;
end $$;
create function private.inventory_lock(org uuid, managing boolean default false) returns void
language plpgsql security definer set search_path='' as $$
begin
 perform private.inventory_assert(org,managing);
 perform pg_advisory_xact_lock(hashtextextended(org::text,0));
 perform private.inventory_assert(org,managing);
end $$;
create function private.inventory_audit(org uuid, event_name text, entity uuid, before_value jsonb, after_value jsonb)
returns void language sql security definer set search_path='' as $$
 insert into public.inventory_events(organization_id,actor,action,entity_id,before_data,after_data)
 values (org,auth.uid(),event_name,entity,before_value,after_value)
$$;
create function public.inventory_access() returns table(id uuid,name text,operator boolean,managing boolean)
language sql stable security definer set search_path='' as $$
 select o.id,o.name,coalesce(g.enabled,false),m.role in ('owner','admin')
 from public.organizations o
 cross join lateral private.inventory_membership(o.id) m
 left join public.inventory_grants g on g.organization_id=o.id and g.membership_id=m.id
 where m.id is not null and (coalesce(g.enabled,false) or m.role in ('owner','admin'))
 order by o.name
$$;
create function public.inventory_members(org uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org,true);
 return coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'name',p.full_name,'role',m.role,'enabled',coalesce(g.enabled,false)) order by p.full_name)
 from public.organization_memberships m join public.user_profiles p on p.id=m.user_id
 left join public.inventory_grants g on g.organization_id=m.organization_id and g.membership_id=m.id
 where m.organization_id=org and m.is_active and p.is_active),'[]');
end $$;
create function public.inventory_grant(org uuid, member uuid, enabled boolean) returns void
language plpgsql security definer set search_path='' as $$
declare before_value jsonb;
begin
 perform private.inventory_lock(org,true);
 if not exists(select from public.organization_memberships m join public.user_profiles p on p.id=m.user_id and p.is_active
 where m.organization_id=org and m.id=member and m.is_active) then raise exception 'Choose an active membership.'; end if;
 select to_jsonb(g) into before_value from public.inventory_grants g where g.organization_id=org and membership_id=member;
 insert into public.inventory_grants values(org,member,enabled)
 on conflict(organization_id,membership_id) do update set enabled=excluded.enabled;
 perform private.inventory_audit(org,'operator grant',member,before_value,jsonb_build_object('enabled',enabled));
 if enabled then
   insert into public.inventory_settings(organization_id) values(org) on conflict do nothing;
   insert into public.inventory_masters(organization_id,kind,name,code,properties)
   values(org,'location','Main Store','MAIN','{"posting":true}'),(org,'unit','Sheet','sheet','{"precision":0}')
   on conflict do nothing;
 end if;
end $$;
create function public.inventory_period(org uuid, close_date date, close_opening boolean, reason text) returns void
language plpgsql security definer set search_path='' as $$
declare previous public.inventory_settings;
begin
 perform private.inventory_lock(org,true);
 if nullif(trim(reason),'') is null then raise exception 'Enter a reason.'; end if;
 if close_date > timezone('Asia/Kolkata',now())::date then raise exception 'The closing date cannot be in the future.'; end if;
 select * into previous from public.inventory_settings where organization_id=org;
 insert into public.inventory_settings values(org,coalesce(close_opening,false) or coalesce(previous.opening_closed,false),close_date)
 on conflict(organization_id) do update set opening_closed=excluded.opening_closed,closed_through=excluded.closed_through;
 perform private.inventory_audit(org,'period settings',null,to_jsonb(previous),jsonb_build_object('closed_through',close_date,'reason',reason,'opening_closed',coalesce(close_opening,false) or coalesce(previous.opening_closed,false)));
end $$;
create function private.inventory_master(org uuid, target uuid, category text, require_active boolean default true)
returns public.inventory_masters language plpgsql stable security definer set search_path='' as $$
declare m public.inventory_masters;
begin
 select * into m from public.inventory_masters where organization_id=org and id=target and kind=category;
 if not found or (require_active and not m.active) then raise exception 'Select an eligible %.',category; end if;
 return m;
end $$;
create function public.inventory_save_master(org uuid, target uuid, expected int, category text, label text, code text, parent uuid,
 enabled boolean, fields jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare old public.inventory_masters; saved public.inventory_masters; identity_data jsonb; family public.inventory_masters;
 field public.inventory_masters; dimension text; field_value jsonb; k text; sibling uuid; numeric_value numeric;
begin
 perform private.inventory_lock(org);
 fields:=coalesce(fields,'{}'::jsonb);
 if jsonb_typeof(fields)<>'object' or octet_length(fields::text)>32000 then raise exception 'Invalid master properties.'; end if;
 if target is not null then
  select * into old from public.inventory_masters m where m.organization_id=org and m.id=target and m.kind=category;
  if not found or old.version is distinct from expected then raise exception 'Master changed. Reload and retry.'; end if;
 end if;
 if category in ('location','group') and parent is not null then
  perform private.inventory_master(org,parent,category);
  if exists(with recursive tree as (
    select m.id,m.parent_id from public.inventory_masters m where m.organization_id=org and m.id=parent
    union select m.id,m.parent_id from public.inventory_masters m join tree t on m.id=t.parent_id where m.organization_id=org
  ) select from tree where id=target) then raise exception 'A location or group cannot contain itself.'; end if;
 elsif category='family' and parent is not null then perform private.inventory_master(org,parent,'group');
 elsif category in ('variant','field') then
  family:=private.inventory_master(org,parent,'family',category<>'variant' or enabled);
 elsif category='threshold' then perform private.inventory_master(org,parent,'variant');
 elsif parent is not null then raise exception 'Unexpected parent.'; end if;
 if category='variant' then
  perform private.inventory_master(org,(fields->>'unit')::uuid,'unit',enabled);
  if coalesce((fields->>'precision')::int,0) not between 0 and 6 then raise exception 'Choose quantity precision from zero to six.'; end if;
  identity_data:='{}';
  foreach dimension in array array['length','width','thickness'] loop
   if nullif(fields->>dimension,'') is not null then
    numeric_value:=(fields->>dimension)::numeric * case fields->>'dimension_unit' when 'cm' then 10 when 'in' then 25.4 when 'm' then 1000 else 1 end;
    if numeric_value<=0 or numeric_value>100000000 then raise exception 'Dimensions must be positive.'; end if;
    identity_data:=identity_data||jsonb_build_object(dimension,numeric_value);
   end if;
  end loop;
  if (family.properties->>'sheet')::boolean and not (identity_data ?& array['length','width','thickness']) then raise exception 'Sheet variants require length, width and thickness.'; end if;
  if (family.properties->>'interchangeable')::boolean and identity_data ?& array['length','width'] then
   identity_data:=identity_data||jsonb_build_object('length',greatest((identity_data->>'length')::numeric,(identity_data->>'width')::numeric),
    'width',least((identity_data->>'length')::numeric,(identity_data->>'width')::numeric));
  end if;
  foreach k in array array['grade','finish'] loop
   if nullif(trim(fields->>k),'') is not null then identity_data:=identity_data||jsonb_build_object(k,lower(trim(fields->>k))); end if;
  end loop;
  for field in select * from public.inventory_masters m where m.organization_id=org and m.parent_id=parent and m.kind='field'
     and (m.active or (target is not null and (old.properties->'attributes') ? m.id::text)) loop
   field_value:=fields->'attributes'->field.id::text;
   if not field.active then
    field_value:=old.properties->'attributes'->field.id::text;
    fields:=jsonb_set(fields||jsonb_build_object('attributes',coalesce(fields->'attributes','{}')),array['attributes',field.id::text],field_value);
   end if;
   if field_value is null or field_value='null' or field_value='""' then
    if (field.properties->>'required')::boolean then raise exception '% is required.',field.name; end if;
    continue;
   end if;
   k:=field.properties->>'type';
   if (k in ('number','measurement') and jsonb_typeof(field_value)<>'number')
    or (k='boolean' and jsonb_typeof(field_value)<>'boolean')
    or (k in ('text','date','choice') and jsonb_typeof(field_value)<>'string') then raise exception 'Invalid value for %.',field.name; end if;
   if k='date' then perform (field_value#>>'{}')::date; end if;
   if k='choice' and not coalesce(field.properties->'choices' @> jsonb_build_array(field_value),false) then raise exception 'Choose an option for %.',field.name; end if;
   if (field.properties->>'identifying')::boolean then identity_data:=identity_data||jsonb_build_object(field.id::text,field_value); end if;
  end loop;
  if identity_data='{}' then identity_data:=jsonb_build_object('name',lower(trim(label))); end if;
  if target is not null and exists(select from public.inventory_lines l join public.inventory_vouchers v on v.organization_id=l.organization_id and v.id=l.voucher_id
    where l.organization_id=org and l.variant_id=target and v.state='posted')
    and (old.identity_key is distinct from identity_data or old.parent_id is distinct from parent or old.properties->'unit' is distinct from fields->'unit'
    or old.properties->'precision' is distinct from fields->'precision') then raise exception 'Create a new variant when changing a posted stock identity or base unit.'; end if;
 elsif category='family' then
  if target is not null and (old.properties->'sheet' is distinct from fields->'sheet'
    or old.properties->'interchangeable' is distinct from fields->'interchangeable')
   and exists(select from public.inventory_masters m where m.organization_id=org and m.parent_id=target and m.kind='variant')
  then raise exception 'Create a new family to change dimension identity rules after variants exist.'; end if;
 elsif category='unit' then
  if coalesce((fields->>'precision')::int,0) not between 0 and 6 then raise exception 'Choose unit precision from zero to six.'; end if;
 elsif category='field' then
  if coalesce(fields->>'type','') not in ('text','choice','number','measurement','date','boolean') then raise exception 'Invalid field type.'; end if;
  if (fields->>'type')='choice' and jsonb_typeof(fields->'choices') is distinct from 'array' then raise exception 'Supply field choices.'; end if;
  if target is not null and (old.parent_id is distinct from parent or old.properties->'type' is distinct from fields->'type'
     or old.properties->'identifying' is distinct from fields->'identifying') and exists(select from public.inventory_masters m
       where m.organization_id=org and m.kind='variant' and m.parent_id=old.parent_id)
  then raise exception 'Create a new definition when changing the type or identity behavior of a field in use.'; end if;
 elsif category='location' then
  if target is not null and (not enabled or not coalesce((fields->>'posting')::boolean,false)) and
     exists(select from public.inventory_balances b where b.organization_id=org and b.location_id=target and b.quantity>0)
  then raise exception 'Move on-hand stock before deactivating this posting location.'; end if;
  if not enabled and exists(select from public.inventory_masters m where m.organization_id=org and m.parent_id=target and m.active)
  then raise exception 'Deactivate or move child locations first.'; end if;
  if coalesce((fields->>'posting')::boolean,false) and exists(with recursive tree as (
     select m.id,m.properties from public.inventory_masters m where m.organization_id=org and m.parent_id=target and m.active
     union all select m.id,m.properties from public.inventory_masters m join tree t on t.id=m.parent_id where m.organization_id=org and m.active
   ) select from tree where coalesce((properties->>'posting')::boolean,false)) then raise exception 'This location has posting descendants.'; end if;
  if exists(with recursive tree as (
     select m.id,m.parent_id,m.properties from public.inventory_masters m where m.organization_id=org and m.id=parent
     union all select m.id,m.parent_id,m.properties from public.inventory_masters m join tree t on t.parent_id=m.id where m.organization_id=org
   ) select from tree where coalesce((properties->>'posting')::boolean,false))
  then raise exception 'Use a grouping-only parent location.'; end if;
 elsif category='threshold' then
  if (fields->>'min') is null or (fields->>'target') is null or (fields->>'min')::numeric<0
   or (fields->>'target')::numeric<(fields->>'min')::numeric or coalesce((fields->>'order')::numeric,0)<0 then raise exception 'Invalid reorder quantities.'; end if;
  if nullif(fields->>'location','') is not null then perform private.inventory_master(org,(fields->>'location')::uuid,'location',enabled); end if;
  select m.id into sibling from public.inventory_masters m where m.organization_id=org and m.kind=category and m.parent_id=parent and m.id is distinct from target
   and nullif(m.properties->>'location','') is not distinct from nullif(fields->>'location','');
  if sibling is not null then raise exception 'A reorder rule already exists for this stock and location.'; end if;
 elsif category='series' and coalesce(code,'') !~ '^[A-Z0-9_-]{1,24}$' then raise exception 'Series codes use up to 24 uppercase letters, digits, underscores or hyphens.';
 end if;
 if target is null then
  insert into public.inventory_masters(organization_id,kind,name,code,parent_id,active,properties,identity_key)
  values(org,category,trim(label),nullif(trim(code),''),parent,enabled,fields,identity_data) returning * into saved;
 else
  update public.inventory_masters m set name=trim(label),code=nullif(trim(inventory_save_master.code),''),parent_id=parent,active=enabled,
   properties=fields,identity_key=identity_data,version=m.version+1 where m.organization_id=org and m.id=target returning * into saved;
 end if;
 perform private.inventory_audit(org,'master '||category,saved.id,to_jsonb(old),to_jsonb(saved));
 return to_jsonb(saved);
end $$;
create function public.inventory_masters_page(org uuid, category text default null, search text default '', after_name text default null,
 after_id uuid default null) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_agg(to_jsonb(m) order by m.name,m.id) from
 (select * from public.inventory_masters x where x.organization_id=org and (category is null or x.kind=category)
   and (after_name is null or (x.name,x.id)>(after_name,after_id))
   and not exists(select from regexp_split_to_table(
     regexp_replace(lower(trim(search)),'([[:digit:]])[[:space:]]*x[[:space:]]*([[:digit:]])','\1 \2','g'),
     '[[:space:]×]+') q(token)
      where token<>'' and strpos(lower(concat_ws(' ',x.name,x.code,x.properties->>'length',x.properties->>'width',x.properties->>'thickness',
       x.properties->>'dimension_unit',x.properties->>'grade',x.properties->>'finish',x.properties->>'aliases',
       x.properties->>'supplier_sku',x.properties->>'barcode',
       (select string_agg(a.value,' ') from jsonb_each_text(case when jsonb_typeof(x.properties->'attributes')='object' then x.properties->'attributes' else '{}' end) a
        join public.inventory_masters f on f.organization_id=x.organization_id and f.id::text=a.key
        where f.kind='field' and f.active and f.properties->>'searchable'='true'))),token)=0)
  order by x.name,x.id limit 100) m),'[]');
end $$;
create function public.inventory_targets(org uuid, search text default '', site uuid default null, after_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 perform private.inventory_assert(org);
 return coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from (select q.* from (
   select w.id,w.name,w.code,w.id as site_id,w.name as site_name,null::int as quantity,'site' as kind
   from public.factory_worksites w where w.organization_id=org and w.is_active and not w.history_only and w.completed_at is null
     and (site is null or w.id=site)
   union all
   select i.id,i.name,w.code,w.id,w.name,i.quantity,'item'
   from public.factory_work_items i join public.factory_worksites w on w.organization_id=i.organization_id and w.id=i.worksite_id
   where i.organization_id=org and i.state='live' and w.is_active and not w.history_only and w.completed_at is null and (site is null or w.id=site)
 ) q where (after_id is null or q.id>after_id) and strpos(lower(concat_ws(' ',q.name,q.code,q.site_name)),lower(trim(search)))>0 order by q.id limit 100) t),'[]');
end $$;
