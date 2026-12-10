# Parity audit — old Paradise requirements in Flutter (Phase 7, v1.0.0)

Date: 2026-12-10. Auditor: PØKI (this phase). Method: every carried-over
old R- row in `REQUIREMENTS.md` section 6 (148 rows) was compared
against the real code in `lib/`, `supabase/` and `test/` — greps and
reads, not memory. A row is **Done** only when the code proves it;
**Partial** when the feature exists but a named part is missing
(shown as `In progress` in `REQUIREMENTS.md`, which has no Partial
status); **Missing** when nothing is built (shown as `Planned`).

## Counts

| | Before Phase 7 | After Phase 7 |
|---|---|---|
| Done | 77 | 125 |
| In progress (incl. Partial) | 9 | 16 |
| Planned (incl. Missing) | 61 | 5 |
| Verified | 1 | 1 |
| Superseded | 0 | 1 |
| **Total** | **148** | **148** |

Sections 1–5 (new Flutter IDs) were updated the same way: R-001,
R-003, R-004, R-012, R-013, R-018 and R-021 are Done at v1.0.0.
R-011 stays In progress (SMS channel wired, not verified on a real
device) and R-027 stays In progress (in-place upgrade mechanism
built; proven only when the owner confirms a real install over a
previous version).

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
| R-054 | Done | Phases 1–7 built sequentially; `ROADMAP.md` |
| R-116 | Done | Every phase pushed via the GitHub Contents API; `STATUS.md` records each push |
| R-122 | Partial | App version shown in Settings (`lib/pages/settings_page.dart`, `package_info_plus`); the exact git commit is NOT shown — wiring it needs a workflow change, which needs owner approval |
| R-156 | Done | Docs system exists: README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP, `docs/` |

### 6.2 Structure and architecture

| ID | Verdict | Evidence |
|---|---|---|
| R-002 | Done | `lib/pages/home_shell.dart` — five tabs |
| R-053 | Done | Light + dark themes with verified old-app tokens (`lib/ui/paradise_theme.dart`, `paradiseDarkPalette`); theme choice in Settings (`lib/ui/theme_mode_store.dart`); `test/theme_mode_test.dart` proves the tokens |
| R-070 | Done | Eye toggle + refresh on `ParadiseBankCard` (`lib/ui/widgets/paradise_widgets.dart`); refresh re-scans (`lib/pages/bank_accounts_page.dart`) |
| R-071 | Done | Sheba field on `BankAccount`, shown grouped in fours with copy buttons in `lib/pages/account_history_page.dart` |
| R-072 | Done | `BankAccount.holderName`, editable in the account sheet, synced as `holder_name` (`lib/sync/sync_payloads.dart`, migration `20261210000006`, sync-ingest v5) |
| R-073 | Done | Live-price time beside refresh (`lib/pages/assets_page.dart`: `قیمت‌های زنده: … — <fetched time>`); failed refresh keeps the previous time (`_prices` unchanged on null) |
| R-074 | Done | One row style for card/account/Sheba in the account details card (`lib/pages/account_history_page.dart`, `_detailRow`) |
| R-129 | Done | Settings regrouped (appearance / Bank SMS / data & security / sync, `lib/pages/settings_page.dart`); dangerous actions two-step (photo cleanup confirm dialog, PIN change needs old PIN) |
| R-158 | Missing | Gold palm icon NOT built: default Flutter `ic_launcher.png` is still the icon. The owner-picked artwork file was not carried into this repo — the owner must supply it or pick again |
| R-168 | Done | ONE Settings page, four groups (`lib/pages/settings_page.dart`); profile group not applicable (single manager, no account) |
| R-172 | Partial | This audit IS the inventory (`docs/PARITY_AUDIT.md`): all 148 rows mapped to code. The 10 reference screenshots were not re-checked (they live in the old project, read-only) |
| R-173 | Done | Semantic tokens only: `ParadisePalette` (`lib/ui/paradise_theme.dart`); last hard-coded colors (Settings red/green) replaced with palette colors this phase |
| R-181 | Done | Same as R-168: appearance / Bank SMS / data & security / sync groups; Windows autostart group appears on Windows only |
| R-187 | Done | `lib/ui/paradise_format.dart` (`toFaDigits`, `formatToman`); Persian digits throughout |
| R-200 | Done | Phase 5 rebuild delivered the structural redesign (`lib/pages/`, `lib/ui/`) |
| R-201 | Done | `lib/pages/home_shell.dart` — five tabs, Files between Assets and Obligations |
| R-202 | Done | As narrowed by R-204: only the hero and distribution keep the brand gradient (`lib/pages/dashboard_page.dart`) |
| R-205 | Done | No Files row on the Assets page; files live only in the Files tab |
| R-206 | Done | Per-bank brand gradients, 12 pairs (`lib/ui/paradise_theme.dart`, `bankCardGradients`) |
| R-207 | Done | Full palette, light + dark with verified tokens (`lib/ui/paradise_theme.dart`) |
| R-209 | Partial | Dark contrast fixed via the verified dark tokens; mobile FAB clearance not verified on a real device |
| R-210 | Done | Dastkhat Regular + Bold bundled (OFL) |
| R-212 | Partial | (a) Active tab label highlight exists (`lib/pages/home_shell.dart`); the other 7 items cannot be verified from the carried-over (truncated) text |
| R-213 | Done | Add button in the tabs row: AppBar action on `lib/pages/obligations_page.dart` (creates the current tab's kind) |
| R-242 | Partial | No unreachable button found in the audit; the one below-fold button (Settings PIN change) is reachable — the page scrolls. Not systematically verified on a real device |

### 6.4 Dashboard and assets

| ID | Verdict | Evidence |
|---|---|---|
| R-004 | Done | `lib/phase5/phase5_models.dart` (`PersonalAsset`); `lib/pages/assets_page.dart` |
| R-005 | Done | Append-only price history: `lib/phase5/price_history.dart` (capped at 30, newest first), shown on the Assets page; `test/cleanup_price_history_test.dart` |
| R-030 | Done | `lib/pages/dashboard_page.dart` |
| R-035 | Done | `lib/pages/assets_page.dart` |
| R-036 | Done | `lib/phase5/tgju_prices.dart` (TGJU source + time shown) |
| R-064 | Done | Asset delete needs a reason (`lib/pages/assets_page.dart`) |
| R-065 | Done | Coin/dollar asset kinds with quantity + per-unit price |
| R-066 | Done | Quantity-change reason required |
| R-067 | Done | Live TGJU quotes with purchase-price fallback |
| R-119 | Done | Estimated sale price field on real-estate assets |
| R-167 | Done | My reminders card on the dashboard |
| R-174 | Done | Quick access built this phase: new deal / new file / scan SMS (`lib/pages/dashboard_page.dart`) |
| R-175 | Partial | Cards show bank/name/balance; numbers live in the detail (masked on card). "Last update" is NOT shown on the card |
| R-184 | Partial | Needs-action opens Obligations; the Bank SMS review page is reached from Assets and from Bank Accounts — the needs-action card does not link to it directly |
| R-196 | Done | Dashboard hero (`lib/pages/dashboard_page.dart`) |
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
| R-085 | Done | Ardabil/Sarein defaults, single address field; coordinates by map tap, manual fields kept as offline fallback (deviation from "no manual" recorded in the code comment) |
| R-086 | Done | Random 6-digit code, no code field |
| R-087 | Done | Offline file creation queues file + staged photos |
| R-089 | Done | Endless list, no pagination |
| R-091 | Done | Land kind / apartment scope refinements |
| R-092 | Done | Owner section (name + phone), never in preview/share |
| R-093 | Done | Preview-first detail, admin surface only in edit mode |
| R-094 | Done | Disowned internal sections removed |
| R-095 | Done | Section order: basic, physical, financial, address/map, images, owner, internal, description last |
| R-096 | Done | Sale/rent tabs under the header; the "no All" clause was superseded by R-176 (owner restored همه) |
| R-131 | Done | Per-type icon thumbnails |
| R-159 | Partial | Magic-byte validation + Persian error built (`lib/phase5/phase5_models.dart`, `isSupportedImageBytes`); HEIC/AVIF → JPEG conversion on device NOT built (out of scope for the mobile picker — recorded honestly) |
| R-160 | Done | Non-image picked photos show a Persian error instead of failing silently (`lib/pages/properties_page.dart`, `_pickPhotos`) |
| R-162 | Done | Full-screen photo viewer with previous/next |
| R-176 | Partial | Tabs/search/sort built; type + status filters and share-link status on the card NOT built |

### 6.6 Deals, obligations and reports

| ID | Verdict | Evidence |
|---|---|---|
| R-042 | Done | `lib/pages/deals_page.dart` |
| R-043 | Done | Manual matching via the reason sheet's commission link: `Phase5Store.createDraftDealFromSms`, receipt carries `transactionId` (`lib/phase5/phase5_models.dart`, `test/sms_link_flow_test.dart`) |
| R-044 | Done | Deals without transactions supported; multiple receipts per deal |
| R-045 | Missing | Not applicable in Flutter: deals have no images. Property-photo cleanup is R-013/R-014 (Done). Needs the owner's word to close |
| R-097 | Done | Simple deal book (`lib/pages/deals_page.dart`) |
| R-098 | Done | Commission donut on deal cards |
| R-099 | Done | Receipts + cheques/installments for remaining commission |
| R-100 | Done | Complete archives the file, cancel returns it |
| R-102 | Partial | Forward flow built: SMS commission → draft deal + SMS-sourced receipt (`lib/pages/reason_sheet.dart`). Reverse flow (deal form picks an unlinked commission transaction) NOT built |
| R-103 | Done | Partial commission SMS states the total; remainder schedulable |
| R-104 | Done | Due bell + once-a-day notifications (D-032) |
| R-105 | Done | Cheques / Installments / Debts under Deals → one Obligations page |
| R-128 | Partial | Commission → deal and cheque/installment/debt → obligation links built (`lib/pages/reason_sheet.dart`); creating a NEW plan from the sheet NOT built |
| R-152 | Done | Direct creation on each obligations tab |
| R-153 | Done | Debts first-class with partial/full settlement + live remaining |
| R-154 | Done | Bell integration (D-032) + SMS classification link targets (`lib/pages/reason_sheet.dart`, `LedgerDocument.dealId`/`dueId`) |
| R-165 | Done | One Obligations page, three tabs, shared overview |
| R-169 | Done | Complete deal action |
| R-170 | Done | Three reports over selectable period + Excel export per report (`lib/reports/excel_export.dart`, `lib/pages/accounting_page.dart`, `test/excel_export_test.dart`) |
| R-177 | Done | Kind + status filters + sort on the deals list (`lib/pages/deals_page.dart`) |
| R-178 | Partial | Status/search filters + sort/direction built (`lib/pages/obligations_page.dart`); due-range filter NOT built |
| R-180 | Done | Excel export inside each report (`lib/pages/accounting_page.dart`) |

### 6.7 Money

| ID | Verdict | Evidence |
|---|---|---|
| R-006 | Done | TGJU prices stored verbatim with source + time (`lib/phase5/tgju_prices.dart`); history records them verbatim (`lib/phase5/price_history.dart`) |
| R-010 | Done | Own-transfer flag excludes transfers from totals (`lib/accounting/ledger_store.dart`) |
| R-020 | Done | Rial amounts verbatim from parsers; Toman only for display/entry |
| R-031 | Done | Multiple accounts + opening balance (`LedgerStore.createAccountFromSender`); holder name added this phase (`BankAccount.holderName`) |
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
| R-090 | Partial | Sender-based single match only; true bank-level mapping (no account/card hint at all) for hint-less banks is partial |
| R-101 | Partial | Top-5 reason chips + free-text field exist; the preset list is NOT direction-aware |
| R-110 | Done | Opening balance read from the SMS |
| R-111 | Done | Applied by the app itself, no manual step |
| R-112 | Done | Balance from the inbox, newest first (R-144 reconcile) |
| R-113 | Done | No manual New Account button (Done by absence) |
| R-123 | Partial | Full 500-message re-scan on open; NO durable checkpoint |
| R-126 | Partial | Top-5 chips + free-text field; NOT a direction-aware list (same gap as R-101) |
| R-127 | Done | Every matched SMS posts at ingest (`LedgerStore.applyBankSms`) |
| R-137 | Done | Sepah + Blu parsers from real samples |
| R-146 | Done | Posts at ingest with or without a reference number (parsers never require one) |
| R-147 | Done | Hint-less SMS matches the single mapping (`LedgerStore.findAccountForSms`: no clue + one account → match) |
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
| R-050 | Done | Offline-first covered by new R-019 |
| R-148 | Done | Bell badge updates without navigating (D-032) |

### 6.12 Sharing

| ID | Verdict | Evidence |
|---|---|---|
| R-046 | Done | Public sharing (D-031), verified live in Phase 6 |
| R-120 | Done | Preview allowlist (hero photo, price anchor, spec tiles) |
| R-218 | Missing | Cannot verify: the carried-over text is truncated and the exact names cannot be confirmed from it. Manifest label is `paradise`, app title `Paradise` |

### 6.13 Backup, security and general rules

| ID | Verdict | Evidence |
|---|---|---|
| R-000 | Verified | Owner-verified; all files in English |
| R-013 | Done | Cleanup tool: dry-run preview, two-step confirm, on-demand (`lib/pages/photo_cleanup_page.dart`, `lib/storage/photo_cleanup.dart`, `test/cleanup_price_history_test.dart`) |
| R-014 | Done | Only orphaned files are offered; referenced photos are never deletable by the tool |
| R-016 | Done | No raw SMS on the server: sync payloads carry structured fields only (`lib/sync/sync_payloads.dart`); verified live — sync-ingest has no raw-body field |
| R-047 | Done | Trash + one-month purge |
| R-049 | Done | ISO-8601 UTC storage, Jalali display |
| R-052 | Done | RLS-closed tables/bucket + validating Edge Functions; device auth added this phase (D-033) |
| R-117 | Missing | NOT built: handover wipe runs only on the owner's separate explicit order, and no order has been given. Recorded as a known limitation, not dropped |
| R-132 | Missing | QA rule (process): full real-device QA is still pending — no device on the build machine. Recorded as a known limitation |
| R-136 | Done | Magic-byte check before upload (JPEG/PNG/WebP) + Persian error |
| R-143 | Done | Standing rule, followed in every phase: fixes land in code, never as manual server edits |

## Known limitations carried into v1.0.0 (honest list)

1. **No real-device verification.** There is no Android device or Windows
   PC on the build machine. The SMS channel (R-011), the background
   Flutter engine (D-021/D-037), the dark theme rendering and the
   in-place upgrade (R-027) are built and compile-verified by CI, but
   the owner must confirm them on a real phone/PC.
2. **First-registration race (D-033).** The first pin-register call is
   authenticated only by the anon JWT. Anyone holding the anon key
   could register first and block the owner (they gain nothing else).
   Remedy: delete the `device_auth` row in the Supabase dashboard and
   re-register from the app.
3. **Gold palm icon (old R-158).** The owner-picked artwork was not
   carried into this repo; the default Flutter icon is still in place.
4. **HEIC/AVIF conversion (old R-159).** Non-JPEG/PNG/WebP photos are
   rejected with a Persian error, not converted on device.
5. **Handover wipe (old R-117).** Not built — it runs only on the
   owner's separate explicit order.
6. **Real-device QA (old R-132).** Full QA on a real device is pending.
7. **Commit hash in the app (old R-122, partial).** The app shows its
   version, not the git commit it was built from; wiring the commit
   needs a workflow change (owner approval).
8. **One orphaned 1×1 test PNG** in the private `property-photos`
   bucket from Phase 6 verification (unreferenced, harmless).
