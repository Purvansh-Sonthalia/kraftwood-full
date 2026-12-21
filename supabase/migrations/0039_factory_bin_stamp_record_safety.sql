-- Trigger records only expose the columns belonging to the table that fired them.
create or replace function private.factory_bin_stamp() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='factory_work_items' then
    if new.state is distinct from old.state then
      if new.state='bin' then new.binned_at:=now(); new.binned_by:=auth.uid();
      elsif old.state='bin' then new.binned_at:=null; new.binned_by:=null; end if;
    end if;
  elsif tg_table_name='factory_item_attachments' then
    if new.removed_at is distinct from old.removed_at then
      if new.removed_at is null then new.removed_by:=null;
      elsif old.removed_at is null then new.removed_by:=auth.uid(); end if;
    end if;
  end if;
  return new;
end $$;
