# Kraftwood Factory Inventory — Implementation and rollout

Inventory lives under `/inventory` in Factory and uses the same Supabase identity and organization. This document connects the [integration plan](factory-inventory-integration-plan.md) and [TallyPrime feature selection](factory-inventory-tally-feature-study.md) to the implementation.

## Access and routes

The Inventory route owns its layout, menus and authorization, outside the Factory catch-all. It uses the root auth/theme providers and the shared authenticated Supabase client. Active owners and admins have automatic operational access, manage period settings, and manage supervisors from Factory Access. A supervisor needs both Factory access and the Inventory toggle. Revoking Factory access clears Inventory access, and granting Factory access again leaves Inventory off. Users with operational access can follow item or site **Material costs** links.

The Gateway opens Masters, Transactions, Reports, Activity, Configure and Period settings. A master, posted voucher or saved layout has a stable URL with organization context. Entry controls are Kraftwood components inspired by the supplied reference’s compact Gateway and voucher grid, with scoped Go To, F12 Configure, and overlay pickers. No source or assets from the unlicensed reference are included.

Configure stores revisioned preferences per organization in Supabase, so every Inventory user in that organization sees the same field visibility, captions and order. Operators, including owners and admins, can configure screens. Required identity, posting, reporting and period fields cannot be hidden. Hidden optional fields remain in form state so editing a record does not erase their existing values. Extra stock-item fields are created under Masters → Custom fields and attached to a material family; arbitrary new voucher/report fields are not supported.

## Database and posting

- `0023_inventory_foundation.sql`: Inventory grants, master catalog, units, location hierarchy, vouchers, stock layers, movement and cost ledger, access and read RPCs.
- `0024_inventory_posting.sql`: editable drafts, transactional preview, posting review token and idempotency, FIFO stock changes, historical job-cost links, cancellation and reversal.
- `0025_inventory_reports_evidence.sql`: private Inventory evidence, report sources, saved views, custom field catalog and export audit.
- `0026_factory_inventory_access.sql`: supervisor Inventory toggle in Factory Access, eligibility enforcement and automatic revocation.
- `0027_inventory_standard_receipts.sql`: normal receipts handle first-stock entry, including unposted legacy opening drafts and presets.
- `0028_inventory_manager_access.sql`: owners and admins inherit Inventory access, and organizations receive starter Inventory masters without a supervisor grant.
- `0029_inventory_ui_configuration.sql`: revisioned organization-level screen preferences and audited configuration read/save RPCs. The preference table has RLS enabled and no direct client access.

FIFO is per exact material variant and physical source. Receive stock creates layers for initial and later stock entries, and transfers keep each layer’s sequence and cost. An issue deducts stock and allocates material cost in one transaction. A linked job return restores original layer value and reverses cost, with last-issued-first applied when individual sheets cannot be identified. Supplier returns require available stock from the linked receipt. Posted corrections create linked reversals and preserve the original. A count reviews the balance version, then posts the difference from the reviewed book quantity. Shortages can use FIFO or a selected layer.

Posting observes the same organization lock as Factory. The transaction rechecks grant, draft version, review token, Factory target, stock eligibility, period, layer balances and reference limits. A preview runs the same posting logic inside a rolled-back subtransaction. Submitted request IDs are bound to the actor and payload, including after a successfully committed response is lost. Stock and cost are authoritative PostgreSQL decimals.

Material identity is family plus normalized dimensions and other identifying attributes; searchable descriptions and alternate conversion settings can change without rewriting prior ledger records. Changed identity or base unit after posting requires a new variant. Locations can be nested but grouping locations do not hold stock. Store Manager controls include named voucher presets, numbering series, reasons, reorder thresholds and typed custom fields. Custom fields support text, choice, number, measurement, date and yes/no values, plus required, searchable, reportable and identifying flags. A stock-item editor shows the active definitions for its family and retains inactive definition values on edits.

The Configure screen covers stock-item and other master forms, voucher entry/register, report and Activity controls, and Period settings. Operators can show/hide optional controls, change captions and reorder controls within their form section. Field IDs are stable across caption changes. Custom stock-item fields discovered on a family form can also be configured. These preferences affect presentation; they cannot change authorization, posting validation, FIFO or ledger behavior.

## Reports and evidence

Report sources include Stock, FIFO Layers, Ageing, Reorder, Movement Register, Voucher Register, Receipt History, Material Costs, Physical Counts, Waste and Activity. The report builder lets the operator choose output columns, labels, nested filters, total filters, grouping, aggregations, calculated columns, month/location comparisons, sort order, decimals and PDF orientation. Cost, movement, and receipt reports can filter on posting or document dates. Report layouts may be personal or shared. Pinned layouts appear in the Gateway, and a report link carries its configuration. A cost sheet can group net material expenditure by Factory worksite, item or variant, with direct-to-site allocations separately identifiable.

The server uses an authenticated report endpoint with allowlisted SQL fact sources and validates each requested configuration. Numeric aggregation uses fixed-point arithmetic and leaves totals blank for quantities with incompatible units. The server returns 100 display rows per page and aggregates totals from the matching source data. The SQL fact ceiling is 20,000 rows, and PDF exports have a 5,000-row ceiling. Narrowing the period or applying exact variant, location, worksite, item or voucher filters on compatible sources reduces the query scope. Screen, CSV, Excel and PDF use the same report result. CSV text is escaped against spreadsheet formulas. Activity records inventory posts/corrections, grant and period changes, master saves, evidence and exports.

Voucher evidence accepts PDFs and images up to 25 MB. The Inventory route inspects file signatures, uses a timed reservation and uploads through the caller’s authenticated Supabase client. The separate `inventory-private` bucket checks the Inventory grant and voucher evidence record. Replacements take effect when the new upload is confirmed. Removed files remain referenced in audit history.

### Report implementation limits

Report output uses the recorded base or entered unit. Quantity and base-rate columns can also display a configured alternate unit. Values remain blank if a contributing variant has no conversion for that unit. Report layouts support per-column precision, configurable ageing bands and a Gateway view for stock with no usage in the last 30 days. Common identity filters narrow the source query in SQL. More complex filters and aggregation run in the authenticated Next.js report route over the bounded set of source facts, so production volumes still need benchmarking.

## Verification and rollout

1. Apply additive migrations in a disposable/staging database first. Local clean and legacy-upgrade runs use PGlite. The SQL checks cover grants, dimension identity, multi-line rollback, FIFO, returns, transfers, stale counts, linked reversals, evidence authorization and historical costs. Verify configuration isolation by organization, stale-revision conflicts, audit entries, and protection of required fields.
2. Lint, type check and build Factory. The local browser smoke uses mocked Supabase responses for Inventory-only landing, mobile pickers, draft review and posting, the cost report route and revoked access. The local Next.js report test checks CSV escaping, numeric Excel cells, PDF output, and denied exports. Staging still needs a live Storage round trip, concurrent issue testing, report volume checks, and Android Back verification.
3. Apply the reviewed Inventory migrations before deploying the Factory app. Owners and admins grant the pilot supervisor both permissions in Factory Access. Inventory evidence and report routes ship with Factory.
4. Enter starting stock through Receive stock by exact variant, location and approved rate. Reconcile quantities and values against physical stock before routine issuing. In a rollout issue, revoke or pause access while retaining the ledger and audit history.
