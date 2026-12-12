# Archived migrations

- `v3/` — incremental migrations through v3 (0018). Superseded by `supabase/migrations/0001_v4_*` … `0006_v4_*`.
- Regenerate v4: `node scripts/build-v4-migrations.mjs` from repo root (overwrites `supabase/migrations/0001_v4_*` … `0006_v4_*`). Keep **only** those six files in `supabase/migrations/` — do not copy v3 SQL back into that folder.

After editing the builder or archive, always run a full `pnpm db:reset:linked` (or local `db:reset`) before `db push` on a dirty database.
