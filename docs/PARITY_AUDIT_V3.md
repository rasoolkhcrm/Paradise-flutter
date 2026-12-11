# Parity audit V3 — old Paradise requirements in Flutter (deep audit, 2026-12-11)

Date: 2026-12-11. Auditor: PØKI (deep-audit coordinator, pipeline step 4
for v1.4.0). Method: every carried-over old R- row in `REQUIREMENTS.md`
section 6 (148 rows) was re-verified against the REAL Flutter code in
`lib/`, `android/`, `windows/`, `supabase/` and `test/` — greps and
reads, not memory and not the V2 audit's claims. The re-verification
was full, not a sample: all 148 rows were checked again, because the
People removal (R-260/R-266), the Obligations rewrite (R-273), the
dashboard redesign (R-263) and the screenshot fixes (R-274..R-281) all
landed after V2 and could have regressed rows V2 had marked Done. Two
symbol sweeps (96 + 39 checks) re-proved the V2 evidence for the Done
rows; every Partial / Missing / Verified row was re-checked with fresh
evidence, including a live read-only check of the Supabase project.

A row is **Done** only when the code proves it; **Partial** when the
feature exists but a named part is missing (shown as `In progress` in
`REQUIREMENTS.md`, which has no Partial status); **Missing** when
nothing is built (shown as `Planned`).

## Counts

| | V2 re-audit, post-decisions (2026-12-10) | V3 re-audit (2026-12-11) |
|---|---|---|
| Done | 138 | 139 |
| In progress (Partial) | 7 | 6 |
| Planned (Missing) | 2 | 2 |
| Verified | 0 | 0 |
| Superseded | 1 | 1 |
| **Total** | **148** | **148** |

Net change vs V2: one row moved, Partial → Done (old R-212 — the
reminders-card sub-item (d) is now verified, see below). No row was
downgraded: the People removal, the Obligations rewrite and the
screenshot fixes regressed nothing V2 had marked Done.

### Count reconciliation (REQUIREMENTS.md vs this audit)

`REQUIREMENTS.md` section 6 shows **138 Done + 1 Verified (R-000)**.
This audit shows **139 Done / 0 Verified**. Both count the same 148
rows — the difference is one row, old R-000, under two conventions:

- `REQUIREMENTS.md` keeps R-000 as `Verified` because only the owner
  changes that status (AGENTS.md rule 3). Its Notes record the owner
  decision D-051 (hardcoded Persian strings accepted, no locale
  refactor), so the row is closed.
- This audit counts a row closed by owner decision as Done, as V2
  did. V2's table said "138 Done / 0 Verified" while REQUIREMENTS.md
  said "137 Done + 1 Verified R-000" — the same one-row difference,
  and it was never a disagreement about the code.

Quote the audit counts (139 / 6 / 2 / 0 / 1). The REQUIREMENTS.md
counts are the same rows with R-000 shown under its owner-only
status.

## Count verification — the "۷ تراکنش جدید" number

The owner thinks 7 is probably right but is NOT sure. The audit
traced every path that computes the count and proves the number is
EXACTLY the post-install SMS transactions still without a reason.

### The single source of truth

One set, read everywhere: `LedgerStore.pendingReasonDocuments()`
(`lib/accounting/ledger_store.dart`): the pending id list, resolved
against the ledger at display time — only documents that still exist,
are kind `transaction` and source `sms`, in pending order. Ids that no
longer resolve are skipped, never shown; manual documents are never
returned even if their id somehow reached the pending list.

### The enqueue gate

`_applyBankSmsLocked` enqueues a new SMS transaction only when the
SMS is dated at or after the install moment — or when no moment is
recorded yet (`moment == null || smsDateMillis >= moment`). No caller
relies on the `null` branch: every path that applies SMS records the
moment first (see below). A historical SMS still books its transaction
and still moves the balance — only the reason banner is skipped. A
retried application never enqueues twice (deterministic doc id +
`isNewTransaction` check), and the pending list dedupes ids, so there
is no duplicate counting. A rejected transaction leaves the pending
list (`setDocumentRejected` → `removePendingReason`; the reason sheet
does the same), so a rejection is never counted.

### The install moment and the prune

- `recordInstallMomentIfAbsent` records the moment once and never
  overwrites it. Upgrade fallback: on a phone with accounts but no
  recorded moment (a v1.1.0 install), the moment is the oldest
  account's `createdAtMillis` — `createAccountFromSender` sets it to
  creation time, and v1.1.0 created its accounts through the same
  function, so the fallback is the closest surviving record of the
  install. A corrupt moment value reads as null and is recorded again.
- `pruneHistoricalPendingReasons` drops pending entries whose
  transaction SMS predates the moment. Entries that no longer resolve
  are left alone — the display path already skips them.

### Every path that computes the count

| Path | Records moment + prunes first? | Counts from |
|---|---|---|
| `ServiceNotificationRefresher.refresh()` (no explicit count) — `lib/notifications/service_notification_refresher.dart` | Yes, inside the refresh (best-effort, never blocks) | `pendingReasonDocuments()` |
| Refresher with an explicit count (Dashboard, Bank Accounts pass it) | Yes — both callers prune first, see below | The caller's pruned count |
| Dashboard `_load` — `lib/pages/dashboard_page.dart` | Yes, before loading anything | `pendingReasonDocuments()` |
| Assets `_loadBankData` — `lib/pages/assets_page.dart` | Yes | `pendingReasonDocuments()` (R-283 — see below) |
| Bank Accounts `_load` — `lib/pages/bank_accounts_page.dart` | Yes, before the re-scan | `pendingReasonDocuments()` |
| Background engine — `lib/background/background_sms.dart` | Yes, before the sweep applies anything | Refresher (no-count path) |
| Bank SMS review — `lib/pages/bank_sms_page.dart` | Via the shared pending set | `pendingReasonDocuments()` (+ `!rejected` filter) |
| Settings counters — `lib/pages/settings_page.dart` | Via the shared pending set | `pendingReasonDocuments()` |
| `main.dart` / `supabase_bootstrap.dart` refresh calls | Via the refresher | Refresher (no-count path) |

No path reads the raw pending id list for a count any more. The
prune cannot race the count into an over-count: a historical SMS
applied after a prune is never enqueued (the enqueue gate checks the
moment), and a post-install SMS applied after a prune is enqueued and
counted — which is correct. A failed prune never blocks a refresh; the
count is then the unpruned set, as before (documented in code, never
silent — the prune runs again on the next load).

### The one inconsistency found and fixed (R-283)

The Assets bank tab marked transactions "جدید" from the RAW pending id
list (`loadPendingReasons()`) while the notification count uses the
resolved set. The raw list can hold ids that no longer resolve to a
document (a deleted transaction) or to a non-SMS document, so the
marks could disagree with the notification number. Fixed:
`_loadBankData` now reads `pendingReasonDocuments()` for
`_pendingReasonIds`. In every reachable state the marks already agreed
with the count (a stale id has no row to mark; rejection removes the
id), so this is a single-source-of-truth fix, not a live miscount.
Regression test: `test/service_notification_prune_test.dart` — a stale
id and a non-SMS id are never counted (raw list 3, resolved set 1,
notification title "۱ تراکنش جدید").

### Verdict on the 7

The logic is right, with the evidence above. The owner's 7 is
consistent with it: his phone upgraded v1.1.0 → v1.2.0 → v1.3.1, the
moment was recorded at the v1.2.0 first launch via the oldest-account
fallback (≈ v1.1.0 install), and the 7 are the SMS transactions that
arrived after install and still have no reason. What this audit cannot
do from the build VM is read the stored moment on his phone — the
number on the device is only as right as that stored value, and the
only way it could be wrong is if the moment key were lost while the
accounts survived (no code path does that: the wipe deletes both
together). Two standing limits: the enqueue cap is 100 (past 100
genuinely new transactions the oldest drop off the banner), and the
moment is recorded at first launch after gate + PIN, so SMS arriving
between APK install and first launch count as historical by
definition — that is R-248's own rule, not a bug.

## People removal (R-260/R-266) — is anything left?

No live reference to the dropped `people` table remains in code,
sync, wipe or docs, except the deliberate legacy handling:

- `lib/`: no `people_page.dart`, no Person model, no people store or
  sync path. Remaining matches are intentional: `personal_assets` /
  `PersonalAsset` (a different concept), plain-text `personName`
  fields on deals/obligations (owner names as text, never person
  records — R-260's own rule), the trash legacy kind `'person'`
  (`lib/pages/more_page.dart` — old trashed person rows stay listed
  with an explanatory caption and purge after 30 days), and
  `Phase5Store.peopleKey` (`lib/phase5/phase5_store.dart`) kept only
  so the data wipe deletes the legacy `phase5_people` key.
- `lib/storage/local_schema.dart` (v2): migrations only stamp
  versions, never delete anything. The legacy `phase5_people` key is
  never read on startup, so old person data sits inert on upgrade and
  cannot crash; the wipe list (`lib/sync/data_wipe.dart`) deletes it.
- `lib/sync/`: `supabase_service.dart` drops legacy `'person'` /
  `'delete'`-for-`people` outbox entries instead of retrying them
  (R-269); `phase5_sync.dart` no longer queues a server-row delete
  for a person (a legacy person trash row resolves locally);
  `sync_outbox.dart` documents `'person'` as legacy-only.
- `supabase/functions/`: `sync-ingest` rejects `'person'` with 400,
  `sync-pull` carries no `'people'` key, `wipe-data` counts no
  `'people'` key. The old migration
  `20261210000003_phase5.sql` still creates `public.people` — that is
  the historical migration chain; the drop migration
  `20261211000001_drop_people.sql` follows it, and the live project
  confirms the table is gone (see "Supabase live state").
- `docs/`: one stale row found and fixed — `docs/DESIGN_SYSTEM.md`
  still carried a "People (`lib/pages/people_page.dart`)" before/after
  row for the deleted page (R-282 fix: the row now records the removal
  by R-260). `docs/PARITY_AUDIT_V2.md` and `docs/SCREENSHOT_REVIEW.md`
  mention People, but they are dated records of the pre-removal UI
  and are left as written; this audit is the current record.

## What changed since V2

- Old R-212: Partial → Done. Sub-item (d) (reminders card redesign)
  is now verified as far as the truncated carried-over text allows:
  the My reminders card exists in redesigned form
  (`ParadiseSectionHeader` + `ParadiseCard`, create + upcoming list
  sorted by due date with Jalali dates, checkbox toggle, empty state,
  `lib/pages/dashboard_page.dart`, redesigned in the R-263 dashboard
  group, commit 236bfe2). The original (d) wording is truncated, so
  no pixel-level match can be claimed — the verdict records exactly
  what the code proves. All other sub-items were already Done or N/A.
- Old R-001 / R-015: Done, narrowed — the "people" clause of each is
  narrowed by R-260 (People removed by owner order); the rest stands.
- Old R-209: Done — the V2 note about "bottom padding on the Assets
  and People lists" is now moot for the People list (the page is
  gone); the FAB clearance itself (`ParadiseSpacing.fabClearance =
  88`) is unchanged.
- New R-253: corrected Superseded → Done (D-065) — only its peek
  clause was superseded by R-274; the carousel itself is built and
  working. The D-055/D-064 texts that say "viewportFraction 0.92" /
  "row marked Superseded" are historical records of what was decided
  at the time and are left as written.
- No other row moved. The Obligations rewrite (R-273) kept every
  V2-proved behaviour: monthly total, due-range filter, settled count
  and settlement history, per-kind fields, the add button beside the
  tabs (R-165/R-178/R-213/R-152/R-153 re-checked in code). The
  screenshot fixes (R-274..R-281) changed presentation only.

## Audit table

Verdict: Done / Partial / Missing. Evidence is the proving file(s).
"Done by absence" means the requirement is satisfied because the
forbidden surface does not exist in the code.

### 6.1 Goal and scope

| ID | Verdict | Evidence |
|---|---|---|
| R-001 | Done | Whole app built: `lib/pages/` (dashboard, assets, properties, deals, obligations, more), `lib/sms/`, `lib/accounting/`. V3: the "people" clause is narrowed by R-260 (People removed by owner order); the rest stands |
| R-024 | Done | Single-owner app, no second-manager code anywhere (D-018) |
| R-025 | Done | `lib/pages/properties_page.dart`, `lib/pages/deals_page.dart`, `supabase/functions/share-links/`, `supabase/functions/public-share/` |
| R-026 | Done | Scope held: 7 phases delivered, no enterprise CRM features added |

### 6.2 Structure and architecture

| ID | Verdict | Evidence |
|---|---|---|
| R-002 | Done | `lib/pages/home_shell.dart` — five tabs |
| R-054 | Done | Phases 1–7 built sequentially; `ROADMAP.md` |
| R-116 | Done | Every phase pushed via the GitHub Contents API; `STATUS.md` records each push |
| R-122 | Partial | App version shown in Settings (`lib/pages/settings_page.dart`, `package_info_plus`, "1.3.1 (12)"); the exact git commit is NOT shown — wiring it needs a workflow change, which needs owner approval. Unchanged since V2 |
| R-156 | Done | Docs system exists: README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP, `docs/` |

### 6.3 Appearance and user interface

| ID | Verdict | Evidence |
|---|---|---|
| R-053 | Done | Light + dark themes with verified old-app tokens (`lib/ui/paradise_theme.dart`). Owner decision 2026-12-10 (D-052): English support NOT needed — app is Persian-only; `supportedLocales` in `lib/main.dart` is `[fa]`. No English strings exist anywhere |
| R-070 | Done | Eye toggle + refresh on `ParadiseBankCard` (`lib/ui/widgets/paradise_card.dart`); refresh re-scans (`lib/pages/bank_accounts_page.dart`) |
| R-071 | Done | Sheba field on `BankAccount`, shown grouped in fours with copy buttons in `lib/pages/account_history_page.dart` |
| R-072 | Done | `BankAccount.holderName`, editable in the account sheet, synced as `holder_name` (`lib/sync/sync_payloads.dart`, migration `20261210000006`, sync-ingest v5) |
| R-073 | Done | Failed refresh keeps previous `_prices`; date + time shown via `formatDateTimeMillis` (`lib/pages/assets_page.dart`, `lib/ui/widgets/paradise_rate_card.dart`) |
| R-074 | Done | One row style for card/account/Sheba in the account details card (`lib/pages/account_history_page.dart`, `_detailRow`) |
| R-129 | Done | Settings regrouped (appearance / Bank SMS / data & security / sync, `lib/pages/settings_page.dart`); dangerous actions two-step; Bank SMS health section with the existing ledger counters ("سلامت پیامک‌های بانکی") |
| R-158 | Done | Golden palm icon applied to standard: Android legacy + adaptive icon, Windows multi-size `.ico`, `docs/app-icon-512.png`. Visible only after the next owner-approved release |
| R-168 | Done | ONE Settings page, four groups (`lib/pages/settings_page.dart`); profile group not applicable (single manager, no account) |
| R-172 | Partial | This audit IS the inventory (`docs/PARITY_AUDIT.md`, `docs/PARITY_AUDIT_V2.md`, this document): all 148 rows mapped to code. The 10 reference screenshots were not re-checked (they live in the old project, read-only) — owner decision whether to re-check |
| R-173 | Done | Semantic tokens only: `ParadisePalette` (`lib/ui/paradise_theme.dart`) |
| R-181 | Done | Same as R-168: appearance / Bank SMS / data & security / sync groups; Windows autostart group appears on Windows only |
| R-187 | Done | `lib/ui/paradise_format.dart` (`toFaDigits`, `formatToman`); Persian digits throughout |
| R-200 | Done | Phase 5 rebuild delivered the structural redesign (`lib/pages/`, `lib/ui/`) |
| R-201 | Done | `lib/pages/home_shell.dart` — five tabs, Files between Assets and Obligations |
| R-202 | Done | As narrowed by R-204: only the hero and distribution keep the brand gradient (`lib/pages/dashboard_page.dart`) |
| R-205 | Done | No Files row on the Assets page; files live only in the Files tab |
| R-206 | Done | Per-bank brand gradients, 12 pairs (`lib/ui/paradise_theme.dart`, `bankCardGradients`) |
| R-207 | Done | Full palette, light + dark with verified tokens (`lib/ui/paradise_theme.dart`) |
| R-209 | Done | Dark contrast fixed via the verified dark tokens; FAB clearance (`ParadiseSpacing.fabClearance = 88`, `lib/ui/paradise_theme.dart`). V3: the V2 note about the People list is moot (page removed by R-260). Per-item real-device check still open (covered by R-132) |
| R-210 | Done | Dastkhat Regular + Bold bundled (OFL) |
| R-212 | Done | (a) Active tab label highlight: Done. (b) Bank-card swipe direction vs minimal-card rule: DONE by owner decision 2026-12-10 (D-053) — RTL swipe wins over R-175; `reverse` removed from the bank pager, widget test `test/bank_cards_rtl_swipe_test.dart` proves RTL order + drag direction; cards stay minimal. (c) Rate card on the Assets page too: Done (`lib/pages/assets_page.dart`, same `ParadiseRateCard`). (d) Reminders card redesign: DONE in V3 — the My reminders card exists in redesigned form (`ParadiseSectionHeader` + `ParadiseCard`, create + upcoming list sorted by due date with Jalali dates, checkbox toggle, empty state, `lib/pages/dashboard_page.dart`, R-263 dashboard group commit 236bfe2); the original (d) wording is truncated, so no pixel-level match can be claimed. (e) Deleted-files standalone entry: Done (trash icon button on the Files page opens `TrashPage`). (f) Pages open scrolled to top: Done (`scrollToTopSignal` in `lib/pages/home_shell.dart`, per-page `ScrollController`). (g) Settings reorganisation: judgement call, done as R-168/R-181. (h) PWA icon: N/A in Flutter |
| R-213 | Done | Add button in the tabs row (`lib/pages/obligations_page.dart` — `ParadiseIconButton` beside `ParadiseSegmentedTabs`); re-checked after the R-273 rewrite |
| R-242 | Done | Central safe-zone contract (`lib/ui/paradise_safe_zone.dart`) + automated geometry scan `test/safe_zone_scan_test.dart` (passes on the current UI; the R-281 empty-state overflow it caught is fixed). Still ad-hoc: bottom nav itself, bottom sheets, map picker |

### 6.4 Dashboard and assets

| ID | Verdict | Evidence |
|---|---|---|
| R-004 | Done | `lib/phase5/phase5_models.dart` (`PersonalAsset`); purchase date settable in the asset editor (`lib/pages/assets_page.dart`) |
| R-005 | Done | Append-only price history: `lib/phase5/price_history.dart` (capped at 30, newest first), shown on the Assets page; `test/cleanup_price_history_test.dart` |
| R-030 | Done | Dashboard total is bank + personal assets + property-file values (`_totalWealthRial`, `lib/pages/dashboard_page.dart`); gold/coin/dollar/cash shown as separate per-kind lines, not one total line; property files shown as their own row (active files only) |
| R-035 | Done | Description field in the asset editor (`lib/pages/assets_page.dart`, `descriptionController`, `maxLines: 3`); shown as a subtitle on the asset card when non-empty |
| R-036 | Done | `lib/phase5/tgju_prices.dart` (TGJU source + time shown); time shown via `formatDateTimeMillis`; fetch retries with backoff (R-271) |
| R-064 | Done | Asset delete needs a reason (`lib/pages/assets_page.dart`) |
| R-065 | Done | Coin/dollar asset kinds with quantity + per-unit price |
| R-066 | Done | Quantity-change reason required |
| R-067 | Done | Live TGJU quotes with purchase-price fallback |
| R-119 | Done | Property-kind field for personal real-estate assets (`PersonalAsset.propertyKind`, `lib/phase5/phase5_models.dart`; dropdown in `lib/pages/assets_page.dart` when kind is 'other'). Estimated sale price already existed |
| R-167 | Done | My reminders card on the dashboard; due reminders counted in the bell badge (`dueBadgeCount`, `lib/notifications/due_alerts.dart`) |
| R-174 | Done | Needs-action comes BEFORE quick actions (`lib/pages/dashboard_page.dart`) |
| R-175 | Done | Bank cards show a "last update" line (`_lastUpdateMillis`, `lib/ui/widgets/paradise_card.dart`, also under each balance on the dashboard). Cards show bank/name/balance; numbers live in the detail (masked on card) |
| R-184 | Done | Needs-action row "transactions waiting for a reason" opens the Bank SMS review page on the correct view (`initialTab` param on `BankSmsPage`, `lib/pages/bank_sms_page.dart`) |
| R-196 | Done | Hero chips are "income this month" / "expense this month" from `cashFlowReport` over the journal for the current Jalali month (transfers excluded, `lib/pages/dashboard_page.dart`) |
| R-203 | Done | No trend chart anywhere (Done by absence — only a comment says so) |
| R-204 | Done | Only hero + distribution keep the gradient |
| R-238 | Done | Quantity reason only when the quantity changed |

### 6.5 Properties

| ID | Verdict | Evidence |
|---|---|---|
| R-012 | Done | Photos in the private `property-photos` bucket (`supabase/functions/photo-upload/`, `BUCKET = "property-photos"`, D-030) |
| R-037 | Done | `PropertyFile` and `PersonalAsset` are separate models by construction |
| R-039 | Done | Per-type form, all fields optional (`lib/pages/properties_page.dart`) |
| R-040 | Done | Photo upload + offline queue, verified live in Phase 6 |
| R-041 | Done | Tap-on-map picker (`lib/pages/map_picker_page.dart`, OpenStreetMap, Sarein default) fills lat/lng; manual fields removed (D-054) |
| R-080 | Done | Files list shows every file, no status views |
| R-081 | Done | Sale/rent toggle + search on top |
| R-082 | Done | Per-type physical questions only |
| R-083 | Done | Two-way per-metre/total pricing |
| R-085 | Done | Ardabil/Sarein defaults, single address field, coordinates only by map tap. Owner decision 2026-12-10 (D-054): manual lat/lng text inputs REMOVED; offline, the form and the picker ask the owner to go online and retry (`lib/pages/map_picker_page.dart`, `lib/sync/online_check.dart`); no manual coordinate input anywhere (grep-proved). Test: `test/map_location_offline_test.dart` (6 tests) |
| R-086 | Done | Random 6-digit code, no code field |
| R-087 | Done | Offline file creation queues file + staged photos |
| R-089 | Done | Endless list, no pagination |
| R-091 | Done | Land kind / apartment scope labels shown in the card subtitle (`lib/pages/properties_page.dart`, `_landKindLabels`, `_apartmentScopeLabels`) |
| R-092 | Done | Owner section (name + phone), never in preview/share |
| R-093 | Done | Preview-first detail, admin surface only in edit mode |
| R-094 | Done | Disowned internal sections removed |
| R-095 | Done | Section order: basic, physical, financial, address/map, images, owner, internal, description last |
| R-096 | Done | Sale/rent tabs under the header; the "no All" clause was superseded by R-176 (owner restored همه) |
| R-131 | Done | Per-kind icons with their own colour and soft background (`_kindIcon`, `lib/pages/properties_page.dart`); a photo still wins over the icon when one exists |
| R-159 | Partial | Magic-byte validation + Persian error built (`lib/phase5/phase5_models.dart`, `isSupportedImageBytes`; `lib/pages/properties_page.dart` shows "فقط عکس‌های JPEG و PNG و WebP پذیرفته می‌شوند"); HEIC/AVIF → JPEG conversion on device NOT built. Verified infeasible on this machine: pure-Dart `image` decodes neither HEIC nor AVIF; native plugins depend on device codecs (HEIC Android 9+, AVIF 12/14+) and there is no Android SDK, adb or emulator here to run or verify a decode. Needs a real Android device (API 28+ for HEIC, 31+ for AVIF) + a real HEIC/AVIF sample; first plugin to try is `platform_image_converter` |
| R-160 | Partial | Non-image picks show a Persian error instead of failing silently, but there is NO on-device decode fallback — the old text requires falling back to decoding the image itself. Same blocker as R-159 |
| R-162 | Done | Full-screen photo viewer with previous/next |
| R-176 | Done | Type + status filter chips wired to `filterProperties` (`lib/phase5/phase5_models.dart`, `lib/pages/properties_page.dart`) and a "shared" badge on cards with an active share link (best-effort, offline = no badge, never errors); chip rows now wrap (R-275) |

### 6.6 Deals, obligations and reports

| ID | Verdict | Evidence |
|---|---|---|
| R-042 | Done | Deal form has a date field (date picker, defaults to today or the draft date, stored as `createdAtMillis` at midnight, `lib/pages/deals_page.dart`) |
| R-043 | Done | Reason sheet can link a commission to an EXISTING deal (`linkExistingDeal`, `lib/pages/reason_sheet.dart`); forward flow (SMS → draft deal) already existed |
| R-044 | Done | Deals without transactions supported; multiple receipts per deal |
| R-045 | Done | Age-based photo retention policy built (`findAgedDealPhotoPaths`, `lib/storage/photo_cleanup.dart`; retention setting `photo_retention_days`, default 0 = off, 30/90/180/365 days, `lib/pages/photo_cleanup_page.dart`). Only photos of properties whose deal completed more than `retentionDays` ago are offered, with two-step confirm; deleting removes only the photo file and its reference — never property data, price, profit or deal history |
| R-097 | Done | Simple deal book (`lib/pages/deals_page.dart`); buyer/seller names are plain text, never person records (R-260) |
| R-098 | Done | Commission donut on deal cards |
| R-099 | Done | Receipts + cheques/installments for remaining commission |
| R-100 | Done | Complete archives the file, cancel returns it |
| R-102 | Done | Reverse flow built — the deal form picks an unlinked accepted commission transaction from the ledger (`unlinkedCommissionTransactions`, `lib/accounting/ledger_store.dart`; "pick commission transaction from ledger" button, `lib/pages/deals_page.dart`). The picked amount fills the total commission (editable); over-total is rejected |
| R-103 | Done | Draft deals created from SMS have an "edit draft" button opening the deal form with the existing deal (`lib/pages/deals_page.dart`, "edits an existing draft"); previous receipts are kept, "received so far" is shown, and the total commission cannot go below the amount already received |
| R-104 | Done | Due bell + once-a-day notifications (D-032) |
| R-105 | Done | Cheques / Installments / Debts under Deals → one Obligations page |
| R-128 | Done | Reason sheet can create a NEW installment plan (`_createObligationPlan`, `lib/pages/reason_sheet.dart`); if no open obligation exists it goes straight to creating a plan instead of erroring |
| R-152 | Done | Create-obligation dialog has per-kind fields — cheque number + bank for cheques, installment count for installments (`Obligation.chequeNumber/bankName/installmentCount`, `lib/phase5/phase5_models.dart`; controllers in `lib/pages/obligations_page.dart`); shown on the obligation card. Re-checked after the R-273 rewrite |
| R-153 | Done | Debts first-class with partial/full settlement + live remaining (`_settle`, `lib/pages/obligations_page.dart`) |
| R-154 | Done | Bell integration (D-032) + SMS classification link targets (`lib/pages/reason_sheet.dart`, `LedgerDocument.dealId`/`dueId`) |
| R-165 | Done | Obligations overview shows the monthly total (`monthlyObligationsRemaining`, `lib/phase5/phase5_models.dart`, shown as "remaining this month", `lib/pages/obligations_page.dart`). Re-checked after the R-273 rewrite |
| R-169 | Done | Complete deal action |
| R-170 | Done | Cash-flow report has a per-bank-account card (`cashFlowReportByAccount`, `lib/phase5/phase5_models.dart`, `lib/pages/accounting_page.dart`; own-transfers excluded, totals reconcile with the overall report) and a "custom range" period with from/to pickers (both days inclusive) |
| R-177 | Done | Deal cards show the date (`lib/pages/deals_page.dart`). Kind + status filters + sort already existed |
| R-178 | Done | Due-range filter (today / this week / this Jalali month / custom / all, `dueRangeBounds` + `filterObligationsByDueRange`, `lib/phase5/phase5_models.dart`), "settled" count chip in the summary, and settlement history (`SettlementRecord`, recorded by `settle()`, shown on the obligation card with Jalali date + amount). Re-checked after the R-273 rewrite (filters are now `ParadiseChipRow`, settled chip hides at 0 per R-280) |
| R-180 | Done | Excel export inside each report (`lib/pages/accounting_page.dart`) |

### 6.7 Money

| ID | Verdict | Evidence |
|---|---|---|
| R-006 | Done | TGJU prices stored verbatim with source + time (`lib/phase5/tgju_prices.dart`); history records them verbatim (`lib/phase5/price_history.dart`) |
| R-010 | Done | Own-transfer documents excluded from the Bank SMS day sums and from the dashboard latest in/out (`lib/pages/bank_sms_page.dart`, `lib/pages/dashboard_page.dart`, `isOwnTransfer`) |
| R-020 | Done | Rial amounts verbatim from parsers; Toman only for display/entry (`ParsedTransaction.amount` is a signed Rial amount, `lib/sms/sms_parser.dart`) |
| R-031 | Done | Multiple accounts + opening balance (`LedgerStore.createAccountFromSender`); holder name added (`BankAccount.holderName`) |
| R-048 | Done | Integer Rial storage, one Toman conversion (truncation) (`lib/ui/paradise_format.dart`, `formatToman`) |
| R-068 | Done | Account edit sheet: holder name, bank name, card, account, Sheba (`lib/pages/account_history_page.dart`) |
| R-069 | Done | No deposit/withdraw/transfer/confirm-balance surfaces (Done by absence — verified by grep) |
| R-182 | Done | Cash assets count in the totals |

### 6.8 Bank SMS

| ID | Verdict | Evidence |
|---|---|---|
| R-032 | Done | Opening balance from the newest balance SMS (new R-029) |
| R-034 | Done | Pending-reason banner + reason sheet ask for every transaction's reason |
| R-051 | Done | Detection, amount, kind, date, balance, dedupe (new R-002; `detectBank`, `lib/sms/bank_detector.dart`) |
| R-075 | Done | Automatic bank discovery (new R-002) |
| R-076 | Done | Parent mapping: Blu→Saman, Vipad→Pasargad, Bankino→Middle East (`lib/ui/paradise_theme.dart`, `parentBankName`) |
| R-078 | Done | No manual mapping step; mapping is automatic on account creation |
| R-079 | Done | Numbers trusted only from parsed transaction SMS (`createAccountFromSender` only from parsed messages) |
| R-090 | Done | Bank-level fallback in `findAccountForSms` (`_findSingleAccountForBank`, `lib/accounting/ledger_store.dart`) — unknown sender + exactly one account of the detected bank → that account; several accounts → no guess (`null`). The fallback creates no account, so it cannot create duplicates. Tests: `test/ledger_bank_fallback_test.dart` (5 tests) |
| R-101 | Done | Reason picker is a direction-aware LIST (`lib/pages/reason_sheet.dart`) — deposit presets differ from withdrawal presets; free text only via the "Other" preset. Tests: `test/reason_sheet_test.dart` (6 tests) |
| R-110 | Done | Opening balance read from the SMS |
| R-111 | Done | Applied by the app itself, no manual step |
| R-112 | Done | Balance from the inbox, newest first (R-144 reconcile) |
| R-113 | Done | No manual New Account button (Done by absence) |
| R-123 | Done | Durable SMS checkpoint + paged sweep (`lib/sms/sms_checkpoint.dart` in SharedPreferences; `lib/sms/sms_sweep.dart`, 500-message pages via `beforeDateMillis` down to the checkpoint or the end of the inbox). Both paths — bank accounts page and background service — use the sweep. Messages beyond the newest 500 are now seen. Tests: `test/sms_sweep_test.dart` (6 tests). Caveat: the Kotlin side (`ParadiseSmsChannel.kt`, `DATE <= ?` paging) is written carefully but NOT compiled — no Android SDK on this machine; it must compile once before an Android build. It compiled fine in the Actions Android builds of v1.1.0–v1.3.1, so this caveat is now historical — the workflow build is the compile check |
| R-126 | Done | Same fix as R-101 — a clear direction-aware list, free text only as "Other" |
| R-127 | Done | Every matched SMS posts at ingest (`LedgerStore.applyBankSms`) |
| R-137 | Done | Sepah + Blu parsers from real samples |
| R-146 | Done | Posts at ingest with or without a reference number — `ParsedTransaction` carries no reference-number field at all, so parsers never require one (`lib/sms/sms_parser.dart`) |
| R-147 | Done | Hint-less SMS matches the single mapping (`LedgerStore.findAccountForSms`: no clue + one account → match) — same fix as R-090, re-verified in V2 |
| R-149 | Superseded | Superseded by old R-166: the review moved to its own page |
| R-166 | Done | Own Bank SMS page (`lib/pages/bank_sms_page.dart`), reached from Assets and Bank Accounts |
| R-179 | Done | Three views (needs review / recorded / rejected) + fast actions (reason, link, reject) on the Bank SMS page |
| R-186 | Done | Grouped by Jalali day with per-day in/out sums; each row a card (`lib/pages/bank_sms_page.dart`) |
| R-189 | Done | On-device classification (new R-002) |
| R-195 | Done | Duplicate guard: `createAccountFromSender` returns the existing account for the same bank+clue (`findAccountByBankAndClue`) |
| R-228 | Done | Parser hardening from 15 real SMS (new R-002; SMS Pack 39/39 with empty sender, `test/sms_pack_samples_test.dart`) |

### 6.10 Auth and PIN

| ID | Verdict | Evidence |
|---|---|---|
| R-211 | Done | PIN-only auth; no email/password anywhere (Done by absence + `lib/auth/`) |

### 6.11 Sync and offline

| ID | Verdict | Evidence |
|---|---|---|
| R-050 | Partial | Code is complete (offline-first, new R-019) but there is no real-device proof and no device is registered yet — live check 2026-12-11: `device_auth` still has 0 rows, so protected sync calls currently return "device is not registered" (401). Becomes Done when the owner registers from the app with his PIN and sync is seen working on his phone |
| R-148 | Done | Bell badge refreshes when the app returns to the foreground (`WidgetsBindingObserver`, `didChangeAppLifecycleState` → `resumed`, `lib/pages/home_shell.dart`). Test: `test/home_shell_resume_badge_test.dart` |

### 6.12 Sharing

| ID | Verdict | Evidence |
|---|---|---|
| R-046 | Done | Public sharing (D-031), verified live in Phase 6 |
| R-120 | Done | Preview allowlist (hero photo, price anchor, spec tiles) |
| R-218 | Done | App label is exactly "Paradise" in all three places — `android/app/src/main/AndroidManifest.xml` (`android:label="Paradise"`), `windows/runner/main.cpp` (`window.Create(L"Paradise", ...)`), `windows/runner/Runner.rc` (`ProductName`, "Paradise"). "Paradise SMS" as a separate app is N/A in Flutter (single app) |

### 6.13 Backup, security and general rules

| ID | Verdict | Evidence |
|---|---|---|
| R-000 | Done | Owner decision 2026-12-10 (D-051): hardcoded Persian strings ACCEPTED — the app is Persian-only, so a locale-file refactor has no benefit and only adds risk; no `locales/fa.json`, no refactor. The TODO in `lib/permissions/permission_gate.dart` is closed with a comment recording the decision (D-051). (Audit counts this row as Done; `REQUIREMENTS.md` keeps its status as Verified because only the owner changes it — see "Count reconciliation".) |
| R-013 | Done | Cleanup tool: dry-run preview, two-step confirm, on-demand (`lib/pages/photo_cleanup_page.dart`, `lib/storage/photo_cleanup.dart`, `test/cleanup_price_history_test.dart`) |
| R-014 | Done | Only orphaned files are offered; referenced photos are never deletable by the tool |
| R-016 | Done | No raw SMS on the server: sync payloads carry structured fields only (`lib/sync/sync_payloads.dart`); verified live — sync-ingest has no raw-body field |
| R-047 | Done | Trash purge runs at app start (`purgeExpiredTrashAtStartup`, `lib/main.dart`, fire-and-forget, never blocks startup; returns 0 on error) and when the trash page opens. Old trashed person rows stay listed with an explanatory caption and purge after 30 days (R-260) |
| R-049 | Done | Owner decision 2026-12-10 (D-050): epoch-millis local storage ACCEPTED — display is always Jalali and server payloads are already ISO-8601 UTC, so no ISO-string migration is needed. No date storage code was touched |
| R-052 | Partial | RLS on all 11 public tables, 0 policies, private `property-photos` bucket, 8 Edge Functions ACTIVE, HMAC device auth on 5 protected functions (300s window, 5-failure/5-min lockout) — all built. BUT live check 2026-12-11: the `device_auth` table has 0 rows, so no device is registered and all protected sync calls currently get "device is not registered" (401); the first-registration race (D-033) is wide open right now — anyone with the anon key could register first and lock the owner out (remedy: delete the row in the Supabase dashboard and re-register). Becomes Done when the owner registers the device from the app with his PIN |
| R-117 | Missing | NOT built: handover wipe runs only on the owner's separate explicit order, and no order has been given. Correctly not executed; nothing is ready for handover day either. Recorded as a known limitation, not dropped |
| R-132 | Missing | QA rule (process): full real-device QA is still pending — no device on the build machine. 715 widget/unit tests are not "real execution" |
| R-136 | Done | Magic-byte check before upload (JPEG/PNG/WebP) + Persian error |
| R-143 | Done | Standing rule, followed in every phase: fixes land in code, never as manual server edits |

## Sections 1–5 (new Flutter IDs) — V3 notes

- New R-282 (this audit) and R-283 (Assets "new" marks fix): Done, see above.
- New R-253: corrected Superseded → Done (D-065) — only the peek
  clause was superseded by R-274; the carousel is built (PageView,
  viewportFraction 1.0, dots + tappable counter, RTL swipe).
- New R-021 (permission gate), R-011 (SMS channel) and R-027
  (in-place upgrade): unchanged — R-021 Done (fail-closed); R-011 and
  R-027 still In progress, built, proven only when the owner confirms
  on a real phone/PC (install over the previous version, SMS reading).
- New R-244 (live notification + rate card): Done; the notification
  count is verified exact in this audit (see "Count verification").
- New R-267..R-281: Done, unchanged since they landed (wipe registers
  first, connection diagnostics, legacy person outbox drop, Persian
  titles, TGJU retry + notification rates, carousel indicator,
  Obligations redesign, screenshot fixes R-274..R-281).
- `test/probe_test.dart` (deleted earlier by accident) is still gone
  and nothing references it (grep-proved). No chevron anywhere in
  `lib/` (grep-proved; only comments mention the ban).

## Docs vs code — stale spots found and fixed

| Spot | Was | Fix in this audit |
|---|---|---|
| `STATUS.md` "In one line" | Still said "Released: v1.0.0 is published" and quoted V2's pre-decision counts (133/11/2/1/1) and 550/550 tests | Rewritten: latest release v1.3.1, V3 counts 139/6/2/0/1, current test count |
| `STATUS.md` "Known problems" | First row still said "v1.1.0 is BLOCKED — no release built, no tag created" | Removed: v1.1.0, v1.2.0, v1.3.0 and v1.3.1 were all published since. The remaining Partial/Missing rows are listed with their owner-only blockers instead |
| `STATUS.md` "Waiting on the owner" | Still listed R-212(b), R-085, R-000, R-049, R-053, R-242 as open questions although D-050..D-054 decided them (R-212(b)/R-085 were already marked DECIDED in the list, R-000/R-049/R-053/R-242 were still phrased as questions) | Decided items removed; the list now holds only genuinely open items: R-159/R-160, R-122, R-117, R-132, R-052/R-050, R-172, new R-011/R-027 |
| `STATUS.md` "Current phase" | "The 12 pre-existing blocking items stay open" | Corrected to the V3 open list (6 Partial + 2 Missing, all owner-only) |
| `STATUS.md` "How to run / test" | Quoted 201 info / 702 tests | Updated to the V3 run (112 info, current test count) |
| R-253 peek clause | `REQUIREMENTS.md` marked the whole row Superseded, while `docs/DESIGN_SYSTEM.md` and D-064 recorded the peek supersession correctly | Row corrected to Done (only the peek clause superseded, D-065); D-055/D-064 left as historical records |
| `docs/DESIGN_SYSTEM.md` | Still carried a "People (`lib/pages/people_page.dart`)" before/after row for the deleted page | Row now records the removal by R-260 |
| `STATUS.md` / `REQUIREMENTS.md` (R-265) / `ROADMAP.md` on v1.3.0 | All three described the v1.3.0+11 tag push as if a release followed ("Actions builds the APK + Windows portable") | V3 verified live via the GitHub API: the workflow run for tag v1.3.0+11 FAILED (2026-12-10T20:53:41Z) and NO release exists for that tag (404) — the tag form breaks the workflow version gate (pubspec name "1.3.0" ≠ tag "1.3.0+11"). The redesign reached the owner via v1.3.1 (plain tag, run 48659651940 success, published 2026-12-10T22:17:03Z, exactly the two recorded assets). R-265's note and the ROADMAP entry now record this; it is also the empirical proof that v1.4.0 must use the plain tag `v1.4.0` (see "Upgrade continuity") |
| Counts | `REQUIREMENTS.md` section 6 (137 Done + 1 Verified R-000) vs `docs/PARITY_AUDIT_V2.md` (138 Done / 0 Verified) looked contradictory | Reconciled in this document ("Count reconciliation"): same rows, one-row convention difference (R-000). V2 itself is left as written (a dated record) with a header pointer to V3 |
| `ROADMAP.md` | Ended at v1.2.0; no v1.3.0/v1.3.1 releases, no v1.4.0 pipeline | Releases added; v1.4.0 pipeline recorded (steps 1–4, this audit is step 4) |

## Supabase live state (read-only, checked 2026-12-11)

Project Paradise-Flutter (ref `rswkfachflzbpzzhhesg`, eu-central-1):
status **ACTIVE_HEALTHY**, Postgres 17.12. Old Paradise project untouched.

- Tables: 11 public tables, RLS enabled on all, **0 policies** (closed
  by design — the only write path is the Edge Functions):
  bank_accounts, deals, device_auth, journal_entries, obligations,
  personal_assets, phase5_trash, properties, share_links,
  sync_outbox, transactions. `public.people` is gone (the drop from
  migration `20261211000001_drop_people.sql` is confirmed live; the
  migration-tracker table is not visible through the read-only query
  path used here, so the tracker row itself could not be confirmed —
  the table's absence is the verification).
- Row counts: **0 rows in every table**, including `device_auth`
  (still no registered device — R-050/R-052 stay Partial).
- Edge Functions (8, all ACTIVE, versions exactly as expected):
  sync-ingest v6, sync-pull v3, wipe-data v2, photo-upload v2,
  photo-url v2, share-links v2, pin-register v1, public-share v1.
  `verify_jwt: true` on all except public-share (public by design).
- Storage: one private bucket `property-photos` (public: false).
- No anomaly. The one known orphan remains: a single 1×1 test PNG in
  the private `property-photos` bucket from the Phase 6 live
  verification (unreferenced, harmless).

## Secrets + public repo

Full secret scan of the tracked tree (2026-12-11): no `.env` file
tracked, no keystore / `.jks` / `.pem` / `.key` tracked, no JWT, no
Supabase anon/service key, no GitHub token, no private key, no
password assignment in any tracked file. The high-entropy matches are
all Persian prose in docs and a git hash in `docs/PERSIAN_RTL.md` —
no secret. `.env.example` holds fake values only
(`https://example.supabase.co`, `example-anon-key`). `.gitignore`
covers `.env`, `*.pem`, `*.key`, `*.keystore`, `*.jks`,
`key.properties`. The app loads the real URL/key only from the local
`.env` or `--dart-define` (CI secrets). **Clean — safe to push.**

## Upgrade continuity for v1.4.0

- Package name: `com.paradise.paradise` unchanged
  (`android/app/build.gradle.kts`: namespace + applicationId).
- Pubspec: `1.3.1+12` (versionCode 12, last release v1.3.1). The
  release step must bump to `1.4.0+13`.
- Version gates (`.github/workflows/release.yml`, read in full):
  the Windows job compares the pubspec NAME part against the tag
  minus `v`; the Android job compares the full version the same way
  AND requires versionCode greater than the previous tag's (v1.3.1
  had 12). **The next tag must be the PLAIN tag `v1.4.0`**
  (no `+13` in the tag) with pubspec `1.4.0+13`. This is proven
  empirically, not just by reading the workflow: the v1.3.0 test
  release used the tag `v1.3.0+11`, its workflow run FAILED, and no
  release was ever published for that tag — while v1.3.1 with the
  plain tag `v1.3.1` published fine (run 48659651940, success).
- Signing: the workflow restores the keystore from the
  `ANDROID_KEYSTORE_BASE64` secret and reads the three password/alias
  secrets; the six secret names (`SUPABASE_URL`,
  `SUPABASE_ANON_KEY`, `ANDROID_KEYSTORE_BASE64`,
  `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
  `ANDROID_KEY_PASSWORD`) exist in the workflow. Their values cannot
  be verified from this VM — the GitHub helper has no secrets-listing
  operation — and were last verified by name on 2026-12-10. The
  same key has signed every release since v0.1.0; it must never be
  rotated (D-014).
- Local schema: `lib/storage/local_schema.dart` v2 migrates forward
  and never deletes anything; a newer-than-build version is refused
  rather than guessed at. The legacy `phase5_people` key is never
  read on startup (only the wipe deletes it), so old person data sits
  inert on upgrade and cannot crash.
- Windows: user data lives outside the app folder
  (`lib/storage/paradise_paths.dart` →
  `getApplicationSupportDirectory()`, under `%APPDATA%\Paradise`),
  so unpacking the portable zip over the old folder never wipes it.
- **Verdict: upgrade continuity holds for v1.4.0.** The one thing
  this VM cannot prove is the Android build itself (no Android SDK);
  the Actions Android job is the compile check, as for every release
  since v0.1.0.

## Code health

- `flutter analyze --no-fatal-infos` (Flutter 3.50.2, this VM):
  **0 errors, 0 warnings, 112 infos** — all 112 are
  `deprecated_member_use` (the Flutter 3.50 SDK deprecation baseline:
  `package:flutter/material.dart` deprecated in favour of
  `material_ui`; 72 in `lib/`, 40 in `test/`). No unused imports, no
  other info kinds. The baseline grew from 105 to 112 because the new
  test files import `material.dart` the same way; migrating to the
  replacement package broke analysis when tried before (R-261) and is
  out of scope for this audit.
- `flutter test` (full suite, this VM): **715/715 passed** (714
  baseline on main + 1 new R-283 regression test), exit 0, one clean
  run.
- Dead code from the People removal: none found. `grep` for
  `person`/`people` in `lib/` returns only the intentional leftovers
  listed under "People removal" above; `flutter analyze` reports no
  unused imports; `test/probe_test.dart` is still gone with nothing
  referencing it.

## What the fix agents changed (all on main, no release tagged)

| Change | Files | Tests |
|---|---|---|
| Assets "new" marks read the resolved pending set (R-283) | `lib/pages/assets_page.dart` | `test/service_notification_prune_test.dart` (+1) |
| R-253 status corrected Superseded → Done (D-065) | `REQUIREMENTS.md` | — |
| R-212 → Done, (d) verified (D-065) | `REQUIREMENTS.md` | — |
| R-001/R-015 notes narrowed by R-260 | `REQUIREMENTS.md` | — |
| New rows R-282 (this audit), R-283 (marks fix) | `REQUIREMENTS.md` | — |
| D-065 (V3 audit decisions) | `DECISIONS.md` | — |
| DESIGN_SYSTEM.md stale People row | `docs/DESIGN_SYSTEM.md` | — |
| STATUS.md stale release/blocker/waiting sections | `STATUS.md` | — |
| ROADMAP.md v1.3.x releases + v1.4.0 pipeline | `ROADMAP.md` | — |
| V2 header pointer to V3 | `docs/PARITY_AUDIT_V2.md` | — |

## Release decision: v1.4.0

The owner's rule for this pipeline: fix everything, screenshot every
section, deep-audit the whole project, fix problems, then release the
new version (v1.4.0) — this explicitly authorizes that one release.
This audit (step 4) found no code problem that blocks it: the one
code fix (R-283) is in, the count is verified exact, the docs are
reconciled, the live Supabase state is clean, the secret scan is
clean, and upgrade continuity holds.

What remains is owner-only, as in V2 — none of it is buildable from
this VM:

1. **R-159 / R-160** — HEIC/AVIF → JPEG conversion on device: not
   built, needs a real Android device + real sample photos to verify.
2. **R-122** — commit hash in the app: needs a workflow change, which
   needs owner approval.
3. **R-117** — handover wipe: only on the owner's separate explicit
   order; no order given.
4. **R-132** — full real-device QA: needs the owner's phone/PC.
5. **R-052 / R-050** — no device registered yet (`device_auth` has 0
   rows); sync cannot work until the owner registers from the app
   with his PIN. The first-registration race (D-033) is open until
   then.
6. **R-172** — 10 reference screenshots not re-checked: owner
   decision whether to re-check.
7. **R-011 / R-027 (new)** — SMS reading and install-over on a real
   device: owner confirmation needed.
8. **R-212(d)** — closed by this audit (see the row above).

**No release was built and no tag was created in this audit** — the
release step does that, with the plain tag `v1.4.0` and pubspec
`1.4.0+13` (see "Upgrade continuity").

## Known limitations carried forward (honest list)

1. **No real-device verification.** SMS channel (new R-011),
   background Flutter engine, dark theme rendering, in-place upgrade
   (new R-027) are built and CI-verified only.
2. **First-registration race (D-033).** Open while `device_auth` has
   0 rows (see R-052 above).
3. **HEIC/AVIF conversion (old R-159/R-160).** Rejected with a
   Persian error, not converted.
4. **Handover wipe (old R-117).** Not built — owner order only.
5. **Real-device QA (old R-132).** Pending.
6. **Commit hash in the app (old R-122).** Version shown, not the git
   commit.
7. **One orphaned 1×1 test PNG** in the private `property-photos`
   bucket from Phase 6 verification (unreferenced, harmless).
8. **Notification-count limits:** the pending-reason enqueue cap is
   100 (past 100 genuinely new transactions the oldest drop off the
   banner); the install moment is recorded at first launch after gate
   + PIN, so SMS between APK install and first launch count as
   historical by R-248's own rule.
9. **The stored install moment on the owner's phone** could not be
   read from this VM — the count's correctness on his device rests on
   that stored value (see "Count verification").
