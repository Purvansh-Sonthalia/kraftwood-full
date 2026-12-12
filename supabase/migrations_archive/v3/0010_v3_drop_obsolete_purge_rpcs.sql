-- Superseded by preview/purge_employees_not_present_after (0009).

drop function if exists public.purge_employees_unmarked_since(uuid, date);
drop function if exists public.preview_purge_employees_unmarked_since(uuid, date);
drop function if exists private.is_marked_present(numeric, text);
