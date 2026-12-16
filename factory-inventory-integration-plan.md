# Factory Inventory integration plan

**Status: Ready for approval.** Dimension-specific stock, FIFO, full Inventory operator access, manual opening entries, item and worksite material cost sheets, and custom CSV, Excel and PDF reports are agreed. Implementation is pending approval of this revision.

The companion [TallyPrime feature study](factory-inventory-tally-feature-study.md) details the proposed additions and the controls the operator should be able to configure. Review both documents before approving implementation.

## What the inventory manager will do

Inventory will live at /inventory inside Factory, using the existing Kraftwood sign-in and organization. Factory remains the authority for worksites and work items. Inventory owns stock, vouchers and costs. One issue entry deducts stock and attaches its material cost to the job.

1. **Receive stock.** Add 20 sheets of a selected plywood variant at the entered rate per sheet. Record the destination and optional supplier and document reference. Search variants by length, width, thickness, grade or code. For example, 2440 × 1220 × 18 mm and 2440 × 1220 × 12 mm have separate balances and cost layers. Normalize dimensions into a common unit for search and duplicate checks.
2. **Check stock.** See how many sheets of that exact variant remain, where they are, when they came in, and their FIFO value. Start with Main Store and add real stores, racks or bins as needed. Track a reusable offcut separately only if the manager plans to count and reuse it.
3. **Issue stock.** Select the variant, quantity, source and Factory work item, with a cost preview. An issue charges the job. A linked return puts unused stock back and reduces the job cost. Waste already issued to that job is shown as waste within its cost.
4. **Review material cost.** From a Factory item, open a material cost sheet with the issued quantities, returns and FIFO costs. A worksite sheet combines its item costs and separately shows site-only material costs. Include per-unit material cost when the report identifies the production quantity used as the denominator.

## Launch scope

| Area | What to build |
|---|---|
| Masters | Material families and variants, groups, units and conversions, storage locations, supplier references, optional reorder levels, and search/create/alter/deactivate. |
| Daily vouchers | Opening, inward, outward to jobs/sites or a general purpose, location transfer, linked job return, linked supplier return, wastage/damage, and physical count adjustments. Use one compact multi-line editor with drafts, retained numbering, date, source/destination, notes, and a controlled reversal or correction. Allow copying an earlier voucher into a new draft for repeat entries. |
| Ready-to-use reports | Stock by dimension and location, movement register, purchase-rate history, remaining FIFO layers and stock ageing, low-stock/reorder, wastage, count variances, item and worksite costs, and Inventory Activity. All are starting points for custom views. |
| Operator workflow | A compact Gateway, keyboard-first line entry and selection, quick search, contextual inline master creation, a visible shortcut panel, and mouse/touch alternatives. Verify safe shortcut mappings in the actual browser. Use an original Kraftwood design informed by the reference screens. |

These features cover useful store work beyond the plywood example, especially stock counts, supplier returns, locating material, and spotting what needs reordering. Accounting ledgers, statutory reports, payroll, purchase-order management, automated BOM consumption and Tally synchronization stay outside this scope. [TallyPrime inventory guidance](https://help.tallysolutions.com/inventory-tally/) · [TallyPrime keyboard reference](https://help.tallysolutions.com/keyboard-shortcuts-tally-prime/)

## What the reference repo actually provides

Reviewed the tracked source at [Tally Clone commit `db5069c`](https://github.com/ahmadrzaa/Tally-clone/tree/db5069cf6847be0fc4443a1f70523aaa7a30112b). The public demo did not load during this review. The findings below are from source inspection.

| Reference screen | Present in source | What Factory Inventory needs |
|---|---|---|
| Gateway, header and right panel | Dense menu organized under Masters, Transactions and Reports, keyboard-highlighted rows, context bars, and a right panel for function keys. The Gateway uses React Router. | Recreate the interaction in Factory's own design with actual organization and period context, accessible links, enabled commands, deep URLs, and reliable Back behavior. |
| Inventory Info and Stock Item Creation | Stock item creation with opening quantity and rate. Display and Alter are disabled in Inventory Info, as are unit controls. Stock items are appended to browser storage. | Search, Create, Alter and deactivate materials. Add groups, base units and approved conversions, and a location tree. Post opening quantities and rates through a voucher. |
| Inventory Voucher Creation | A Stock Journal-style form with one source and one destination item, quantity and rate. Accept appends form data to browser storage. There is no location, Factory reference, stock posting, or multi-line workflow in this screen. | Use the source/destination layout for transfers. Build one multi-line voucher editor with fields and validation driven by transaction type, authoritative posting, draft editing and reversal. |
| Stock Summary | A compact table reading opening quantities and rates from stock item records. The calculation does not read posted inventory movements. Its Gateway destination lacks a matching route in `App.js`. | Implement a working report route whose opening, inward, outward and closing totals reconcile to the stock ledger, with location filters and voucher drill-down. |
| Keyboard, print and reports | Basic Gateway arrow and Enter handling and a global key hook. Some accounting screens offer printing/PDF. | Build a scoped command registry, line navigation, contextual Create/Alter, predictable focus, safe posting and inventory-specific printing. Add location, movement, rates, wastage and Factory costing reports. |

The package uses React Scripts and React Router. Inventory data lives in `localStorage`. The reviewed tree has no SQLite runtime or shared inventory backend. The checkout has no visible license or reuse grant. Use it as the reference for every Inventory screen, with original Kraftwood designs and code. Use KhataOS's keyboard map as a secondary behavioral reference. [Tally Clone tree](https://github.com/ahmadrzaa/Tally-clone/tree/db5069cf6847be0fc4443a1f70523aaa7a30112b) · [GitHub guidance on repository licensing](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository) · [KhataOS keyboard map](https://khataos.org/docs/research/tally-shortcuts/) · [KhataOS license](https://github.com/khataos/khataos/blob/main/LICENSE)

## FIFO, posting and audit

- **FIFO in INR.** An opening entry or receipt creates a layer for that variant with its own quantity and rate. Issue from the oldest available layers at the selected physical location, with a stable sequence for ties. Transfers carry the original layer date and cost. Job returns reverse the actual issue layers at their original cost. For an unmarked partial return across multiple layers, default to reversing the last layer consumed first and show the operator the breakdown. Supplier returns link to the original receipt and require stock from that receipt. Use exact decimals and keep posted issue costs fixed. Positive adjustments require a defensible rate; recording an older supplier document date does not recost posted issues. [TallyPrime FIFO reference](https://help.tallysolutions.com/costing-methods/)
- **Example.** Receive 20 sheets at ₹1,000, then 10 at ₹1,200. Issue 25 from that store. The job costs **₹26,000**, and five sheets worth ₹6,000 remain. Return two from the most recently consumed layer and the job cost drops to **₹23,600**, with seven sheets worth ₹8,400 in stock.
- **Atomic posting.** Build organization-scoped masters, vouchers/lines, immutable movements, FIFO layers and layer allocations, balances, cost allocations, saved reports, audit and idempotency records in Supabase forward migrations. Validate all lines together and lock stock/residual layers in a consistent order. Block negative stock, excess returns, stale counts and invalid Factory targets. Coordinate eligibility checks with Factory writes so item moves and site closures cannot race a posting. A repeated request cannot double-post. Corrections use linked reversals with a reason and check whether later issues or returns make a reversal unsafe.
- **Full Inventory operator.** Authorized owners/admins assign or revoke the Inventory grant. A granted operator can manage masters, enter and post movements, run stock corrections and reversals, see costs, build reports and export. The Inventory grant does not confer Factory production write access. Provide a filterable Activity screen with actor, time, action, voucher/master, changes and reason; record opening entries, posts, reversals, rate corrections, master edits, grant changes and report exports. The operator can view/export Activity. Posted ledger and audit records remain protected from deletion or rewriting.

## Report builder and exports

Let the operator build a blank report or customize any standard view. Choose fields from inventory data, reorder and rename columns, add filters, change sort order, group and subtotal, compare periods or locations side by side, and add calculated columns with compatible units and currencies. Save named layouts for reuse and drill into the original movements and purchase layers.

Data sources include stock balances, FIFO receipt layers, movements, vouchers, purchase rates, adjustments, waste, Factory job/site cost allocations and audit events. For example, group issues by worksite → item → plywood dimensions, add quantity issued, quantity returned, and net FIFO cost. A different saved layout can show purchases by supplier, variant and period. The builder allows combinations supported by recorded data and joins cost and stock records at the correct detail level to prevent duplicate totals. Calculations use structured formulas rather than raw SQL.

Export the full filtered result, including selected columns, names, order, grouping and totals, as **CSV, spreadsheet (.xlsx) or PDF**. Keep quantity and currency fields numeric in spreadsheets. Large exports can run as background jobs when needed, with the same organization and access checks as the screen.

## Factory integration and cutover

- Reuse the Factory app root and auth. Give /inventory a feature-scoped layout and permission-aware entry so an inventory-only operator can work without Factory production access.
- Use narrow read RPCs exposing eligible Factory sites/items, codes, quantities and version context. Use factory_worksites, the Factory directory introduced in migration 0021, and skip Attendance worksites. Exclude inactive, completed, historical, bin and archived targets for new issues. Linked returns/reversals can use original allocations after a target closes. Capture site, item and labels as of posting so historical worksite costs survive item moves or renames.
- Keep factory_work_item_materials reserved. Inventory cost allocations power the cost sheets and permission-gated Factory links. Reports can group by work item and worksite. There is no current client directory; add that dimension later if an authoritative client mapping is identified.
- Enter existing stock one entry at a time by variant, location and approved rate. When original purchase layers are known, enter separate lines in oldest-first order. When only a reviewed total and rate are known, make a single opening layer and record its basis. Reconcile quantities and opening value against the count before enabling first live issues.
- Keep the ledger authoritative with transactional balance and cost projections. Paginate register and picker reads, aggregate reports on the server, and refresh affected rows and balances after mutations. Reconcile the projections to the ledger and verify backup recovery before cutover.

## Delivery and verification

1. Approve the revised scope, then prototype the Gateway, exact-dimension material picker, receive/issue grid and a custom job-cost report.
2. Implement access, masters, FIFO and auditable posting. Add all movement types and the Activity screen.
3. Wire Factory pickers and cost sheets, the report builder, and CSV/XLSX/PDF exports.
4. Pilot with the inventory manager, reconcile manual opening entries, then cut over.

Verify distinct dimensions never share stock, the two-rate FIFO example and linked returns reconcile, transfers preserve cost and do not charge jobs, and site totals include each cost once. Test concurrent issues, late receipts, count conflicts, stable historical allocations after moves, rejected and retried vouchers, operator access and immutable Activity. Compare custom report totals and filters across screen, CSV, Excel and PDF.

## Approval

Scope confirmed: item and worksite reports show material cost only, with configurable columns and printable/exportable totals. Customer invoicing, selling prices, labour and taxes as billing line items are outside this plan. Approve this revision to start implementation.
