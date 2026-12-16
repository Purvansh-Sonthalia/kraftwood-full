# Factory workflow and UI update

**Status: Approved and implemented locally.** The five product decisions below were confirmed before implementation.

## Scope and proposed behavior

| # | Feature | Proposed behavior |
|---|---|---|
| 1 | Supervisor permissions | Enabled Factory supervisors can create, edit, move and send items to the Recycle Bin individually or in bulk, update production, manage diagrams, and create, edit, deactivate, reactivate, complete and reopen worksites. Factory owners and admins retain exclusive access to Activity, Recycle Bin (including restore and permanent archive), Statuses/Priorities and Factory Access. Supervisors keep personal Settings. |
| 2 | Item status history | Add a timeline on each item for users who can view it. Show date, actor, source and destination stages, units moved, and optional remarks. Support both partial and whole-item updates, including whole-item moves from multiple stages. Show automatic stage changes with their reason, such as retirement reconciliation, and initial allocations when reliable records exist. |
| 3 | Duplicate item | Remove the button and its form, draft and save-again branches. Check for deployed clients using the old RPC operation before removing database support. Previously duplicated items retain their history and diagrams. |
| 4 | Worksite completion | Owners, admins and enabled Factory supervisors can mark an active worksite complete once it has at least one live item and every live item has all units in statuses marked Finished. Keep completion distinct from deactivation. Show completed sites separately and keep items readable. The same roles can reopen a site before work or item movement resumes. Bin and archive items do not count. |
| 5 | Status reorder | Replace the numeric order field with drag handles and an accessible keyboard reorder interaction. Support touch scrolling outside handles and give clear drag feedback. Save the whole order atomically with conflict detection and use it wherever stages are shown. |
| 6 | Priorities | Rename the tab to **Statuses/Priorities** and add priority management for names, colors, ordering and default selection. Seed Normal, High and Urgent for each organization. Retire in-use priorities with explicit confirmation and reassignment. Priorities have no Finished flag. |
| 7 | Dashboard | Remove Recent Activity and its dashboard query. Show aggregate and per-worksite stacked progress bars by ordered stage, with counts, percentages and a Finished total. Use units as the denominator, label segments through a legend, and link applicable segments to matching Work Items filters. Separate completed and active worksites. |
| 8 | Activity | Add checkbox filters for categories and roles, including **Exclude admins and owners**, plus actor, date range and text search. Default to business changes and keep reads, media and failures available as opt-in categories. Keep details expandable and apply filters across all history before pagination. |
| 9 | Diagrams | Give item attachments a consistent gallery and viewer. Provide previous/next attachment, a document button that opens the item's PDF list and viewer, and separate Previous/Next page controls for PDFs. Keep zoom, show attachment and page counts, and support arrows and Escape on keyboard. Let anyone who can view an attachment download its original image or PDF. |
| 10 | Item form | Main fields in order: Name; Quantity and Dimensions; optional Target Date and Priority; Notes; Diagrams. Group pairs side by side where space allows and stack in the same order on phones. Put the worksite selector in the creation context above the main fields when no site is selected. Keep quantity-reduction controls next to Quantity when needed. Show existing and pending diagrams when editing. |
| 11 | Navigation | Use Next.js routes and links following Attendance's shell conventions. Give dashboard, site list/detail, item list/detail, settings and restricted pages direct URLs. Store committed filters in query parameters. Preserve relevant context on reload and browser back/forward, and close overlays before navigating back on Android. |
| 12 | UI cleanup | Review all touched views at narrow, medium and desktop widths, in both themes. Align buttons, inputs, labels and section edges. Standardize spacing, rounding, icon sizes and touch targets. Check long text, gallery tiles, empty/loading/error states, dialogs, keyboard focus and safe areas. |

## Confirmed product decisions

1. **Supervisor scope and deletion.** Every enabled supervisor gets organization-wide Factory permissions from the table above, including worksite lifecycle changes and diagram removal. Item deletion sends it to the Recycle Bin. Only owners and admins can recover or permanently archive it.
2. **Completed worksites.** Completed sites stay readable. Owners, admins and enabled supervisors can complete and reopen a site. A restore or move into a completed site requires reopening. When an admin configuration change would invalidate completed sites, show which sites are affected and require confirmation before reopening them in the same transaction.
3. **Priorities.** Leave the picker optional and use the configured default when skipped. Normal is the initial default. Require a replacement when retiring an in-use priority.
4. **Diagrams.** The document button opens PDFs in the in-app viewer. All authorized viewers can also download the original attachment.
5. **Activity and old remarks.** One checkbox hides actions by both owners and admins. Existing status changes appear where their recorded allocations can be reconstructed reliably. Remarks become available for new changes.

## Implementation order

### 1. Stabilize the Factory worksite split and authorization

- Check whether migration 0021 is already applied before deciding how to ship prerequisite corrections. Keep applied migrations immutable. Review the pending legacy migration edits so the upgrade and clean install paths converge.
- Diagram upload, storage authorization and finish functions from 0018 still join Attendance worksites. Route them through Factory worksites, including the API preview path and upload retry path.
- The current 0021 backfill selects only sites with current work items, but the newly redirected historical foreign key also needs sites represented by item move history. Preserve historical-only site records for references and Activity labels without silently importing them into the operational directory. Keep attendance-only sites with no Factory work or history outside Factory. Use a forward fix where the migration has already applied, and fix the upgrade path before rollout where 0021 is still pending.
- Centralize operation permissions in database helpers with a write allowlist and apply the same capabilities to navigation, direct route access and individual UI controls. Cover ordinary writes, batch updates, diagram storage and endpoints, and privileged settings separately. Keep access checks on request replay and upload retries, and derive the organization from authenticated membership plus the selected context.
- Split the existing Manager flag into production write and admin capabilities. The current flag controls caching, pending uploads, settings, page visibility and actions together. Fetch account settings and admin-only datasets separately so personal Settings never needs the supervisor roster. Recheck role and authorization across organization changes, reconnects and access revocation.

### 2. Add production state and configuration

- Record one structured status event per committed mutation, including its request ID, organization, item, actor, timestamp, quantity transitions and historical label snapshots. Store trimmed optional remarks with the event in the same transaction. A replay or rejected stale update must not create another entry. Establish how reliably old audit rows can reconstruct transitions before selecting a backfill. Reuse the structured event in Activity rather than displaying both it and its underlying row changes.
- Add recorded worksite completion, actor and time. Use the same transaction lock for completion and competing item actions, and handle configuration changes that affect the Finished totals. Keep previous completion/reopen actions in Activity. Make the completion check authoritative on the server while showing the reason for any disabled action.
- Migrate text priorities to stable organization-scoped IDs with a data backfill. Keep renamed priorities selected in filters and drafts by ID, handle older payloads during rollout, and retain historical labels for audit. Use one sortable list interaction and separate atomic, version-checked saves for statuses and priorities. Remove position editing from forms. Verify first and last moves, default replacement, and a competing edit during reorder.

### 3. Move Factory to routes and rebuild the main screens

- Introduce a shared authenticated route layout for organization context, shell and upload queue. Use links for tab and item/site navigation. Use query state for search, status, priority, deadline, worksite state and Activity filters. Use stable IDs for links, validate unknown IDs, and guard unsaved access edits and item drafts on navigation. Keep local modal state ephemeral unless needed for a deep link.
- Split the current single screen by feature as it moves to routes. Load only the data each route needs. Dashboard should use grouped organization/site/status totals, with no Activity request or item attachment payload. Use targeted list and detail pagination where it replaces repeated full-list loading. Avoid fetching on every keystroke, and preserve URL filters and return position where practical.
- Rebuild item form, status timeline, site completion controls and dashboard, and remove Duplicate from the UI and unused client paths. Share stage/priority labeling and progress calculations across dashboard, lists and detail. Verify form drafts, quantity reduction, due dates and existing diagrams through edit and save.

### 4. Rebuild Activity and Diagrams, then review the UI

- Give Activity stable event categories and cursor pagination over logical events. The current client filters raw pages of 100 and groups them after loading, which can hide older matches or split one action across pages. Apply role, category, actor, dates and search on the server. Define displayed dates and filter bounds in the same timezone. Preserve labels and interpretation for historical records that predate the worksite and priority changes.
- In Diagrams, keep attachment and PDF page navigation separate. Cancel stale loads on fast changes, revoke object URLs, lazily load visible thumbnails, and preserve private no-store delivery. Authorize original downloads against the same organization, item and attachment visibility rules as previews, with an authenticated endpoint and a safe attachment filename. Keep the bucket private and record authorized downloads as media events. Check older previews, removed files, failed uploads and rapid photo/PDF switching. Make keyboard controls and dialog focus work with browser and Android back behavior.
- Review responsive layouts once the flows are wired together. Use existing theme tokens and shared form components where they fit. Check modal field order, focus and sticky actions with the mobile keyboard, especially while attaching or editing diagrams.

## Verification and rollout

- Exercise both clean installation and upgrade from representative data with a current item site, a move-history-only site, attendance-only sites, old priorities and old diagrams. Confirm that Attendance can still manage its own sites and that new Factory sites can upload and display diagrams.
- Check owner, admin, enabled supervisor, disabled supervisor and cross-organization access at the UI, direct URL, RPC and media boundaries, including original downloads. Cover permission revocation while an upload is queued and stale or replayed writes.
- Compare stage totals and worksite completion across partial moves, multiple finished statuses, reopened sites, restore, status retirement and changes to the Finished flag. Confirm expected conflicts and no duplicated history on retry.
- Check reorder with touch, keyboard and pointer, and verify focus and scrolling. Exercise URL reload, browser back/forward, Android back, filters and switching organizations. Review both themes and small phone through desktop sizes.
- Run the Factory lint, typecheck and build and the affected database regressions before rollout. Apply approved forward migrations before shipping the app changes and verify compatibility with existing app clients during rollout.
