-- Permanent media deletion must go through prepare/storage-remove/finish in the client.
-- The one-shot RPC can remove database rows without deleting Storage objects.
drop function if exists public.factory_recycle_purge(uuid,text,uuid);
