# Kraftwood workspace

This mother repository groups the app repositories as Git submodules and owns their shared Supabase backend.

## Repositories

- `kraftwood-attendence/` — attendance app
- `kraftwood-factory/` — factory app
- `supabase/` — the single canonical Supabase project: configuration, migrations, database tests, seed data, and Edge Functions

Both apps use the same Supabase project. Keep its schema in this root `supabase/` folder only; do not copy migrations into either app repository. Add and review schema changes here, then push them once from this repository so both apps use the same migration history.

Factory Inventory uses the Factory app's `/inventory` route. Its end-to-end scope, workflow, database boundaries and rollout decisions are documented in [the Inventory implementation plan](factory-inventory-implementation-plan.md). Inventory screen configuration is organization-shared and stored in Supabase; apply `0029_inventory_ui_configuration.sql` with the linked database workflow after reviewing the migration.

## Database workflow

Install the Supabase CLI and Docker, then run commands from the mother repo root:

```bash
supabase start
pnpm db:reset
pnpm db:test
pnpm db:push:linked
```

`supabase db reset --linked` is destructive and resets the linked remote database. Back up any data you need before running it. Link this mother repo to the intended Supabase project with `supabase link` before using linked commands.

The attendance app's `pnpm db:push:linked`, database reset, and function deployment scripts point the Supabase CLI at this mother repo's root. Direct CLI commands from either app directory are not the schema source of truth. Regenerate the squashed v4 migrations with `pnpm db:build:v4` from this root.

## App development

Install and run each app from its own directory. See [attendance setup](kraftwood-attendence/README.md) and [factory setup](kraftwood-factory/README.md).

Clone this workspace with its app repositories using:

```bash
git clone --recurse-submodules <mother-repo-url>
```
