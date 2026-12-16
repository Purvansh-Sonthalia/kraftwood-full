create table public.inventory_configurations (
 organization_id uuid primary key references public.organizations(id) on delete cascade,
 revision integer not null default 1 check (revision > 0),
 screens jsonb not null default '{}'::jsonb check (jsonb_typeof(screens)='object')
);
alter table public.inventory_configurations enable row level security;
revoke all on public.inventory_configurations from public,anon,authenticated;

create function public.inventory_configuration(org uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare settings public.inventory_configurations;
begin
 perform private.inventory_assert(org);
 select * into settings from public.inventory_configurations where organization_id=org;
 return jsonb_build_object('revision',coalesce(settings.revision,0),'screens',coalesce(settings.screens,'{}'::jsonb));
end $$;

create function public.inventory_save_configuration(org uuid, expected_revision integer, new_screens jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare current_settings public.inventory_configurations; saved public.inventory_configurations;
begin
 perform private.inventory_lock(org);
 if new_screens is null or jsonb_typeof(new_screens)<>'object' or octet_length(new_screens::text)>100000 then
  raise exception 'Invalid Inventory configuration.';
 end if;
 if exists(
  select from jsonb_each(new_screens) screen
  where screen.key !~ '^[a-z0-9._-]{1,80}$' or jsonb_typeof(screen.value)<>'object' or exists(
   select from jsonb_each(screen.value) setting
   where setting.key !~ '^[a-z0-9-]{1,100}$' or jsonb_typeof(setting.value)<>'object' or
    exists(select from jsonb_object_keys(setting.value) as props(key) where props.key not in ('visible','label','order')) or
    (setting.value ? 'visible' and jsonb_typeof(setting.value->'visible') is distinct from 'boolean') or
    (setting.value ? 'label' and (jsonb_typeof(setting.value->'label') is distinct from 'string' or length(setting.value->>'label')>80)) or
    (setting.value ? 'order' and (jsonb_typeof(setting.value->'order') is distinct from 'number' or (setting.value->>'order') !~ '^[0-9]{1,5}$'))
  )
 ) then raise exception 'Configuration contains an invalid screen or field preference.'; end if;
 if exists(
  select from jsonb_each(new_screens) screen cross join lateral jsonb_each(screen.value) setting
  where setting.value->>'visible'='false' and (
   (screen.key like 'masters.%' and setting.key in ('name','base-unit','family')) or
   (screen.key='masters.variant' and setting.key in ('length','width','thickness')) or
   (screen.key='masters.threshold' and setting.key in ('min','target','stock-variant')) or
   (screen.key='masters.field' and setting.key in ('family','field-type')) or
   (screen.key='masters.series' and setting.key='series-code-uppercase') or
   (screen.key='transactions' and setting.key in ('movement','document-date','stock-variant','source-location','destination-location','quantity','counted-quantity','unit')) or
   (screen.key in ('reports','activity') and setting.key in ('report-source','period')) or
   (screen.key='settings' and setting.key='reason')
  )
 ) then raise exception 'Required Inventory fields cannot be hidden.'; end if;
 select * into current_settings from public.inventory_configurations where organization_id=org for update;
 if not found then
  if expected_revision is distinct from 0 then raise exception 'Configuration changed. Reload and try again.'; end if;
  insert into public.inventory_configurations(organization_id,revision,screens) values(org,1,new_screens)
   returning * into saved;
 else
  if expected_revision is distinct from current_settings.revision then raise exception 'Configuration changed. Reload and try again.'; end if;
  update public.inventory_configurations set revision=revision+1,screens=new_screens
   where organization_id=org returning * into saved;
 end if;
 perform private.inventory_audit(org,'screen configuration',null,
  jsonb_build_object('revision',coalesce(current_settings.revision,0),'screens',coalesce(current_settings.screens,'{}'::jsonb)),
  jsonb_build_object('revision',saved.revision,'screens',saved.screens));
 return jsonb_build_object('revision',saved.revision,'screens',saved.screens);
end $$;

revoke all on function public.inventory_configuration(uuid) from public,anon;
revoke all on function public.inventory_save_configuration(uuid,integer,jsonb) from public,anon;
grant execute on function public.inventory_configuration(uuid) to authenticated;
grant execute on function public.inventory_save_configuration(uuid,integer,jsonb) to authenticated;
