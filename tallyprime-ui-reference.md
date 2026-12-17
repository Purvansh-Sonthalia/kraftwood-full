# TallyPrime UI Reference

> **Scope:** A screen-by-screen reference to TallyPrime’s visible interface and keyboard-first interaction model. Prepared 17 December 2026 from Tally Solutions’ current help and product materials. This is a UI reference, not a bookkeeping tutorial.
>
> **Screenshot note:** The screenshots below are real Tally Solutions images embedded from its public documentation and product pages. They were not captured from the Kraftwood environment, which does not have a running TallyPrime client available. The image’s source/release context is identified where known. TallyPrime’s layouts change with release, enabled company features, country/statutory setup, security role, and custom TDLs; a user’s screen may therefore differ.

## Contents

- [1. At a glance](#1-at-a-glance)
- [2. Gateway of Tally (home screen)](#2-gateway-of-tally-home-screen)
- [3. Go To, Switch To, and search](#3-go-to-switch-to-and-search)
- [4. Common screen anatomy](#4-common-screen-anatomy)
- [5. Masters and selection lists](#5-masters-and-selection-lists)
- [6. Voucher entry screens](#6-voucher-entry-screens)
- [7. Reports and drill-down](#7-reports-and-drill-down)
- [8. Dashboard](#8-dashboard)
- [9. Browser reports (separate interface)](#9-browser-reports-separate-interface)
- [10. Keyboard-only flow](#10-keyboard-only-flow)
- [11. What varies by installation](#11-what-varies-by-installation)
- [12. Screenshots and sources](#12-screenshots-and-sources)
- [Appendix A — Detailed shortcut reference](#appendix-a--detailed-shortcut-reference)

## 1. At a glance

TallyPrime is a dense, keyboard-oriented desktop application. Most work follows the same pattern: open a function from Gateway or Go To, move through fields with `Enter`/`Tab`, use the contextual function-key bar to expose screen-specific actions, save with `Ctrl+A`, and use `Esc` to back out. The keyboard and mouse are both supported.

The home screen and data-entry/report screens have a recognizable common frame:

- a **top menu** for company, data, exchange, navigation, import/export, sharing/printing, and help;
- a **company/date context** area, when relevant;
- a **main work area** (menu, form, voucher, report, or dashboard);
- a **right-side action bar** listing keys that apply to the current screen;
- a **bottom action bar** in modern releases, showing common actions and their shortcuts.

The action bars are contextual. For example, `F10` is “Other Masters” on master screens but “Other Vouchers” in voucher entry. `F2` is used for date/period, with its exact label depending on screen and modifier. Always read the visible bar before relying on a shortcut.

## 2. Gateway of Tally (home screen)

Gateway is the main launch point after a company opens, unless startup is configured to show Dashboard. The central menu groups common work into **Masters**, **Transactions/Vouchers**, **Utilities**, and **Reports**. Common report links may include Day Book, Balance Sheet, Profit & Loss A/c, Stock Summary, Ratio Analysis, and Display More Reports. The precise menu depends on features enabled for the company and access rights.

The left-side company information area can show the current period and date, loaded company names, and last transaction date. The right-side bar offers home-screen actions such as `F2: Date` and `F3: Company`; modified shortcuts expose related period/company actions.

![Official TallyPrime Gateway of Tally screenshot](https://resources.tallysolutions.com/wp-content/uploads/2026/11/Gateway-of-Tally-1024x612.png)

*Real product screenshot published by Tally Solutions in November 2026. [Source article: TallyPrime’s Advanced Interface](https://tallysolutions.com/tally/tallyprime-advanced-interface-features-benefits/).*

## 3. Go To, Switch To, and search

### Go To (`Alt+G`)

Go To opens a searchable list of reports, masters, and actions. Type a name or part of a name, then select the result. Go To opens the selected destination over the current screen, so closing it can return to the earlier task. It is useful when you know what you want but not which menu contains it.

### Switch To (`Ctrl+G`)

Switch To also takes you to another screen, but it is intended to change the active task rather than leave a return path to where you started. The top menu presents Go To and Switch To together in supported releases.

### SmartFind

Recent releases also describe SmartFind for locating records in masters and transactions across open companies. Availability and its exact entry point depend on the installed release and company context. Don’t confuse it with Go To: Go To finds a screen/action; SmartFind searches data records.

![Official TallyPrime Go To screen](https://resources.tallysolutions.com/wp-content/uploads/2026/11/Go-To-feature-1024x607.png)

*Real TallyPrime Go To screenshot. [Source article: TallyPrime’s Advanced Interface](https://tallysolutions.com/tally/tallyprime-advanced-interface-features-benefits/).*

## 4. Common screen anatomy

### Top menu

The top row provides global entry points. Common labels include **Company**, **Data**, **Exchange**, **Go To**, **Import**, **Export**, **Share**, **Print**, and **Help**. The visible choices can change with the active screen, add-ons, connectivity, and version. A bold/underlined letter in a menu generally signals an accelerator; single underline is commonly accessed with `Alt`, while double underline uses `Ctrl`.

### Right-side button bar

This is the screen’s live shortcut legend. It changes as the cursor and screen context change. Common examples include:

- `F2`: Date or Period;
- `F3`: Company selection/change;
- `F4`–`F10`: context-specific voucher, report, or master actions;
- `F11`: company features in supported contexts;
- `F12`: configuration for the active form/report.

### Bottom bar

Modern desktop releases show frequent actions along the bottom edge, with shortcut labels. In reports such as Day Book, bottom-bar actions can include selection and voucher actions. The bar can be hidden in application display settings, and its contents vary by screen/release.

![Day Book with the TallyPrime bottom action bar](https://help.tallysolutions.com/wp-content/uploads/2021/12/day-book-with-bottom-bar.jpg)

*Official TallyHelp screenshot documenting the desktop Day Book bottom bar (published 2021; button names/layout can vary by later release). [Report guide](https://help.tallysolutions.com/working-with-reports/).*

### Prompts, configuration, and help

Many options open as focused sub-screens or selection lists rather than separate application windows. `F12 (Configure)` adjusts what is shown or how the current screen behaves; it does not necessarily alter the underlying transaction. `F1 (Help)` opens help/settings menus, and `Ctrl+F1` opens context-sensitive TallyHelp in supported releases. `Ctrl+A` accepts/saves a data-entry screen. `Esc` returns one level; at Gateway, it can prompt before quitting.

## 5. Masters and selection lists

Masters define the names and defaults used by later transactions: ledgers, groups, stock items, units, godowns/locations, voucher types, and other records. Recent TallyPrime navigation puts master creation and alteration under **Create/Alter** or **Create Master/Alter Master**, rather than the older standalone Inventory Info/Accounts Info menus.

A typical master flow is:

1. Use Gateway or `Alt+G` to open **Create Master** and choose the master type.
2. Enter the name, then complete relevant fields. Depending on the master, these may include parent/group, unit, tax details, opening balance, or contact details.
3. Use `F12` when an optional field is missing; many form fields are hidden until the relevant configuration is enabled.
4. Use `Ctrl+A` to accept. In selector fields, type to jump/search, use arrow keys to move, and `Enter` to choose.
5. Use **Alter Master** to find and update existing records. A master may be blocked from deletion if dependent masters, opening balances, bills of materials, or transactions use it.

For inventory, stock item creation includes the item name, group, unit, optional alternate unit, and opening balance fields when applicable. Stock groups and categories organize items. Godowns represent storage locations. Unit and other creation fields can be expanded through configuration. Missing masters can often be created in place with `Alt+C` while a selector is open; the new master returns to the current transaction after it is accepted.

There is no single fixed form layout for every master: F12 settings, statutory features, and selected master type determine which fields appear. For exact stock item field procedures, use [TallyHelp’s Stock Item guide](https://help.tallysolutions.com/knowledgebase/manage-stock-item-tally/) and [Stock Items FAQ](https://help.tallysolutions.com/tally-prime/inventory/stock-items-faq/).

## 6. Voucher entry screens

A voucher screen is a data-entry form for a transaction. Its header commonly contains voucher type, number, date, party/account, reference, and other context fields; its body contains ledger or inventory lines; and the bottom/right bars expose actions. Depending on voucher type and configuration, there may be additional screens for party details, item allocation, godown/batch allocation, tax, cost allocation, narration, or payment details.

### Common navigation

- `Alt+G` → **Create Voucher** opens voucher entry.
- Function keys switch common types: `F4` Contra, `F5` Payment, `F6` Receipt, `F7` Journal, `F8` Sales, `F9` Purchase.
- Inventory/order voucher types include shortcuts such as `Alt+F7` Stock Journal, `Ctrl+F7` Physical Stock, `Alt+F8` Delivery Note, `Alt+F9` Receipt Note, and `Ctrl+F9` Purchase Order (availability may require activation).
- `Ctrl+H` changes the entry mode where offered, for example Item Invoice, Accounting Invoice, or Voucher mode.
- `F2` changes the voucher date; `Alt+F2` changes a period in supported contexts.
- `Alt+C` creates a missing master from a selection field. `Ctrl+I` opens more details where the voucher exposes that option.
- `Ctrl+A` accepts/saves. `Esc` backs out; if there are unsaved changes, review the prompt before discarding.

For example, a purchase of goods in **Item Invoice** mode presents supplier details, purchase ledger, then item rows with quantity and rate. `F12` can expose additional voucher fields. Depending on configuration, the screen can open an item-allocation sub-screen and ask for godown/batch data. [TallyHelp’s purchase workflow](https://help.tallysolutions.com/purchase-goods-services/) documents the current field sequence and modes.

The exact form is configuration-dependent; taxes, inventory tracking, cost centres, separate consignee details, and voucher type settings can add panels. Existing vouchers can be found by opening Day Book or a related report and drilling down, or by using Go To/search. The official shortcut reference lists delete, cancel, line removal, previous/next voucher, and other actions; permissions and company settings can restrict some actions.

## 7. Reports and drill-down

Reports use a hierarchical reading pattern: summary → group/ledger/item detail → monthly/voucher list → source voucher. Select a line and press `Enter` to drill down; use `Esc` to return. `Shift+Enter` can expand/collapse a selected line in-place; `Alt+F1` or `Alt+F5` can change detail/condensed presentation depending on the report.

Common report controls include:

- `F2`: report date/period;
- `F3`: company;
- `F4`: report context/filter in reports that support it;
- `Ctrl+B`: Basis of Values (how figures are selected, valued, or presented);
- `F12`: report configuration (columns/details/visibility);
- `Ctrl+J`: exception reports in supported reports;
- `Ctrl+H`: Change View/related reports;
- `Ctrl+L`: save a customized report view where supported;
- print/export/share actions from the top menu or action bars.

For stock analysis, Stock Summary can show item/group balances and be configured for opening, inward/outward movement, and valuation details. Related reports include Stock Query, Stock Vouchers, Godown Summary, and movement reports, depending on features and data. These reports do not all share identical columns or shortcuts. [TallyHelp’s report guide](https://help.tallysolutions.com/working-with-reports/) explains drill-down, basis of values, report configuration, exceptions, and saving views.

![Exception reports menu in TallyPrime](https://help.tallysolutions.com/wp-content/uploads/2021/12/exception-reports.gif)

*Official TallyHelp animated screenshot showing an exception-report interaction. It is documentation imagery, not a static reconstruction. [Report guide](https://help.tallysolutions.com/working-with-reports/).*

## 8. Dashboard

Dashboard is an optional home/analysis screen made of tiles. It may replace Gateway at startup if configured. Tiles can display data, graphs, or both; be added/removed, configured, moved, expanded, and used to drill down to reports. Main controls include `Alt+A` (Add Tile), `Alt+D` (Remove Tile), `Alt+C` (Configure Tile), `Alt+V` (Expand), `F2` (period for the selected tile), and `Ctrl+F2` (period for all tiles). `Ctrl+H` changes the dashboard layout/view.

The initial tiles and visible data depend on the company’s transactions, enabled features, user access, and saved dashboard view. Dashboard is not simply a static home menu; it is a collection of configurable report views.

![Official TallyPrime Dashboard screen](https://resources.tallysolutions.com/wp-content/uploads/2026/05/TP-Dashboard-2.png)

*Real TallyPrime Dashboard screenshot from the official Tally Solutions business guide. [Dashboard overview](https://tallysolutions.com/business-guides/tallyprime-dashboard-for-business-decision-makers/) and [TallyHelp Dashboard procedures](https://help.tallysolutions.com/use-dashboard-analyse-business-information/).*

## 9. Browser reports (separate interface)

TallyPrime Reports in Browser is a connected-service view for supported reports. It is not a screenshot of the desktop client: the browser has its own responsive navigation, report list, period controls, and download actions. Supported reports can be searched, opened, drilled into, and downloaded to PDF/Excel, subject to report and connection support. Dashboard and some configured/graphical views are not available in the browser.

![TallyPrime report opened in a browser](https://help.tallysolutions.com/wp-content/uploads/2020/09/profit-loss-scale-factor-reports-tally-browsers.jpg)

*Official TallyHelp browser-report screenshot (2020-era article; browser layout may have changed).*

![TallyPrime browser report with section tabs](https://help.tallysolutions.com/wp-content/uploads/2020/09/goods-delivered-order-not-received-report-browsers-tally.jpg)

*Official TallyHelp browser-report screenshot of a report section; shown separately from desktop screens. See [TallyPrime Reports in Browser](https://help.tallysolutions.com/tally-prime/connected-services/tally-reports-in-browser-tally/).*

## 10. Keyboard-only flow

TallyPrime supports completing product actions with the keyboard; the on-screen bars serve as a contextual shortcut guide.

| Key | Typical purpose |
| --- | --- |
| `Alt+G` | Go To: search for a screen/action and open it |
| `Ctrl+G` | Switch To: change active screen/task |
| `Enter` | Select, proceed, drill down, or accept the current field |
| `Esc` | Back one level; may prompt about unsaved work |
| `Tab` / `Shift+Tab` | Move to next/previous input field |
| `Ctrl+A` | Accept/save current master, voucher, or configuration |
| `F2` / `Alt+F2` | Date or period, depending on screen/context |
| `F3` | Company selection/change in supported screens |
| `Alt+K` | Company menu in TallyPrime; Inventory focuses the organization picker |
| `F1` | Help menu; Inventory opens its keyboard command panel |
| `F12` | Configure current form or report |
| `Alt+C` | Create a missing master in-place from a selector; calculator in amount contexts |
| `Ctrl+H` | Change mode/view where offered |
| `Spacebar` | Select/deselect report lines in supported lists |
| `Page Up` / `Page Down` | Previous/next voucher/master in applicable alteration screens; scroll reports |
| `Home` / `End` | First/last entry in the active menu or result list |

A practical keyboard-only loop is: `Alt+G` → type the task name → arrows/`Enter` to open → use `Tab`, `Shift+Tab`, arrow keys, and typing to complete fields → use the right/bottom shortcut bar for less familiar actions → `Ctrl+A` to save → `Esc` to return. On Gateway, the current menu item is focused on entry; `↑`/`↓` moves through options, `←`/`→` changes menu groups, `Home`/`End` jumps to the first/last option, and `Enter` opens the selection. Go To and Switch To use `↑`/`↓` (or `Home`/`End`) to choose a result, `Enter` to open/switch, and `Esc` to close. For potentially destructive actions, stop at the confirmation dialog and check its wording before choosing a response.

Function-key shortcuts and exact menu labels are not universal across every screen. Tally’s [official keyboard reference](https://help.tallysolutions.com/keyboard-shortcuts-tally-prime/) is the authoritative lookup for the installed release.

**Kraftwood Inventory keyboard behavior:** `Enter` advances through form fields, including notes and other text areas; use `Shift+Enter` to insert a line break. `Backspace` on an empty field moves to the previous field. `Tab`/`Shift+Tab` reach every control, and `Enter`/`Space` activate the focused button. Every button displays its action shortcut or the `Enter` activation key. Searchable selectors use arrows to move through choices and `Enter` to select; result tables use arrows to move between rows and `Enter` to open the focused row.

## 11. What varies by installation

- **Release:** Current TallyPrime releases add or rename features, shortcuts, and bars; a few shortcuts have release-specific variants.
- **Company features:** F11 features, GST/country setup, inventory, payroll, godowns, batches, and order processing change available menu items and voucher fields.
- **F12 configuration:** Optional fields and report columns may be hidden or shown per form/report and sometimes per voucher type.
- **Access rights:** A user may not see a report, tile, company action, or edit option available to an administrator.
- **Custom TDLs/add-ons:** Extensions can add fields, menus, buttons, and reports that are not part of the standard product UI.
- **Display size and system settings:** Resolution, display scaling, and hiding the bottom bar affect visible space and wrapping.
- **Desktop vs browser:** Browser reports are a separate connected view and do not reproduce every desktop screen or dashboard feature.

## 12. Screenshots and sources

### Screenshots included

1. Gateway of Tally — current vendor image (2026).
2. Go To — current vendor image (2026).
3. Dashboard — official TallyPrime product image (2026).
4. Day Book with bottom bar — official help image (2021; version context noted).
5. Exception reports — official help animation (2021; version context noted).
6. Profit & Loss report in browser — official help image (2020-era browser view).
7. Browser report section view — official help image (2020-era browser view).

### Primary references

- [Welcome to TallyPrime — screen layout, navigation, master and report patterns](https://tallycrm.tallyaccess.com/knowledge-base/article/welcome-to-tally-prime)
- [TallyPrime’s Advanced Interface — Gateway, Go To, bars, Dashboard, keyboard-first use](https://tallysolutions.com/tally/tallyprime-advanced-interface-features-benefits/)
- [TallyPrime keyboard shortcuts](https://help.tallysolutions.com/keyboard-shortcuts-tally-prime/)
- [Access, Analyse, and Share Reports](https://help.tallysolutions.com/working-with-reports/)
- [Dashboard procedures](https://help.tallysolutions.com/use-dashboard-analyse-business-information/)
- [Dashboard FAQ](https://help.tallysolutions.com/tally-prime/reports-in-tallyprime/dashboard-in-tallyprime-faq/)
- [Stock item creation and alteration](https://help.tallysolutions.com/knowledgebase/manage-stock-item-tally/)
- [Stock Items FAQ](https://help.tallysolutions.com/tally-prime/inventory/stock-items-faq/)
- [Purchase voucher workflow](https://help.tallysolutions.com/purchase-goods-services/)
- [Reports in Browser](https://help.tallysolutions.com/tally-prime/connected-services/tally-reports-in-browser-tally/)



---

## Appendix A — Detailed shortcut reference

The attached shortcut guide is included below as the detailed reference. Its tables distinguish documented TallyPrime shortcuts from Kraftwood-specific implementation choices; the latter are marked Proposed/Core/Conditional and must not be presented as built-in Tally functions.

### TallyPrime shortcuts and Kraftwood inventory mappings

**Reference checked:** 17 December 2026  
**Primary source:** [Official TallyPrime keyboard shortcut catalogue (TallyHelp)](https://help.tallysolutions.com/keyboard-shortcuts-tally-prime/) — page dated 24 September 2026.  
**Purpose:** An implementation specification and reference for the standalone Kraftwood Inventory web application.

### 1. Scope and conventions

Kraftwood Inventory manages materials, quantities, storage locations, inward/outward movements, transfers, returns, adjustments, purchase rates and material costs allocated to existing Factory work items, sites and clients. It does not implement financial accounting, tax returns, invoicing, banking or payroll. TallyPrime is the interaction reference, not a runtime dependency.

This appendix combines official TallyPrime shortcut references with Kraftwood-specific inventory mappings. The current request is to align the application UI and keyboard flow closely with TallyPrime while exposing only inventory features that Kraftwood actually supports. Rows marked Proposed or Core are Kraftwood implementation choices, not claims that TallyPrime has the same inventory feature.

This document separates:
- **Core**: implement for the inventory release.
- **Conditional**: implement only if the corresponding inventory feature is available; no disabled control should promise functionality that does not exist.
- **Reference only**: a documented Tally shortcut for functionality outside the inventory scope; do not implement merely to claim shortcut parity.
- **Proposed**: an original Kraftwood mapping or interaction detail, not a documented Tally shortcut.

Shortcut combinations use Windows labels. `Ctrl+F7` means press Ctrl and F7 together; `Ctrl+F → F7` means press the first combination and then F7 in the opened screen. `PgUp` and `PgDn` mean Page Up and Page Down. The same key can have multiple context-specific meanings, so a flat global dictionary is insufficient.

The official catalogue spans many versions and specialized services. This reference covers the general, voucher/master, inventory report and service-specific mappings in that catalogue, plus selected report-specific documentation. Exact observed behavior must still be tested against the TallyPrime release actually used by Kraftwood. Where a source provides an incomplete or ambiguous entry, the uncertainty is noted rather than assigning an invented shortcut.

### 2. Quick reference — essential inventory actions

| Shortcut | TallyPrime action | Kraftwood action |
|---|---|---|
| Alt+G | Go To | Search and open a permitted master, voucher or report |
| Ctrl+G | Switch To | Switch to another task via a selector |
| F2 | Date | Set voucher date or report date |
| Alt+F2 | Period | Set report date range |
| F3 | Switch company | Switch among authorized organizations |
| Alt+C | Create in context | Open material, group, unit or location creation during data entry |
| Ctrl+Enter | Alter master / display voucher | Edit selected permitted master, or inspect selected voucher depending on context |
| Ctrl+A | Accept | Validate and save active form |
| F10 | Voucher/master type list | Choose an inventory voucher or master type |
| Alt+F9 | Receipt Note | Stock inward |
| Alt+F8 | Delivery Note | Stock outward / work-item issue |
| Alt+F7 | Stock Journal | Stock transfer |
| Ctrl+F7 | Physical Stock | Count and reconcile physical stock |
| Ctrl+F6 | Rejection In | Material return into stock, subject to original issue |
| Ctrl+F5 | Rejection Out | Material rejected/returned outward |
| Alt+S | Stock Query | Inspect material availability during entry |
| Ctrl+D | Remove line | Remove an unposted voucher row |
| Alt+X | Cancel voucher | Confirm and reverse a posted voucher where permitted |
| Alt+D | Delete | Delete a draft or deactivate an eligible master; never silently erase posted history |
| Alt+2 | Duplicate voucher | Copy selected voucher to new draft |
| Ctrl+H | Mode / view | Change available modes or report breakdowns |
| Ctrl+F | Report filter (3.0+) | Filter active inventory report |
| F12 | Configure | Configure available report or form fields |
| Alt+E / Ctrl+E | Export menu / current report export | Export permitted report or voucher |
| Alt+P / Ctrl+P | Print menu / current report print | Print the active report or voucher |
| Enter / Esc | Select or drill down / unwind | Complete field, inspect row, close modal or go back |

**Critical distinction:** F9 opens an accounting purchase voucher, not a Receipt Note. F8 opens an accounting sales voucher, not a Delivery Note. F6 opens an accounting receipt voucher, not receipt of physical stock. Do not confuse these when building inventory-only controls. In TallyPrime, physical stock is Ctrl+F7 (Tally.ERP 9 uses Alt+F10), and Rejection Out is Ctrl+F5 (Tally.ERP 9 uses Alt+F6).

### 3. Global navigation and editing

| Key | Documented TallyPrime meaning | Implementation behaviour |
|---|---|---|
| Esc | Back; clear field selection/input | Core: dismiss the innermost active layer first. Clear or revert an uncommitted field selection where appropriate. Return to previous app view only after field/dialog handling. Ask before discarding dirty forms. |
| Enter | Select / drill into report | Core: activate highlighted option; commit valid field and advance in forms (proposed field flow); open selected report row. |
| Up | Previous row or field | Core: previous eligible row or field; do not move outside modal. |
| Down | Next row or field | Core: next eligible row or field. |
| Left | Cursor / preceding column or menu | Core: keep caret movement in text; otherwise move focus left. |
| Right | Cursor / following column or menu | Core: keep caret movement in text; otherwise move focus right. |
| Ctrl+Up / Ctrl+Down | Section's first / last menu choice | Core: jump within active menu section, not entire page. |
| Ctrl+Left / Ctrl+Right | Outermost top-menu dropdowns | Conditional: only in menu focus; preserve word movement inside editable text. |
| Home | List start or start of field text | Core: context-sensitive. |
| End | List end or end of field text | Core: context-sensitive. |
| PgUp / PgDn | Navigate lists, reports, saved records | Core: page list/report; previous/next posted voucher in record view, not while editing. Validate first/last-row behavior in target version. |
| Ctrl+Home / Ctrl+End | First / final field or row | Core: jump once within active form/table. Preserve native text behavior where appropriate. |
| Alt+Enter | Expand/collapse table group | Conditional: grouped material/location tree. |
| Alt+T | Toggle detail visibility in table | Conditional: show or hide secondary display data; never mutate stock. |
| Tab | Forward among fields | Core: deterministic accessible focus traversal. |
| Shift+Tab | Reverse among fields | Core: reverse focus traversal through visible fields. |
| Backspace | Remove typed input | Core: retain native text editing; never use as global destructive delete. |
| Ctrl+C / Ctrl+Alt+C | Copy field text | Core: native copy or alternate where available. |
| Ctrl+V / Ctrl+Alt+V | Paste field text | Core: native paste; validate data after paste. |
| Ctrl+A | Accept/save | Core: on voucher/master form, validate and submit. In ordinary text inputs requiring Select All, supply a clearly documented fallback or use explicit context; preserve accessibility. |
| Ctrl+N | Toggle calculator | Conditional: small arithmetic tool for quantities/rates, not financial accounting. |
| Alt+C | Calculator in amount field | Conditional: calculator only in numeric/amount context; create master in selector context. |
| Ctrl+F1 | Contextual help | Core: open help for current workflow, e.g. issue or physical adjustment. |
| F1 | Help menu | Core: show command guide and shortcut search. |
| Ctrl+Q | Exit current view/app | Conditional: leave active inventory view safely. Do not attempt to close entire browser. |
| Alt+F4 | Close desktop application | Reference only in web; operating system owns this key. Desktop wrapper should respect unsaved changes if possible. |
| Ctrl+Alt+N | Notifications | Conditional: inventory alerts/notifications, if implemented. |
| Ctrl+Alt+B | Build metadata | Conditional: version, build and environment information. |
| Ctrl+Alt+T | TDL/add-on information | Reference only; no TDL system. |
| Ctrl+Alt+R | Rewrite Tally data | Reference only; must not map to database rewrite, reset or destructive data migration. |

### 4. Application actions and menus

| Key | TallyPrime meaning | Kraftwood decision |
|---|---|---|
| Alt+G | Go To | Core. Search allowed actions by name and synonyms, e.g. Receipt Note / Stock Inward. Preserve current draft while visiting a report. |
| Ctrl+G | Switch To | Core. Move to selected task; restore its last selection and focus where safe. No silently abandoned drafts. |
| F2 | Date | Core. Edit transaction date in vouchers; active date/period in reports. Validate backdating policy. |
| Alt+F2 | Period | Core. Open date range selector; update report scope without altering stock. |
| F3 | Switch open company | Core. Change active authorized organization; clear stale context, never mix data. |
| Alt+F3 | Open another company | Conditional. Organization selector, not file paths or company creation. |
| Ctrl+F3 | Close loaded company | Conditional. Leave organization workspace, with unsaved-change protection. |
| Alt+K | Company menu | Core. Organization context, permitted settings, switch organization. |
| Alt+Y | Data menu | Conditional. Authorized import/export and data utilities; no unrestricted database mutation. |
| Alt+Z | Exchange menu | Reference only unless an approved inventory exchange feature exists. |
| Alt+O | Import menu | Conditional. Opening stock/material import with preview, validation and idempotence. |
| Alt+M | Share menu | Conditional. Approved report-sharing features with permission checks. |
| Alt+P | Print menu | Core if printable reports are in scope. Choose report or voucher print options. |
| Alt+E | Export menu | Core if exports are in scope. Choose output format and permitted data scope. |
| Ctrl+P | Print current document | Core if print available; use specific report layout. |
| Ctrl+E | Export current document | Core if export available; preserve displayed period and applicable filters. |
| Ctrl+M | E-mail current document | Conditional; no external sending unless the user confirms recipients and data. |
| Ctrl+Alt+W | WhatsApp current document | Conditional; no automatic transmission. |
| Ctrl+K | Display language | Conditional. Only if localized UI is supported. |
| Ctrl+W | Data-entry language | Reference/conditional. Browser frequently reserves it; support native input methods instead. |
| F11 | Company features | Conditional. Authorized inventory settings, not accounting/tax options. |
| F12 | Configure active screen | Core. Toggle supported columns, date/quantity/rate visibility and form options. |
| Alt+F | Find data in masters/transactions | Core for current record search; in reports, check version-specific Filter Details mapping instead. |

### 5. Voucher and master entry

#### 5.1 Opening voucher types

The physical stock movements below are the only direct Tally voucher types needed. Opening stock, wastage and adjustments without an equivalent dedicated key are discoverable via F10 / Alt+G.

| Official key | Tally voucher type | Kraftwood mapping / rule |
|---|---|---|
| Alt+F9 | Receipt Note | Core — stock inward. Choose destination location, material, quantity, unit, rate, supplier/reference if available. Post increase once. |
| Alt+F8 | Delivery Note | Core — stock outward. Choose source and material; select authorized work item/site or other purpose. Post quantity and cost allocation together. |
| Alt+F7 | Stock Journal | Core — transfer between locations; two balanced quantity movements, no cost charge merely for relocating stock. |
| Ctrl+F7 | Physical Stock | Core — actual count at material/location; preview adjustment and require reason, save approved difference only. |
| Ctrl+F6 | Rejection In | Core/adapted — return unused or rejected material into stock. For work-item returns, reference original issue and preserve its cost. |
| Ctrl+F5 | Rejection Out | Conditional — outward material return/rejection, e.g. supplier return. Not a Tally shortcut for generic scrap. |
| F10 | Voucher/master selection | Core — list supported inventory transaction types by name and show shortcut if one exists. |
| Alt+V | Manufacturing Journal from Quantity field in Stock Journal | Reference only — manufacturing journal out of scope. |
| F4 | Contra | Reference only — banking/cash voucher. |
| F5 | Payment | Reference only — no financial payment entry. |
| F6 | Receipt | Reference only — accounting receipt, not physical goods inward. |
| F7 | Journal | Reference only — financial journal. |
| F8 | Sales | Reference only — no sales invoicing. |
| F9 | Purchase | Reference only — no purchase accounting. |
| Alt+F6 | Credit Note | Reference only — financial credit note. |
| Alt+F5 | Debit Note | Reference only — financial debit note. |
| Ctrl+F8 | Sales Order | Reference only — order management out of scope. |
| Ctrl+F9 | Purchase Order | Reference only — order management out of scope. |
| Ctrl+F4 | Payroll | Reference only. |

#### 5.2 Data-entry actions

| Key | TallyPrime action | Kraftwood meaning |
|---|---|---|
| Alt+C | Create related master | Open nested allowed master form; save and return newly created ID to caller. Factory site/work item masters cannot be created here. |
| Alt+N | Add voucher line | Kraftwood-specific shortcut for adding a new inventory line; the matching button shows the key. |
| Ctrl+S | Save draft | Kraftwood-specific shortcut for saving the current unposted voucher draft. |
| Ctrl+Enter | Alter selected master | Edit allowed material/group/unit/location; for selected Factory records, only permitted read-only details (do not write). |
| Ctrl+A | Accept | Validate all lines; show field-level errors, focus first invalid field; submit once with idempotency token. |
| Ctrl+D | Remove voucher row | Remove unposted line; confirm if row has substantial unsaved data as appropriate. |
| Alt+D | Delete voucher/master | Draft deletion or safe master removal/deactivation. Posted stock uses audited correction/cancellation instead, subject to permission. |
| Alt+X | Cancel voucher | Confirm posted cancellation and reason; create reversing stock/cost effects atomically. |
| Ctrl+H | Change mode | Switch among supported representations of the same inventory transaction without losing lines. |
| Ctrl+I | More Details | Supplemental permitted data: supplier reference, location, work-item allocation, notes. |
| Alt+S | Stock Query | Show selected material's balances by authorized location; allow selection of a valid source location. |
| Ctrl+O | Related Reports | Open location balance, material movement or relevant item cost report without losing draft. |
| Alt+Q | Edit Log | Inspect authorized voucher or master audit history. |
| Alt+R | Previous narration for same party | Conditional. Prefill prior notes only if a matching supplier/client reference exists. Must not copy quantities or stale work-item IDs. |
| Ctrl+R | Previous narration of same voucher type | Conditional. Reuse prior notes as editable draft text; never auto-post. |
| Ctrl+Alt+U | Unused voucher number picker | Conditional if configurable numbering gaps are supported; uniqueness enforced server-side. |
| Ctrl+T | Post-dated | Reference only by default. Future-dated inventory handling needs an explicit policy. |
| Ctrl+L | Optional voucher | Reference/conditional. A draft must not affect stock until posted; do not silently equate optional Tally vouchers with posted stock. |
| Ctrl+F | Autofill statutory voucher | Reference only in this context, not permission to auto-generate inventory data. |
| Alt+J | Statutory adjustments | Reference only. Physical stock adjustment is Ctrl+F7. |
| Alt+A | GST tax analysis | Reference only in voucher entry. |
| Alt+4 / Ctrl+4 | Base currency symbol | Conditional: insert configured currency symbol where applicable. Numeric rate fields store decimals without symbols. |
| PgUp / PgDn | Previous / next saved record | Open neighboring voucher/master only from record browsing; guard dirty state. |
| Alt+C | Calculator panel | Conditional: numeric field context only. |
| Tab / Shift+Tab | Next / previous input | Maintain logical order; skip hidden or disabled fields. |
| Backspace | Text deletion | Native text control; Ctrl+D removes a draft line. |

Additional official master/voucher contexts that are **outside scope**:

| Context | Key and function |
|---|---|
| GSTIN/UIN party import | Alt+L (7.0+), Alt+F (6.2 and older): import identification data; not needed for material inward references. |
| Company creation | Alt+R: create group company. |
| Advance receipt details | Alt+L: select ledger. |
| GST challan reconciliation | Alt+S: update statutory payment details. |
| GST reports | Alt+L: set return effective date. |
| Import employee masters | Alt+W: download beneficiary spreadsheet sample. |
| Payment link | Ctrl+C: copy/share link. |
| Connected Banking OTP | Alt+R: resend code. |
| Cheque format selection | Alt+B: copy cheque dimensions. |

#### 5.3 Required keyboard-only voucher flow (proposed for Kraftwood)

1. From the inventory home, use Alt+F9 for Stock Inward (or Alt+G/F10 and select it).
2. Change date with F2 if required; press Enter through date and reference fields.
3. Type part of a material name. Arrows select result; Enter commits its ID. Alt+C creates a new material if permitted. Esc closes selector without changing the committed value.
4. Enter quantity, unit, destination location and purchase rate. Validate decimal/unit conversion and display total cost; use Shift+Tab to correct prior fields.
5. Enter on final valid line field can create/focus the next row; starting with a blank material ends the optional line-entry flow (proposed — confirm with operators). Ctrl+D removes a draft line.
6. Ctrl+A validates and saves. If a required rate or location is missing, focus the first error; no partial posting. On successful server commit show voucher number and offer next entry or return.

For outward: Alt+F8 opens the issue form; select source location, authorized worksite/work item (read-only source identities), quantity and purpose. Alt+S opens available-stock detail. The cost is the approved material costing method's result, not an editable selling price. On save, deduct stock and record allocation exactly once. For transfers, select both source and destination; location equality must fail validation. For linked returns, validate outstanding issue quantity and reverse original cost.

### 6. Reports and selection

These are report-context keys, not global destructive actions. Do not expose add/edit/cancel commands in read-only reports to users lacking the required rights.

| Key | Documented report action | Implementation |
|---|---|---|
| Enter | Drill down into selected record | Core. Summary → material/location/client/site/item → movement → voucher as appropriate. Restore scroll and selected row on return. |
| Ctrl+Enter | View voucher or alter master | Core. Voucher row opens record view; master row opens permitted edit view; Factory rows remain read-only. |
| Shift+Enter | Expand/collapse row detail | Core/conditional. Inline details without new screen. |
| Alt+F1 / Alt+F5 | Detailed/condensed report | Conditional. Toggle grouping/detail; scoped report context only. |
| Ctrl+H | Change View | Core. Choose existing breakdown: material, location, monthly, transaction type, site/work item where applicable. |
| Ctrl+B | Basis of Values | Conditional. Show quantity, rate, allocated cost or approved report basis; never misleadingly label this financial valuation. |
| Ctrl+J | Exception report | Conditional. Missing rate, invalid allocation, stock reconciliation discrepancy; not a financial exception report. |
| F12 | Configuration | Core. Supported columns, opening/inward/outward/closing quantities, rate and cost based on permission. |
| Space / Shift+Space | Toggle row selection | Core. Does not type spaces when table owns focus. |
| Ctrl+Space | Select/deselect all vouchers (Day Book, documented report workflow) | Conditional. Select visible/filter-matching eligible rows; clearly show selection scope. |
| Shift+Space + PgUp/PgDn | Extend selection across rows | Conditional. Follow contiguous range selection; no mutation. |
| Shift+Up / Shift+Down | Extend row selection | Core. Maintain selection anchor. |
| Ctrl+Shift+Home / Ctrl+Shift+End | Select range to start/end | Conditional. Respect current filtered data and eligibility. |
| Ctrl+Alt+I | Invert row selection | Conditional. Only currently defined selection universe. |
| Ctrl+R | Hide report row | Conditional. Display-only; never remove voucher data. |
| Ctrl+U | Restore most recently hidden line | Conditional. Maintain last-in-first-out hidden-row stack. |
| Alt+U | Restore every hidden row | Conditional. Clear hidden row set. |
| Alt+I | Insert voucher from report | Conditional. Open new voucher form derived from report context. |
| Alt+A | Add voucher | Core where report permits. Start draft with date/material/site filters as safe defaults; explicitly show them. |
| Alt+2 | Duplicate voucher | Core. New draft ID; do not copy posting ID, numbering, audit or commit state. Validate all stock/work-item references again. |
| Alt+D | Delete entry | Conditional. Draft deletion or posted correction with permissions; not irreversible deletion. |
| Alt+X | Cancel entry | Conditional. Same audited cancellation flow as voucher view. |
| Alt+C | Add comparison column | Conditional. Compare periods or locations; no master creation in report-column context. |
| Alt+A | Modify comparison column | Conditional. Change selected column's scope, not add voucher when column context owns focus. |
| Alt+D | Remove comparison column | Conditional. Display-only when a column is targeted; visibly distinguish from voucher cancellation. |
| Alt+N | Repeat columns | Conditional. Generate comparable periods/locations; cap expansion for performance. |
| Ctrl+F | Filter (3.0+) | Core. Filter by material, location, site, item, date, type and permitted cost criteria. |
| Alt+F12 | Filter (2.1 and earlier) | Legacy alias only if target users need it. |
| Ctrl+Alt+F | Filter Details (7.0+) | Conditional. Show which fields matched a filter. |
| Alt+F | Filter Details (6.2 and below) | Legacy/report context. Distinguish from find in masters and transactions. |
| Ctrl+F → F7 | Calculate balances for filtered vouchers (3.0+) | Conditional. Clearly distinguish subset activity from actual stock balance; never present filtered flow as physical stock-on-hand. |
| Ctrl+F12 | Same filtered balance feature (2.1 and earlier) | Legacy alias, if supported. |
| + / - | Next/previous item, report date or artifact | Conditional. Change selected date or compare adjacent records; retain arithmetic typing in numeric fields. |
| PgUp / PgDn | Page report | Core. Page without losing selection. |
| Home / End / Ctrl+Home / Ctrl+End | Jump within list | Core. Keep focus visible, with pagination/virtualization managed. |

#### 6.1 Stock-specific report controls

Additional references: [Stock Summary](https://help.tallysolutions.com/track-your-inventory-stock-summary-tally/), [Godown Summary](https://help.tallysolutions.com/tally-prime/godowns-locations/godown-summary-tally/), [Movement Analysis](https://help.tallysolutions.com/tally-prime/inventory-reports/movement-analysis-tally/), [Working with reports](https://help.tallysolutions.com/working-with-reports/).

| Screen | Shortcut | Tally context | Kraftwood action |
|---|---|---|---|
| Stock Summary | F4 | Stock group selector | Filter by material group. |
| Stock Summary | F5 | Item-wise view | Show individual materials instead of grouped totals. |
| Stock Summary | F12 | Configure opening balance etc. | Configure quantity columns; cost columns limited to allowed users. |
| Stock Summary | F7 | Profit | Omit: there is no profit calculation. |
| Stock Summary | F9 | Orders / available stock variants | Omit order functionality; do not claim reserved or saleable stock is tracked unless implemented. |
| Stock Summary | Ctrl+F8 | Godown Types | Conditional: filter physical location type if types are modeled. |
| Stock Summary | Alt+N | Auto columns / valuation methods | Conditional: compare periods/locations; no statutory valuation-method switching. |
| Stock item voucher drill-down | Alt+S | Stock Alter | Open selected stock item's permitted master editor. |
| Godown Summary | F4 | Godown selector | Filter location or subtree; show location path. |
| Godown Summary | Ctrl+H | Monthly Summary etc. | Choose location breakdown or monthly movement. |
| Godown Summary | F7 | Profit | Omit. |
| Godown Summary | Alt+C / Alt+A / Alt+D / Alt+N | Column operations | Compare locations/periods. |
| Item Movement Analysis | F4 | Stock item selector | Choose material. |
| Item Movement Analysis | F12 | Additional cost detail | Show recorded receipt cost components only if cost policy captures them. |
| Group Movement Analysis | F4 / F5 | Change group / item-wise | Group filter or item-wise breakdown. |
| Group Movement Analysis | Ctrl+H | Ageing Analysis | Conditional: only if receipt-level age is tracked. |
| Category Movement Analysis | F4 | Change category | Category filter. |
| Stock Transfer Analysis | F4 | Voucher type | Filter movement type. |
| Day Book | F4 | Voucher type | Filter movement register by transaction type; verified concept in TallyPrime release notes. |
| Any stock report | Enter | Successive drill-down | Inspect row → movement list → voucher, keeping filters/period. |

#### 6.2 Kraftwood-only cost reports (proposed)

Work-item, site and client reports are custom; there is no official TallyPrime mapping for these Kraftwood entities. Reuse familiar report conventions instead of inventing global shortcuts that collide with Tally:

- Alt+G: search Work Item Cost, Worksite Cost, Client Cost, Purchase Rate History, Wastage Register.
- F4: select the principal entity of the active report (proposed): work item, site, client or material.
- F5: optional material-wise breakdown, when implemented.
- Alt+F2: date range.
- Ctrl+F: filter; Ctrl+H: change supported report view; F12: configure columns.
- Enter: drill into client → sites → work items → cost lines → original voucher.
- Ctrl+Enter: open selected voucher read-only or permitted material editor. Never change Factory work items/sites.
- Alt+E/Ctrl+E and Alt+P/Ctrl+P: export/print, restricted to users with cost-view rights.

Always display net allocated **material cost**, not project profitability. Report totals must account for linked returns and avoid charging a stock transfer or already allocated scrap twice. Keyboard navigation cannot bypass permission checks.

### 7. Other official shortcut families — reference only unless explicitly in scope

The catalogue below keeps non-inventory controls discoverable for comparison. These entries do not enlarge the Kraftwood Inventory implementation. Grouped entries use context → key/action notation because identical keys recur across screens.

#### 7.1 Dashboard, notifications and administration

| Context | Official keys |
|---|---|
| Dashboard navigation | Ctrl+Down: move lower; Ctrl+Up: move higher; Alt+A: add tile; Alt+D: remove tile; Alt+V: expand tile; Alt+C: configure tile; F3: company switch. |
| Notifications | Alt+D: dismiss; Ctrl+R: hide line; Ctrl+U: restore line. |
| Backup and schedule | F6: instant backup; F7: refresh schedule status; Alt+A: add schedule. |
| TallyDrive / Tally.NET account | F6: expand storage; F7: user rights; Alt+F6: refresh storage; F8: resend recovery key; F9: download backup; Alt+F9: download all backups. |
| Profile | Alt+I: edit; Alt+V: Tally Portal. |

No direct equivalent to TallyDrive or Tally.NET is required; if Kraftwood has notifications or dashboard panels, the matching context keys may be adapted. Backups remain controlled operational/admin actions.

#### 7.2 Currency symbols

| Symbol | Documented shortcut |
|---|---|
| UAE dirham | Ctrl+Shift+6 (not extended numeric group) |
| Saudi riyal | Ctrl+Shift+7 (not extended numeric group) |
| Indian rupee ₹ | Ctrl+4 |
| Pound £ | Alt+0163 via numeric keypad; copy/paste on laptop |
| Euro € | Alt+0128 via numeric keypad; copy/paste on laptop |
| Yen ¥ | Alt+0165 via numeric keypad; copy/paste on laptop |

These are not guaranteed in web text inputs or across system keyboard layouts. Kraftwood should display configured currency for material costs and use decimal numeric entry; no foreign-currency accounting is required.

#### 7.3 Tax reports (India GST and e-Invoice/e-Way Bill)

| Context | Official keys and functions |
|---|---|
| GSTR-1 / GSTR-3B | F5: nature/return view; F10: mark filed; Alt+F10: undo filed state; Alt+J: statutory adjustment; Alt+V: GST portal; Alt+A: ARN update. |
| GSTR-1 validations | F6: GSTIN/UIN check; F7: HSN/SAC validation; Ctrl+V: update HSN/SAC in voucher register; F8: voucher/master validation view. |
| Return upload | F8: include/exclude uploaded returns; Alt+Q: reset deletion request; S: submit; X: offline export. |
| File GSTR-1 | S: file return. |
| GSTR-3B | F8: input tax credit breakdown. |
| GSTR-2A / 2B | Alt+W: copy document/date from potential match; Alt+S: GST status; Alt+R: party details; Alt+V: GST portal. |
| Track GST Return Activities | F5: return-wise/period-wise; Alt+V: GST portal. |
| Party GST validation | Alt+L: fetch/import identification information according to screen; F9: update from fetched data; F8: all/exception view. |
| IMS | F7: reconciliation view; F8: action view; F9: books view; F6: default view; Alt+Q: books-only voucher view; F10: action status. |
| e-Invoice / e-Way Bill send screen | S: send; X: export for offline processing. |
| Invoice or voucher cancel/delete | I: cancel e-invoice/e-way bill with the voucher. |

The official catalogue also has a duplicate GST party validation entry with no key specified (near the Dashboard section); do not infer a separate mapping. Tax functionality is excluded.

#### 7.4 Banking and reconciliation

| Context | Official keys and functions |
|---|---|
| Cheque Printing | Alt+B: bank ledger/printing configuration; F8: include printed cheques. |
| Cheque Register | Alt+B: cheque book edit; Alt+R: reconcile. |
| Instrument-specific cheque register | Alt+S: cheque status. |
| Payment voucher / Ledger Vouchers | Ctrl+T: post-dated cheque; Alt+F8: include post-dated transactions in report. |
| Bank Connections | F6: new connection or reconnect; F10: refresh status; F7: manage connection; F9: online payment management; Alt+L: transaction limits; F8: approve user; Alt+F8: disable user. |
| Connect / Disconnect screens | S: refresh status; C: connect; D: disconnect (respective context). |
| Get Balance | B: fetch account balance. |
| Get Statement | Alt+S: statement period; S: retrieve statement; Alt+R: remove request. |
| Approve connected banking user | A: approve. |
| Send Payments | S: send online; E: send electronic payment instructions; X: export payment instructions from applicable screens. |
| Banking Activities | Alt+H: opening reconciliation setup; Alt+R: start date; F4: bank ledger. |
| Create ledger | Alt+L: opening BRS. |
| Bank Statement Preview | I: import; then S in import summary: open reconciliation summary. |
| Bank Reconciliation | F8: reconcile/modify match; Alt+S: potential matches/configure matches; F9: add partial match or set status; F10: remove linked transaction; Alt+F8: unlink; Alt+R: manual match; F5: reconciled entries; Alt+F7: consolidated voucher from multiple bank lines. |
| Bank Reconciliation Summary / Imported Bank Data | F7: create voucher from bank entries. |
| Bank Reconciliation optional voucher | R: regularize voucher. |
| Imported Bank Data | F6: monthly; Alt+F6: quarterly. |
| e-Payments | Alt+S: copy master data; Alt+J: accept without change; F8: reset payment status; F9: set status; F10: fetch online status. |
| Payment Advice | Alt+W: update email. |
| Import Masters | Alt+B: payee sample file. |
| Docs by Ira - review imported transactions | F10: save vouchers; Alt+I: inspect file; F7: refresh file status; Ctrl+S: potential duplicates; Alt+S: duplicate configuration; F6: mapping; F9: transaction dates; F8: ledger. |
| Docs by Ira - accounting voucher | Ctrl+F: autofill. |

#### 7.5 E-mail, printing templates and import

| Context | Official keys and functions |
|---|---|
| Email authentication | L: browser sign-in; Ctrl+P: app password; S: verify/sign in and send. |
| Email screen | F9: email configuration; F8: file format; E: reset login; Alt+S: message template. |
| Voucher Printing | Ctrl+H: template selection; Alt+R: monochrome template; Alt+T: classic template. |
| Invoice Templates | F2: template list; F4: fields; F5: watermark; F6: header image; Alt+F6: footer image; F7: custom fields; F8: font/color; F9: field properties; F10: print settings; Ctrl+L: save; Alt+L: default template; Alt+S: copy classic settings. |
| Import Data | Alt+L: sample Excel files. |

The documented template functions are limited to applicable sales/POS/order/delivery/credit/debit note contexts. Kraftwood may choose original inventory print templates and a sample material-import spreadsheet, but does not need invoice template design or email accounts by default.

#### 7.6 Specialized Tally plug-ins

The following service-specific controls are included for completeness, not for adoption. Their keys are applicable only inside the named plug-in screen.

| Plug-in/context | Official key/action reference |
|---|---|
| Saudi Arabia e-Invoicing: archives/register | Alt+R: unarchived records; Alt+A: archive. |
| Saudi VAT return | Alt+B: save; Alt+W: recompute; Alt+H: save revision. |
| Saudi B2C/B2B overview | Alt+U: invoice status; Alt+T: initiate reporting; Alt+R: retry; Alt+N: restart; Alt+A: undo replacement in applicable section. |
| Bharat Connect registration/access | F6: register; F7: users/B2B IDs; Alt+F8: revoke; F9: activate; Alt+F9: deactivate. |
| Bharat Connect directory | Alt+L: search/update B2B ID; F9: update ID; F7: invite business. |
| Bharat Connect invoice | Alt+S: status; Alt+R: resolve rejection; F6: receipt voucher; Alt+F6: acknowledge buyer payment; F10: invoice/payment view; F7: supplier invoice voucher; Alt+I: map missing master; F5: payment voucher; Ctrl+F5: send payment details; F9: buyers/invoices list. |
| TallyCapital home | F3: login; F4: credit score; F5: eligibility; F6: EMI calculator; F10: callback; Alt+V: information; Alt+R: grievance; Alt+W: withdraw consent; L: loan application; C: eligibility. |
| TallyCapital eligibility/score | Alt+B: CIBIL report; Alt+U: upload books; F4: score. |
| Loan application | F5: eligibility; F6: business KYC; F7: promoter KYC; F8: review/submit; F9: GSTR-3B. |
| CIBIL report | F6: insights; F7: copy CHM reference; F8: dispute; F5: flat-rate calculator (catalogue context). |
| UAE VAT return status list | D: download selected period; F6: all statuses; F7: other periods; U: update report periodicity; C: continue without periodicity update. |
| UAE VAT 201 | Alt+S: manual reconciliation; B: browser login; S: submit; V: reconciliation comparison during submission; Alt+W: revised values; F5: return/nature view; Alt+B: save. |
| UAE e-Invoicing login/registration | V: EmaraTax portal; S: registration-status refresh; Alt+R: password reset; Alt+H: resend OTP; A: admin approval. |
| UAE e-Invoice report | Alt+B: update details; Alt+H: exclude transaction; Alt+L: retrieve status. |
| UAE UOM-to-UQC mapping | F8: unmapped/all units; F5: update mapping; Alt+F: detailed/condensed. |
| UAE party TRN | F4: group; F8: missing details. |
| UAE VAT Rate Setup | F5: rate/group view; F4: stock group; Alt+R: alter group; Alt+S: set rate; Alt+W: clear rate; Alt+V: remove existing master rates. VAT Details: Alt+W: rate details. |
| Kenya eTIMS overview | Ctrl+U: send user details; Alt+T: voucher display action reached from upload-in-progress; Alt+S: modified-after-send context action; Alt+U: select group in ready-to-send context; Alt+N: notices. The catalogue identifies contexts not explicit action names for Alt+T/Alt+S; verify in-app if ever implementing. |
| Kenya eTIMS configuration and tax rates | Alt+V: portal from F11; F9: update Party PIN; F8: all/missing PIN; Alt+S: commodity details for multiple masters; F5: commodity/rate view; Alt+V: group-wide change/remove details; Alt+W: delete selected commodity details. |

### 8. Centralized keyboard command engine

#### 8.1 Registry design

Implement a single client-side registry in React/Next.js. Every menu item, context bar, button and shortcut should call the same command. Avoid scattered `window.addEventListener` handlers that invoke independent save or cancellation functions.

Suggested TypeScript model (design sketch; no dependency on external Tally code):

```ts
type Context =
  | "gateway"
  | "top-menu"
  | "master.list"
  | "master.edit"
  | "voucher.list"
  | "voucher.edit"
  | "voucher.view"
  | "report.rows"
  | "report.columns"
  | "report.filters"
  | "picker"
  | "calculator"
  | "dialog";

type Command = {
  id: string;
  label: string;
  keys: string[];
  contexts: Context[];
  priority: number;
  allowInTextInput?: boolean;
  allowRepeat?: boolean;
  isAvailable: () => boolean;
  execute: () => Promise<void> | void;
};

// Illustrative entries, not a complete production implementation.
const bindings = [
  { id: "voucher.inward.open", keys: ["Alt+F9"],
    contexts: ["gateway", "voucher.list", "voucher.edit"] },
  { id: "master.create.inline", keys: ["Alt+C"],
    contexts: ["picker"] },
  { id: "calculator.show", keys: ["Alt+C"],
    contexts: ["voucher.edit"] },
  { id: "report.column.add", keys: ["Alt+C"],
    contexts: ["report.columns"] },
  { id: "voucher.line.remove", keys: ["Ctrl+D"],
    contexts: ["voucher.edit"] },
  { id: "report.row.hide", keys: ["Ctrl+R"],
    contexts: ["report.rows"] },
];
```

The calculator binding additionally needs a predicate for the relevant numeric field. The command resolution engine must evaluate actual focused subcontext, role, data state, and modal scope; a raw string map alone is not enough.

#### 8.2 Resolution and focus rules

1. Normalize the event key and modifiers using `KeyboardEvent.key`; support function keys, arrows, Escape, Enter, Space and case normalization. Account for keyboard layout and AltGraph when typing. Use physical-key codes only where explicitly necessary.
2. Ignore key events during composition/IME entry. Do not suppress typing, copy/paste, text selection or native caret navigation indiscriminately.
3. Evaluate modal/picker scope first, focused control second, active route/screen third, then allowed global commands. A nested modal should not trigger the underlying form save.
4. Choose exactly one eligible matching command, using context specificity and explicit priority. Report duplicate or ambiguous bindings during development.
5. Call `preventDefault()` only for handled, cancelable key events. It cannot override shortcuts that the browser/OS never delivers. Do not swallow unrelated inputs.
6. Skip auto-repeat for save, cancel, delete, transfer, duplicate, import and other consequential commands. Allow repeat for safe movement.
7. Guard asynchronous commands against reentry; disable save while a request is pending. Database idempotency remains mandatory.
8. Maintain a focus stack and navigation stack. When a selection list or nested master editor closes, restore the exact caller control and selected row, even after server refresh.
9. Share visibility and availability predicates with the shortcut bar. Never advertise unavailable or permission-restricted commands.
10. Render semantic, accessible focusable controls with a visible focus state. Support standard Tab order; don't trap focus except within a modal until it is closed.

#### 8.3 Collision examples

| Shortcut | Context A | Context B | Context C |
|---|---|---|---|
| Alt+C | Picker: create master | Numeric field: calculator | Report columns: add column |
| Alt+D | Draft/master: permitted deletion | Voucher report row: controlled correction | Report column: remove display column |
| Alt+A | Report row: add voucher | Report column: alter column | GST voucher: out of scope |
| Alt+S | Voucher: stock availability | Stock report drill-down: alter material | Other services: excluded |
| Ctrl+Enter | Material picker: edit material | Voucher report: record display | Factory picker: read-only detail (proposed) |
| Ctrl+H | Voucher: mode | Report: view | Printing template: excluded unless implemented |
| Ctrl+R | Voucher: previous narration | Report: hide line | Browser: reload if not handled |
| F4 | Stock report: group/item | Godown report: choose location | Accounting Contra: excluded |
| F5 | Stock report: item-wise | Accounting Payment: excluded | Browser: reload |
| F7 | Filter dialog: recompute subset | Voucher: accounting Journal (excluded) | Stock report: profit (excluded) |
| Ctrl+F8 | Stock Summary: Godown Types | Voucher: Sales Order (excluded) | Browser/OS: test in target platform |
| Alt+F5 | Report: detailed mode | Voucher: Debit Note (excluded) | Desktop shortcut conflicts: test |
| Ctrl+A | Active material/voucher form: accept | Standard text editor: select all or alternate save | Picker modal: confirm selection if defined, never parent form save |

#### 8.4 Web compatibility and fallback

Reference: [Chrome keyboard shortcuts](https://support.google.com/chrome/answer/157179?hl=en), [MDN keydown events](https://developer.mozilla.org/en-US/docs/Web/API/Element/keydown_event), [MDN key values](https://developer.mozilla.org/en-US/docs/Web/API/UI_Events/Keyboard_event_key_values).

A native desktop Tally app has different control over the keyboard than a browser tab. Some combinations may be cancelable on one browser/device but unavailable on others. Test rather than promise interception.

| Combination(s) | Potential conflict | Required handling / suggested fallback |
|---|---|---|
| F1, F3, F5, F6, F7, F11, F12 | Browser help, find, refresh, address focus, caret browsing, fullscreen, developer tools | Test focused app and installed PWA. Expose command palette and visible equivalent buttons. |
| Ctrl+F, Ctrl+G, Ctrl+H, Ctrl+J, Ctrl+O, Ctrl+P, Ctrl+R, Ctrl+U | Browser find, match navigation, history/downloads, file open, printing, reload or source | Handle only when an eligible app command has focus and event is cancelable. Keep accessible search and actions. |
| Ctrl+N, Ctrl+W, Alt+F4, Ctrl+F4 | New window, close tab/window | Treat as high conflict or unavailable in browser. Do not rely on them for essential inventory actions. |
| Ctrl+K, Ctrl+E, Alt+D | Address/search bar focus | Provide direct menu/command palette alternatives; Alt+D must require clear context before any destructive action. |
| Alt+F keys / Alt+letter combinations | OS/window/menu shortcuts; AltGr ambiguity | Test physical Windows keyboard and each supported browser. Do not consume AltGr input. |
| Ctrl+Alt+key | OS, keyboard layout, assistive technology | Test; retain UI alternatives. |
| Ctrl+A | Native select-all | Deliberately resolve form save versus text selection; provide clear alternative such as proposed Ctrl+Shift+Enter accept. |
| Mac function-row keys | Media controls and system shortcuts | Test with Fn/function-key settings; don't assume Windows labels all behave the same. |

Proposed web fallback: an accessible **Commands** button that opens a keyboard-focused search menu; offer a non-conflicting configurable alias (e.g. Ctrl+Shift+K only after browser testing), and standard Tab/Enter access. Show actual verified aliases in command hints. A PWA alone does not guarantee desktop-level capture. Optional Tauri desktop wrapper may improve native menu integration, but some OS shortcuts still cannot be captured universally.

### 9. Tests and acceptance criteria

#### 9.1 Shortcut matrix

Maintain a machine-readable registry test matrix: command ID, key combination, screen/subcontext, focus target, permissions, expected state transition, source/version, supported browsers, fallback and test status.

- For every core binding, test matching context, incorrect context, disabled/unauthorized context and pending network state.
- Test multi-step modal navigation and restoration: Alt+C from material picker → new master → Ctrl+A → original voucher → created material selected.
- Ctrl+Enter on a work item picker must not open editable Factory data.
- On voucher entry, Ctrl+D removes a draft line only; on a report Ctrl+R hides display lines only.
- Alt+F9 inward 100 sheets at location A; Alt+F7 transfer 30 to B; Alt+F8 issue 10 from B to item X; Ctrl+F6 return 2 referencing the issue. Expected stock A=70, B=22, total=92, net item allocation=8 sheets at original issue rate (assuming no other movement).
- Ctrl+F7: actual count and reason create only the difference; cancelled or rejected count changes no stock.
- Ctrl+A once or held repeatedly must not post duplicate vouchers. Simulate timeout, retry and concurrent issue.
- Alt+X tests include denied permission, reversal confirmation, linked return dependencies and successful audit history.
- On report rows compare Enter drill-down vs Shift+Enter expand vs Ctrl+Enter record view; verify back restores position and filters.
- Test Alt+C, Alt+A, Alt+D across report-column vs voucher-row vs picker contexts; no accidental deletion or creation.
- Filter with Ctrl+F; export same authorized scope; verify no hidden or cross-organization cost data leaks.
- Test paste, IME, accented characters, AltGr, text cursor movement, space typing, numeric fields and decimal input.
- Test correct focus after save success, validation failure, cancel, network failure, permission changes and organization switch.
- Test Windows Chrome/Edge as primary operator environment, optionally Firefox, macOS and desktop wrapper. Test all reserved/high-conflict keys in a headed browser, not exclusively synthetic JavaScript events.

#### 9.2 Operator validation

Give a current Tally operator a reference company with representative materials and locations. Ask them to complete new material, stock inward, outward, transfer, linked return, physical stock, work-item cost drill-down and export without touching the mouse. Observe rather than guide; record missed commands, wrong context, unexpected focus or browser interception.

Acceptance requires all task-critical controls to have an achievable keyboard route, original source mappings where applicable, a documented alias where interception is unavoidable, and zero accidental/duplicate stock mutations. Non-inventory shortcut parity is not required.

### 10. Sources and version notes

1. [Official TallyPrime keyboard catalogue](https://help.tallysolutions.com/keyboard-shortcuts-tally-prime/) — general actions, report commands, masters/vouchers, voucher opening, currency, e-invoice, e-mail, templates, import and plug-ins; source dated 24 September 2026.
2. [Official Stock Summary article](https://help.tallysolutions.com/track-your-inventory-stock-summary-tally/) — contextual stock report functions.
3. [Official Godown Summary article](https://help.tallysolutions.com/tally-prime/godowns-locations/godown-summary-tally/) — selectors, comparison columns and drill-down.
4. [Official Movement Analysis article](https://help.tallysolutions.com/tally-prime/inventory-reports/movement-analysis-tally/) — inventory report context.
5. [Official Working with Reports article](https://help.tallysolutions.com/working-with-reports/) — row selection, drill-down and report interaction.
6. [TallyPrime 1.0 release notes](https://help.tallysolutions.com/release-notes-tally-prime-1/) — consistent contextual function-key conventions.
7. [Chrome keyboard shortcuts](https://support.google.com/chrome/answer/157179?hl=en), [MDN keydown events](https://developer.mozilla.org/en-US/docs/Web/API/Element/keydown_event), [MDN key values](https://developer.mozilla.org/en-US/docs/Web/API/UI_Events/Keyboard_event_key_values) — browser behaviour and event-handling references.
8. [KhataOS](https://github.com/khataos/khataos) — optional interaction research reference, not the authority for shortcut accuracy. No source code copied; confirm its licence before reuse.

The key associations are factual reference data; the Kraftwood behavior, precedence, safeguards, aliases and testing criteria are proposed independent implementation decisions. The source includes release-specific differences and recent connected-service shortcuts, which may not exist in the company's installed release. It is not possible to guarantee universal parity from documentation alone: some screen-specific actions are documented only in feature guides, some entries in the catalogue lack full action/shortcut descriptions, and browser/OS delivery varies. Verify the exact installed version and live keyboard behavior before marking a binding complete.

