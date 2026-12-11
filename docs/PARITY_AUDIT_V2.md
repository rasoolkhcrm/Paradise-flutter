# Parity audit V2 — old Paradise requirements in Flutter (re-audit, 2026-12-10)

> Superseded by [PARITY_AUDIT_V3.md](PARITY_AUDIT_V3.md) (deep audit,
> 2026-12-11): 139 Done / 6 In progress / 2 Planned / 0 Verified / 1
> Superseded. This document is kept as the dated record of the
> 2026-12-10 re-audit.

Date: 2026-12-10. Auditor: PØKI (re-audit coordinator). Method: every
carried-over old R- row in `REQUIREMENTS.md` section 6 (148 rows) was
re-verified against the REAL Flutter code in `lib/`, `android/`,
`windows/`, `supabase/` and `test/` — greps and reads, not memory and
not the Phase 7 audit's claims. Five auditor agents split the rows,
then four fix agents fixed the gaps they found; this document is the
coordinator's synthesis after the fixes landed on `main`.

A row is **Done** only when the code proves it; **Partial** when the
feature exists but a named part is missing (shown as `In progress` in
`REQUIREMENTS.md`, which has no Partial status); **Missing** when
nothing is built (shown as `Planned`).

## Counts

| | Phase 7 audit (v1.0.0) | V2 re-audit (after fixes) |
|---|---|---|
| Done | 125 | 138 |
| In progress (Partial) | 16 | 7 |
| Planned (Missing) | 5 | 2 |
| Verified | 1 | 0 |
| Superseded | 1 | 1 |
| **Total** | **148** | **148** |

Net change: 14 rows fixed to Done (11 Partial → Done, 3 Missing →
Done), 6 rows downgraded from Done to Partial because the re-audit
proved the Phase 7 claim wrong or incomplete. Net: +8 Done, −5
Partial, −3 Missing.

Owner decisions 2026-12-10 (D-050, D-051, D-052) closed three more rows after the V2 fixes: R-049, R-000 and R-053 are now Done, so the V2 counts become 136 Done / 9 In progress / 2 Planned / 0 Verified / 1 Superseded (total still 148).

Owner decisions 2026-12-10 (D-053, D-054) and the safe-zone build closed two more rows: R-085 is now Done and R-242 is now Done (see the rows above), so the counts become **138 Done / 7 In progress / 2 Planned / 0 Verified / 1 Superseded** (total still 148). R-212 stays Partial: only sub-item (b) is decided/done, sub-item (d) (reminders card redesign) is still not verified.

## Two Phase 7 claims the re-audit proved wrong (now fixed)

1. **R-073** — Phase 7 said a failed refresh keeps the previous price
   and time. Wrong: `_refreshPrices` in `lib/pages/assets_page.dart`
   did `setState(() { _prices = prices; ...` so a failed refresh set
   `_prices = null` and wiped the last known price/time; only the
   dashboard preserved it. Fixed in V2: a null refresh now keeps the
   previous `_prices`, and the line shows date **and** time via
   `formatDateTimeMillis` (assets line + rate-card footer).
2. **R-213** — Phase 7 said "AppBar action". Wrong: there was no AppBar
   action in `lib/pages/obligations_page.dart`; the add button was a
   full-width pinned button at the bottom. Fixed in V2: the button now
   sits in the tabs row as a `ParadiseIconButton` creating the current
   tab's kind.

## Audit table

Verdict: Done / Partial / Missing. Evidence is the proving file(s).
"Done by absence" means the requirement is satisfied because the
forbidden surface does not exist in the code.

### 6.1 Goal and scope

| ID | Verdict | Evidence |
|---|---|---|
| R-001 | Done | Whole app built: `lib/pages/` (dashboard, assets, properties, deals, obligations, more), `lib/sms/`, `lib/accounting/` |
| R-024 | Done | Single-owner app, no second-manager code anywhere (D-018) |
| R-025 | Done | `lib/pages/properties_page.dart`, `lib/pages/deals_page.dart`, `supabase/functions/share-links/`, `supabase/functions/public-share/` |
| R-026 | Done | Scope held: 7 phases delivered, no enterprise CRM features added |

### 6.2 Structure and architecture

| ID | Verdict | Evidence |
|---|---|---|
| R-002 | Done | `lib/pages/home_shell.dart` — five tabs |
| R-054 | Done | Phases 1–7 built sequentially; `ROADMAP.md` |
| R-116 | Done | Every phase pushed via the GitHub Contents API; `STATUS.md` records each push |
| R-122 | Partial | App version shown in Settings (`lib/pages/settings_page.dart`, `package_info_plus`); the exact git commit is NOT shown — wiring it needs a workflow change, which needs owner approval (D-044 blocker) |
| R-156 | Done | Docs system exists: README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP, `docs/` |

### 6.3 Appearance and user interface

| ID | Verdict | Evidence |
|---|---|---|
| R-053 | Done | Light + dark themes with verified old-app tokens (`lib/ui/paradise_theme.dart`). Owner decision 2026-12-10 (D-052): English support NOT needed — app is Persian-only; `supportedLocales` in `lib/main.dart` is now `[fa]` (`Locale('en')` removed; `test/screenshots_test.dart` harness updated the same way). No English strings exist anywhere |
| R-070 | Done | Eye toggle + refresh on `ParadiseBankCard` (`lib/ui/widgets/paradise_widgets.dart`); refresh re-scans (`lib/pages/bank_accounts_page.dart`) |
| R-071 | Done | Sheba field on `BankAccount`, shown grouped in fours with copy buttons in `lib/pages/account_history_page.dart` |
| R-072 | Done | `BankAccount.holderName`, editable in the account sheet, synced as `holder_name` (`lib/sync/sync_payloads.dart`, migration `20261210000006`, sync-ingest v5) |
| R-073 | Done | Fixed in V2 (see above): failed refresh keeps previous `_prices`; date + time shown via `formatDateTimeMillis` (`lib/pages/assets_page.dart`, `lib/ui/widgets/paradise_rate_card.dart`) |
| R-074 | Done | One row style for card/account/Sheba in the account details card (`lib/pages/account_history_page.dart`, `_detailRow`) |
| R-129 | Done | Settings regrouped (appearance / Bank SMS / data & security / sync, `lib/pages/settings_page.dart`); dangerous actions two-step; V2 added a "Bank SMS health" section with the existing ledger counters (processed SMS, pending review). No auto-accept setting — obsolete via new R-029 |
| R-158 | Done | Golden palm icon applied to standard: Android legacy + adaptive icon, Windows multi-size `.ico`, `docs/app-icon-512.png`. Visible only after the next owner-approved release |
| R-168 | Done | ONE Settings page, four groups (`lib/pages/settings_page.dart`); profile group not applicable (single manager, no account) |
| R-172 | Partial | This audit IS the inventory (`docs/PARITY_AUDIT.md`, `docs/PARITY_AUDIT_V2.md`): all 148 rows mapped to code. The 10 reference screenshots were not re-checked (they live in the old project, read-only) — owner decision whether to re-check |
| R-173 | Done | Semantic tokens only: `ParadisePalette` (`lib/ui/paradise_theme.dart`) |
| R-181 | Done | Same as R-168: appearance / Bank SMS / data & security / sync groups; Windows autostart group appears on Windows only |
| R-187 | Done | `lib/ui/paradise_format.dart` (`toFaDigits`, `formatToman`); Persian digits throughout |
| R-200 | Done | Phase 5 rebuild delivered the structural redesign (`lib/pages/`, `lib/ui/`) |
| R-201 | Done | `lib/pages/home_shell.dart` — five tabs, Files between Assets and Obligations |
| R-202 | Done | As narrowed by R-204: only the hero and distribution keep the brand gradient (`lib/pages/dashboard_page.dart`) |
| R-205 | Done | No Files row on the Assets page; files live only in the Files tab |
| R-206 | Done | Per-bank brand gradients, 12 pairs (`lib/ui/paradise_theme.dart`, `bankCardGradients`) |
| R-207 | Done | Full palette, light + dark with verified tokens (`lib/ui/paradise_theme.dart`) |
| R-209 | Done | Dark contrast fixed via the verified dark tokens; V2 added FAB clearance (`ParadiseSpacing.fabClearance = 88`, `lib/ui/paradise_theme.dart`) with bottom padding on the Assets and People lists so the last item never hides under the FAB. Per-item real-device check still open (covered by R-132) |
| R-210 | Done | Dastkhat Regular + Bold bundled (OFL) |
| R-212 | Partial | (a) Active tab label highlight: Done. (b) Bank-card swipe direction vs minimal-card rule: DONE by owner decision 2026-12-10 (D-053) — RTL swipe wins over R-175: `reverse` removed from the bank pager (`lib/pages/bank_accounts_page.dart`), widget test `test/bank_cards_rtl_swipe_test.dart` (3 tests) proves RTL order + drag direction; cards stay minimal. (c) Rate card on the Assets page too: Done in V2 (`lib/pages/assets_page.dart`, same `ParadiseRateCard`). (d) Reminders card redesign: not verified. (e) Deleted-files standalone entry: Done in V2 (trash icon button on the Files page opens `TrashPage`). (f) Pages open scrolled to top: Done in V2 (`scrollToTopSignal` in `lib/pages/home_shell.dart`, per-page `ScrollController`). (g) Settings reorganisation: judgement call, done as R-168/R-181. (h) PWA icon: N/A in Flutter |
| R-213 | Done | Fixed in V2 (see above): add button now in the tabs row (`lib/pages/obligations_page.dart`) |
| R-242 | Done | Central safe-zone contract built 2026-12-10 (`lib/ui/paradise_safe_zone.dart`: `ParadiseSafeZone.pageInsets` / `safeRect` / `bottomNavRect`, `ParadiseSafePage`, `ParadiseSafeBottomBar`; documented in `docs/DESIGN_SYSTEM.md` "Safe zone") + automated geometry scan `test/safe_zone_scan_test.dart` (permission gate, PIN lock, home shell's five tabs, bank accounts, settings; 360x800 + 412x915, light theme, RTL fa, 24 dp status bar + 20 dp gesture bar; fails if any tappable centre leaves the safe area, is covered by the bottom nav, or any RenderFlex overflows). Scan passes on the current UI; negative control proved it catches the bug class (dashboard bell under a 60 dp status bar with the old fixed 16 dp padding). Migrated: gate + PIN lock, properties/deals/accounting bottom bars, list paddings in dashboard, bank accounts, assets, more, settings, properties. Still ad-hoc: bottom nav itself, bottom sheets, map picker. |

### 6.4 Dashboard and assets

| ID | Verdict | Evidence |
|---|---|---|
| R-004 | Done | `lib/phase5/phase5_models.dart` (`PersonalAsset`); V2 added a purchase-date picker in the asset editor (`lib/pages/assets_page.dart`) — before V2 `purchaseAtMillis` was always "now" |
| R-005 | Done | Append-only price history: `lib/phase5/price_history.dart` (capped at 30, newest first), shown on the Assets page; `test/cleanup_price_history_test.dart` |
| R-030 | Done | V2: dashboard total is now bank + personal assets + property-file values (`_totalWealthRial`, `lib/pages/dashboard_page.dart`); gold/coin/dollar/cash shown as separate per-kind lines, not one total line; property files shown as their own row (active files only) |
| R-035 | Done | V2 added the description field to the asset editor (`lib/pages/assets_page.dart`, `descriptionController`, `maxLines: 3`); shown as a subtitle on the asset card when non-empty. The model already had the field |
| R-036 | Done | `lib/phase5/tgju_prices.dart` (TGJU source + time shown); V2 shows the time (not only the date) via `formatDateTimeMillis` |
| R-064 | Done | Asset delete needs a reason (`lib/pages/assets_page.dart`) |
| R-065 | Done | Coin/dollar asset kinds with quantity + per-unit price |
| R-066 | Done | Quantity-change reason required |
| R-067 | Done | Live TGJU quotes with purchase-price fallback |
| R-119 | Done | V2 added the property-kind field for personal real-estate assets (`PersonalAsset.propertyKind`, `lib/phase5/phase5_models.dart`; dropdown in `lib/pages/assets_page.dart` when kind is 'other'). Estimated sale price already existed |
| R-167 | Done | My reminders card on the dashboard; V2 counts due reminders in the bell badge (`dueBadgeCount`, `lib/notifications/due_alerts.dart`) — before V2 the bell counted obligations only |
| R-174 | Done | V2 swapped the dashboard order: needs-action now comes BEFORE quick actions (`lib/pages/dashboard_page.dart`), as the old brief ordered it |
| R-175 | Done | Fixed in V2: bank cards now show a "last update" line (`_lastUpdateMillis`, `lib/ui/widgets/paradise_card.dart`, also under each balance on the dashboard). Cards show bank/name/balance; numbers live in the detail (masked on card) |
| R-184 | Done | Fixed in V2: the needs-action row "transactions waiting for a reason" opens the Bank SMS review page on the correct view (`initialTab` param on `BankSmsPage`, `lib/pages/bank_sms_page.dart`; dashboard link in `lib/pages/dashboard_page.dart`) — the same deep link the notification uses (R-244) |
| R-196 | Done | V2: hero chips are now "income this month" / "expense this month" from `cashFlowReport` over the journal for the current Jalali month (transfers excluded, `lib/pages/dashboard_page.dart`). The old "banks / personal assets" chips are gone |
| R-203 | Done | No trend chart anywhere (Done by absence) |
| R-204 | Done | Only hero + distribution keep the gradient |
| R-238 | Done | Quantity reason only when the quantity changed |

### 6.5 Properties

| ID | Verdict | Evidence |
|---|---|---|
| R-012 | Done | Photos in the private `property-photos` bucket (`supabase/functions/photo-upload/`, D-030) |
| R-037 | Done | `PropertyFile` and `PersonalAsset` are separate models by construction |
| R-039 | Done | Per-type form, all fields optional (`lib/pages/properties_page.dart`) |
| R-040 | Done | Photo upload + offline queue, verified live in Phase 6 |
| R-041 | Done | Tap-on-map picker (`lib/pages/map_picker_page.dart`, OpenStreetMap, Sarein default) fills lat/lng; manual fields stay as the offline fallback (D-024 partly superseded) |
| R-080 | Done | Files list shows every file, no status views |
| R-081 | Done | Sale/rent toggle + search on top |
| R-082 | Done | Per-type physical questions only |
| R-083 | Done | Two-way per-metre/total pricing |
| R-085 | Done | Ardabil/Sarein defaults, single address field, coordinates only by map tap. Owner decision 2026-12-10 (D-054): manual lat/lng text inputs REMOVED (`lib/pages/properties_page.dart` — controllers, fields and hint gone; model lat/lng kept, filled only from the map). Offline, the form and the map picker ask the owner to go online and retry (`lib/pages/map_picker_page.dart`, `lib/sync/online_check.dart`); no manual coordinate input anywhere (grep-proved). Test: `test/map_location_offline_test.dart` (6 tests) |
| R-086 | Done | Random 6-digit code, no code field |
| R-087 | Done | Offline file creation queues file + staged photos |
| R-089 | Done | Endless list, no pagination |
| R-091 | Done | Fixed in V2: land kind / apartment scope labels now shown in the card subtitle (`lib/pages/properties_page.dart`, `_landKindLabels`, `_apartmentScopeLabels`) |
| R-092 | Done | Owner section (name + phone), never in preview/share |
| R-093 | Done | Preview-first detail, admin surface only in edit mode |
| R-094 | Done | Disowned internal sections removed |
| R-095 | Done | Section order: basic, physical, financial, address/map, images, owner, internal, description last |
| R-096 | Done | Sale/rent tabs under the header; the "no All" clause was superseded by R-176 (owner restored همه) |
| R-131 | Done | Fixed in V2: per-kind icons with their own colour and soft background (`_kindIcon`, `lib/pages/properties_page.dart`); a photo still wins over the icon when one exists |
| R-159 | Partial | Magic-byte validation + Persian error built (`lib/phase5/phase5_models.dart`, `isSupportedImageBytes`); HEIC/AVIF → JPEG conversion on device NOT built. Verified infeasible on this machine: pure-Dart `image` decodes neither HEIC nor AVIF; native plugins depend on device codecs (HEIC Android 9+, AVIF 12/14+) and there is no Android SDK, adb or emulator here to run or verify a decode. Needs a real Android device (API 28+ for HEIC, 31+ for AVIF) + a real HEIC/AVIF sample; first plugin to try is `platform_image_converter` |
| R-160 | Partial | Downgraded in V2: non-image picks show a Persian error instead of failing silently, but there is NO on-device decode fallback — the old text requires falling back to decoding the image itself. Same blocker as R-159 |
| R-162 | Done | Full-screen photo viewer with previous/next |
| R-176 | Done | Fixed in V2: type + status filter chips wired to `filterProperties` (`lib/phase5/phase5_models.dart`, `lib/pages/properties_page.dart`) and a "shared" badge on cards with an active share link (best-effort, offline = no badge, never errors) |

### 6.6 Deals, obligations and reports

| ID | Verdict | Evidence |
|---|---|---|
| R-042 | Done | Fixed in V2: the deal form now has a date field (date picker, defaults to today or the draft date, stored as `createdAtMillis` at midnight, `lib/pages/deals_page.dart`). Before V2 the date was always "now" |
| R-043 | Done | Fixed in V2: the reason sheet can link a commission to an EXISTING deal (`linkExistingDeal`, `lib/pages/reason_sheet.dart`); forward flow (SMS → draft deal) already existed |
| R-044 | Done | Deals without transactions supported; multiple receipts per deal |
| R-045 | Done | Fixed in V2: age-based photo retention policy built (`findAgedDealPhotoPaths`, `lib/storage/photo_cleanup.dart`; retention setting `photo_retention_days`, default 0 = off, 30/90/180/365 days, `lib/pages/photo_cleanup_page.dart`). Only photos of properties whose deal completed more than `retentionDays` ago are offered, with two-step confirm; deleting removes only the photo file and its reference — never property data, price, profit or deal history |
| R-097 | Done | Simple deal book (`lib/pages/deals_page.dart`) |
| R-098 | Done | Commission donut on deal cards |
| R-099 | Done | Receipts + cheques/installments for remaining commission |
| R-100 | Done | Complete archives the file, cancel returns it |
| R-102 | Done | Fixed in V2: reverse flow built — the deal form picks an unlinked accepted commission transaction from the ledger (`unlinkedCommissionTransactions`, `lib/accounting/ledger_store.dart`; "pick commission transaction from ledger" button, `lib/pages/deals_page.dart`). The picked amount fills the total commission (editable); over-total is rejected |
| R-103 | Done | Fixed in V2: draft deals created from SMS now have an "edit draft" button opening the deal form with the existing deal; previous receipts are kept, "received so far" is shown, and the total commission cannot go below the amount already received (`lib/pages/deals_page.dart`) |
| R-104 | Done | Due bell + once-a-day notifications (D-032) |
| R-105 | Done | Cheques / Installments / Debts under Deals → one Obligations page |
| R-128 | Done | Fixed in V2: the reason sheet can create a NEW installment plan (`_createObligationPlan`, `lib/pages/reason_sheet.dart`); if no open obligation exists it goes straight to creating a plan instead of erroring |
| R-152 | Done | Fixed in V2: the create-obligation dialog now has per-kind fields — cheque number + bank for cheques, installment count for installments (`Obligation.chequeNumber/bankName/installmentCount`, `lib/phase5/phase5_models.dart`); shown on the obligation card |
| R-153 | Done | Debts first-class with partial/full settlement + live remaining |
| R-154 | Done | Bell integration (D-032) + SMS classification link targets (`lib/pages/reason_sheet.dart`, `LedgerDocument.dealId`/`dueId`) |
| R-165 | Done | Fixed in V2: the obligations overview now shows the monthly total (`monthlyObligationsRemaining`, `lib/phase5/phase5_models.dart`, shown as "remaining this month", `lib/pages/obligations_page.dart`) |
| R-169 | Done | Complete deal action |
| R-170 | Done | Fixed in V2: cash-flow report now has a per-bank-account card (`cashFlowReportByAccount`, `lib/phase5/phase5_models.dart`, `lib/pages/accounting_page.dart`; own-transfers excluded, totals reconcile with the overall report) and a "custom range" period with from/to pickers (both days inclusive). Before V2 cash flow was totals only and "custom month" was only a month stepper |
| R-177 | Done | Fixed in V2: deal cards now show the date (`lib/pages/deals_page.dart`). Kind + status filters + sort already existed |
| R-178 | Done | Fixed in V2: due-range filter (today / this week / this Jalali month / custom / all, `dueRangeBounds` + `filterObligationsByDueRange`, `lib/phase5/phase5_models.dart`), "settled" count chip in the summary, and settlement history (`SettlementRecord`, recorded by `settle()`, shown on the obligation card with Jalali date + amount). Before V2 `settle` only incremented `paidRial` — no history existed |
| R-180 | Done | Excel export inside each report (`lib/pages/accounting_page.dart`) |

### 6.7 Money

| ID | Verdict | Evidence |
|---|---|---|
| R-006 | Done | TGJU prices stored verbatim with source + time (`lib/phase5/tgju_prices.dart`); history records them verbatim (`lib/phase5/price_history.dart`) |
| R-010 | Done | Fixed in V2: own-transfer documents are now excluded from the Bank SMS page day sums and from the dashboard latest in/out (`lib/pages/bank_sms_page.dart`, `lib/pages/dashboard_page.dart`). Phase 7 claimed the flag excluded transfers from totals, but the two places the owner actually sees sums had no filter. The misleading comment in `ledger_store.dart` was corrected too |
| R-020 | Done | Rial amounts verbatim from parsers; Toman only for display/entry |
| R-031 | Done | Multiple accounts + opening balance (`LedgerStore.createAccountFromSender`); holder name added (`BankAccount.holderName`) |
| R-048 | Done | Integer Rial storage, one Toman conversion (truncation) |
| R-068 | Done | Account edit sheet: holder name, bank name, card, account, Sheba (`lib/pages/account_history_page.dart`) |
| R-069 | Done | No deposit/withdraw/transfer/confirm-balance surfaces (Done by absence — verified by grep) |
| R-182 | Done | Cash assets count in totals |

### 6.8 Bank SMS

| ID | Verdict | Evidence |
|---|---|---|
| R-032 | Done | Opening balance from the newest balance SMS (new R-029) |
| R-034 | Done | Pending-reason banner + reason sheet ask for every transaction's reason |
| R-051 | Done | Detection, amount, kind, date, balance, dedupe (new R-002) |
| R-075 | Done | Automatic bank discovery (new R-002) |
| R-076 | Done | Parent mapping: Blu→Saman, Vipad→Pasargad, Bankino→Middle East (`lib/ui/paradise_theme.dart`, `parentBankName`) |
| R-078 | Done | No manual mapping step; mapping is automatic on account creation |
| R-079 | Done | Numbers trusted only from parsed transaction SMS |
| R-090 | Done | Fixed in V2: bank-level fallback in `findAccountForSms` (`_findSingleAccountForBank`, `lib/accounting/ledger_store.dart`) — unknown sender + exactly one account of the detected bank → that account; several accounts → no guess (`null`). The fallback creates no account, so it cannot create duplicates. Tests: `test/ledger_bank_fallback_test.dart` (5 tests) |
| R-101 | Done | Fixed in V2: the reason picker is now a direction-aware LIST (`lib/pages/reason_sheet.dart`) — deposit presets (property sale, deal commission, rent received, debt repayment, installment received) differ from withdrawal presets (daily shopping, rent paid, installment paid, cheque paid, bills & services, debt paid); free text only via the "Other" preset. Tests: `test/reason_sheet_test.dart` (6 tests) |
| R-110 | Done | Opening balance read from the SMS |
| R-111 | Done | Applied by the app itself, no manual step |
| R-112 | Done | Balance from the inbox, newest first (R-144 reconcile) |
| R-113 | Done | No manual New Account button (Done by absence) |
| R-123 | Done | Fixed in V2: durable SMS checkpoint + paged sweep (`lib/sms/sms_checkpoint.dart` in SharedPreferences; `lib/sms/sms_sweep.dart`, 500-message pages via `beforeDateMillis` down to the checkpoint or the end of the inbox). Both paths — bank accounts page and background service — use the sweep. Messages beyond the newest 500 are now seen. Tests: `test/sms_sweep_test.dart` (6 tests). Caveat: the Kotlin side (`ParadiseSmsChannel.kt`, `DATE <= ?` paging) is written carefully but NOT compiled — no Android SDK on this machine; it must compile once before an Android build |
| R-126 | Done | Fixed in V2: same fix as R-101 — a clear direction-aware list, free text only as "Other" |
| R-127 | Done | Every matched SMS posts at ingest (`LedgerStore.applyBankSms`) |
| R-137 | Done | Sepah + Blu parsers from real samples |
| R-146 | Done | Posts at ingest with or without a reference number (parsers never require one) |
| R-147 | Done | Hint-less SMS matches the single mapping (`LedgerStore.findAccountForSms`: no clue + one account → match) — same fix as R-090, re-verified in V2 |
| R-149 | Superseded | Superseded by old R-166: the review moved to its own page |
| R-166 | Done | Own Bank SMS page (`lib/pages/bank_sms_page.dart`), reached from Assets and Bank Accounts |
| R-179 | Done | Three views (needs review / recorded / rejected) + fast actions (reason, link, reject) on the Bank SMS page |
| R-186 | Done | Grouped by Jalali day with per-day in/out sums; each row a card (`lib/pages/bank_sms_page.dart`) |
| R-189 | Done | On-device classification (new R-002) |
| R-195 | Done | Duplicate guard: `createAccountFromSender` returns the existing account for the same bank+clue |
| R-228 | Done | Parser hardening from 15 real SMS (new R-002) |

### 6.10 Auth and PIN

| ID | Verdict | Evidence |
|---|---|---|
| R-211 | Done | PIN-only auth; no email/password anywhere (Done by absence + `lib/auth/`) |

### 6.11 Sync and offline

| ID | Verdict | Evidence |
|---|---|---|
| R-050 | Partial | Code is complete (offline-first, new R-019) but there is no real-device proof and no device is registered yet — protected sync calls currently return "device is not registered" (401). Becomes Done when the owner registers from the app with his PIN and sync is seen working on his phone |
| R-148 | Done | V2: the bell badge now refreshes when the app returns to the foreground (`WidgetsBindingObserver`, `didChangeAppLifecycleState` → `resumed`, `lib/pages/home_shell.dart`). Before V2 the badge refreshed only on dashboard load. Test: `test/home_shell_resume_badge_test.dart` |

### 6.12 Sharing

| ID | Verdict | Evidence |
|---|---|---|
| R-046 | Done | Public sharing (D-031), verified live in Phase 6 |
| R-120 | Done | Preview allowlist (hero photo, price anchor, spec tiles) |
| R-218 | Done | Fixed in V2: the app label is now exactly "Paradise" in all three places — `android/app/src/main/AndroidManifest.xml:18` (`android:label="Paradise"`), `windows/runner/main.cpp:30` (`window.Create(L"Paradise", ...)`), `windows/runner/Runner.rc:98` (`ProductName`, "Paradise"). "Paradise SMS" as a separate app is N/A in Flutter (single app) |

### 6.13 Backup, security and general rules

| ID | Verdict | Evidence |
|---|---|---|
| R-000 | Done | Owner decision 2026-12-10 (D-051): hardcoded Persian strings ACCEPTED — the app is Persian-only, so a locale-file refactor has no benefit and only adds risk; no `locales/fa.json`, no refactor. The TODO in `lib/permissions/permission_gate.dart` is closed with a comment recording the decision, and the stale reference in `lib/notifications/paradise_notifications.dart` is updated the same way. (Audit verdict was Partial; the row is closed by owner decision. The status in `REQUIREMENTS.md` stays Verified because only the owner changes it.) |
| R-013 | Done | Cleanup tool: dry-run preview, two-step confirm, on-demand (`lib/pages/photo_cleanup_page.dart`, `lib/storage/photo_cleanup.dart`, `test/cleanup_price_history_test.dart`) |
| R-014 | Done | Only orphaned files are offered; referenced photos are never deletable by the tool |
| R-016 | Done | No raw SMS on the server: sync payloads carry structured fields only (`lib/sync/sync_payloads.dart`); verified live — sync-ingest has no raw-body field |
| R-047 | Done | V2: trash purge now also runs at app start (`purgeExpiredTrashAtStartup`, `lib/main.dart`, fire-and-forget, never blocks startup; returns 0 on error). Before V2 purge ran only when the trash page was opened. Test: `test/startup_trash_purge_test.dart` |
| R-049 | Done | Owner decision 2026-12-10 (D-050): epoch-millis local storage ACCEPTED — display is always Jalali and server payloads are already ISO-8601 UTC, so no ISO-string migration is needed. No date storage code was touched |
| R-052 | Partial | RLS on all 12 public tables, 0 policies, private `property-photos` bucket, 7 Edge Functions ACTIVE, HMAC device auth on 5 protected functions (300s window, 5-failure/5-min lockout) — all built. BUT live check 2026-12-10: the `device_auth` table has 0 rows, so no device is registered and all protected sync calls currently get "device is not registered" (401); the first-registration race (D-033) is wide open right now — anyone with the anon key could register first and lock the owner out (remedy: delete the row in the Supabase dashboard and re-register). Becomes Done when the owner registers the device from the app with his PIN |
| R-117 | Missing | NOT built: handover wipe runs only on the owner's separate explicit order, and no order has been given. Correctly not executed; nothing is ready for handover day either. Recorded as a known limitation, not dropped |
| R-132 | Missing | QA rule (process): full real-device QA is still pending — no device on the build machine. 550 widget/unit tests are not "real execution" |
| R-136 | Done | Magic-byte check before upload (JPEG/PNG/WebP) + Persian error |
| R-143 | Done | Standing rule, followed in every phase: fixes land in code, never as manual server edits |

## Sections 1–5 (new Flutter IDs) — V2 notes

- New R-021 (permission gate): the gate had a **fail-open bug** — a
  10-second timeout or a single check error assumed all permissions
  granted (`catch (_) → true`). Fixed in V2: timeout/error keeps the
  gate BLOCKED with a "check did not complete, try again" card and a
  retry button (`lib/permissions/permission_gate.dart`, `_checkFailed`).
  Tests: `test/permission_gate_fail_closed_test.dart` (5 tests).
- New R-011 (SMS channel) and new R-027 (in-place upgrade): still In
  progress — built, proven only when the owner confirms on a real
  phone/PC (install over the previous version, SMS reading).
- New R-244 (live notification + rate card): Done; V2 fixed the rate
  card footer and assets line to show the time as well as the date.
- New R-243 (UI/UX redesign), R-158 (icon), R-020 (background),
  R-019 (offline-first), R-014 (PIN): unchanged, Done.

## What the fix agents changed (all on main, no release tagged)

| Agent area | Rows fixed | Tests added |
|---|---|---|
| SMS + ledger + money | R-010, R-090, R-147, R-101, R-126, R-123 | `ledger_bank_fallback_test.dart` (5), `reason_sheet_test.dart` (6), `sms_sweep_test.dart` (6) |
| Properties + deals + obligations + reports | R-176, R-178, R-165, R-170, R-102, R-128, R-042, R-043, R-103, R-152, R-091, R-131, R-177, R-045 | `parity_fixes_models_test.dart` (24), `parity_fixes_test.dart` (5) |
| Dashboard + assets + UI | R-073, R-036, R-175, R-184, R-213, R-209, R-004, R-035, R-119, R-167, R-174, R-196, R-212(c/e/f), R-030, R-244 (time) | `parity_reaudit_test.dart` (19) |
| Sync + auth + gate | R-021 (fail-closed), R-047, R-148, R-218, R-129 | `permission_gate_fail_closed_test.dart` (5), `startup_trash_purge_test.dart` (2), `home_shell_resume_badge_test.dart` (1), `settings_sms_health_test.dart` (1) |

Final verification (coordinator, 2026-12-10, own run after all four
fix agents finished): `flutter analyze --no-fatal-infos` 0 errors, 0
warnings (162 info, all pre-existing deprecations); `flutter test`
**550/550 passed** (exit 0). Note: the first attempt at this run was
interrupted by a runtime restart with an empty log, so it was re-run
from scratch; the 550/550 result is from the clean re-run
(`/tmp/parity_v2_test.log`).

## Release decision: v1.1.0 is BLOCKED

The owner's rule for this task: release v1.1.0 ONLY when the re-audit
shows zero remaining problems (no Missing, no Partial). V2 showed
**11 Partial + 2 Missing** at the time of the audit (7 Partial + 2 Missing
after the owner's decisions on R-000, R-049, R-053, R-085 and R-242,
D-050–D-054), so
**no release was built and no tag was created**. The blocking list for the owner:

1. **R-159 / R-160** — HEIC/AVIF → JPEG conversion on device: not
   built, needs a real Android device + real sample photos to verify.
2. **R-122** — commit hash in the app: needs a workflow change, which
   needs owner approval.
3. **R-117** — handover wipe: only on the owner's separate explicit
   order; no order given.
4. **R-132** — full real-device QA: needs the owner's phone/PC.
5. **R-052 / R-050** — no device registered yet (`device_auth` has 0
   rows); sync cannot work until the owner registers from the app with
   his PIN. The first-registration race (D-033) is open until then.
6. **R-212(b)** — bank-card swipe direction vs the R-175 minimal-card
   rule: DECIDED 2026-12-10 (D-053) — RTL swipe wins; `reverse` removed
   from the bank pager, widget test proves it. Row R-212 stays Partial
   only because sub-item (d) (reminders card redesign) is not verified.
7. **R-085** — manual coordinate fields: DECIDED 2026-12-10 (D-054) —
   manual lat/lng inputs removed; offline, the form and the picker ask
   the owner to go online and retry. Row is Done.
8. **R-000** — Persian strings hardcoded, no `locales/fa.json`: DECIDED
   2026-12-10 (D-051) — hardcoded Persian accepted, no locale refactor.
9. **R-049** — local dates stored as epoch millis, not ISO strings:
   DECIDED 2026-12-10 (D-050) — epoch millis accepted, no migration.
10. **R-053** — no English strings exist: DECIDED 2026-12-10 (D-052) —
    English support not needed, Persian-only; `Locale('en')` removed.
11. **R-172** — 10 reference screenshots not re-checked: owner decision
    whether to re-check.
12. **R-242** — DONE 2026-12-10: central safe-zone contract +
    automated geometry scan built (see the R-242 row above).
13. **R-011 / R-027 (new)** — SMS reading and install-over on a real
    device: owner confirmation needed.
14. **R-123 Kotlin side** — the paging change in
    `ParadiseSmsChannel.kt` is uncompiled (no Android SDK here); it
    must compile once before an Android build.

## Known limitations carried forward (honest list)

1. **No real-device verification.** SMS channel (new R-011), background
   Flutter engine, dark theme rendering, in-place upgrade (new R-027)
   are built and CI-verified only.
2. **First-registration race (D-033).** Open while `device_auth` has 0
   rows (see R-052 above).
3. **HEIC/AVIF conversion (old R-159/R-160).** Rejected with a Persian
   error, not converted.
4. **Handover wipe (old R-117).** Not built — owner order only.
5. **Real-device QA (old R-132).** Pending.
6. **Commit hash in the app (old R-122).** Version shown, not the git
   commit.
7. **One orphaned 1×1 test PNG** in the private `property-photos`
   bucket from Phase 6 verification (unreferenced, harmless).
8. **Goldens drift warning:** the screenshot harness pins "today" but
   badge/needs-action logic uses the real `DateTime.now()` — reminder
   `rem-2` falls due 11 Dec 2026 12:00 and will shift dashboard goldens
   again then. A follow-up should pin the clock in the harness or
   regenerate goldens after that date.
9. **Concurrent-agent note:** four fix agents worked in the same
   workspace at the same time; several pushes hit 409 (stale SHA) and
   were retried, and one agent's `parity_reaudit_test.dart` briefly did
   not compile (missing `phase5Date` / `propertyKind`) before the
   dashboard agent fixed it. Final suite state is verified by the
   coordinator's own run, not by any single agent's report.
