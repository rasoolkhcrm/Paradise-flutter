# ROADMAP.md: Planned work, in priority order

This is the plan for the future: what gets built, and in what order. `STATUS.md` looks at the present and `REQUIREMENTS.md` records what I asked for, while this file looks ahead. Every item here should trace back to a requirement. It's written in English only.

Last updated: 2026-12-10

---

## Phases

### Phase 1: Foundation
Goal: Documentation system, project skeleton, and release pipeline in place.

- [x] Set up the documentation system (README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP) (R-001)
- [x] Create the new Supabase project Paradise-Flutter, region eu-central-1 (R-006) — created 2026-12-10, ref rswkfachflzbpzzhhesg, ACTIVE_HEALTHY
- [x] Create the core database schema in the new project: bank_accounts, transactions, sync_outbox, RLS enabled (R-023) — applied and verified 2026-12-10, migration supabase/migrations/20261210000001_core_schema.sql
- [x] Wire Supabase into the Flutter app, initialized after the permission gate (R-022) — lib/supabase/, verified 2026-12-10: analyze 0 errors, test 110/110 passed
- [x] Create the Flutter app skeleton with package name `paradise` (R-001) — Android and Windows runners generated with `flutter create` 2026-12-10, verified with Flutter 3.50.2
- [x] Add the GitHub Actions release workflow (only Windows Portable x64 and Android APK ARMv8, version in filename) (R-005) — first run 2026-12-10 failed on the Windows `unzip` problem, fixed, second run (48410573541) succeeded and published v0.1.0
- [x] Add the secure sync write path: Edge Function sync-ingest deployed and verified end-to-end, migration 20261210000002 applied (R-019, R-023, D-012)
- [x] Add in-place upgrade support: one release signing key (GitHub Actions secrets), versionCode check in the workflow, user data outside the app folder, local schema migrations (R-027, D-014)
- [x] Push the project to rasoolkhcrm/Paradise-flutter, branch main (R-007) — verified on GitHub 2026-12-10: all 38 files present

### Phase 2: SMS engine
Goal: Bank SMS reading, bank detection, and the ledger working inside the Flutter app.

- [x] Port the SMS engine logic from the Locket engine (parser, bank detector, ledger) (R-002)
- [x] Verify the port: 104/104 Dart tests passed, including 39/39 SMS Pack samples with empty sender (R-002, R-012)
- [x] Wire the SMS engine into the Flutter app and compile it with `flutter analyze` and `flutter test` (R-002, R-011) — verified 2026-12-10: Flutter 3.50.2, analyze 0 errors and 0 warnings (47 info-level issues), test 110/110 passed
- [x] Wire the native SMS channel `paradise/android/sms` on Android (R-011) — MainActivity registers ParadiseSmsChannel 2026-12-10; not yet run on a real device
- [x] Confirm the Kotlin package name for the SMS channel (R-011) — fixed as `com.paradise.paradise` in the manifest and gradle (D-014); changing it later would break Android upgrades
- [x] Automatic sender discovery: fresh installs create accounts from bank SMS bodies with no manual sender setup; monitored list is a cache, never a filter; visible "Scan SMS" button (R-029, D-016) — fixed 2026-12-10 in v0.1.2: 3 new widget tests prove a Refah SMS and a sender-less Mellat SMS create accounts and an OTP-only inbox creates none
- [ ] Bundle the Dastkhat font and verify the design tokens (R-010)

### Phase 3: Offline-first, background and permissions
Goal: The app works fully offline, syncs itself when online, stays alive in the background, and never starts working before all permissions are granted.

- [x] Record the requirements (R-019, R-020, R-021) and the design decision (D-008)
- [x] Design note for the sync outbox and background service (docs/SYNC_AND_BACKGROUND.md)
- [x] Permission gate in the app entry point: no SMS scanning or sync starts before all required permissions are granted (R-021)
- [x] Sync outbox: local writes queue up offline and upload automatically on reconnect, with no manual sync button (R-019, R-008) — write path deployed and verified end-to-end 2026-12-10 (Edge Function sync-ingest, D-012); persistent on-disk outbox (SharedPreferences, survives restart and upgrade) and automatic upload trigger (on connect, on connectivity regain, on local change while online) built 2026-12-10 (D-019); payloads built by the real Dart builders verified live end-to-end the same day (applied 2, re-send skipped, invalid 400, test rows deleted); `flutter analyze --no-fatal-infos` 0 errors, `flutter test` 158/158 passed
- [x] App opens offline immediately and connects in the background with retry (R-028, D-015) — fixed 2026-12-10 in v0.1.1: bootstrap shows the child on the first frame with no loading screen, background connect retries with backoff (5s, 15s, 30s, 60s, 120s) until it connects and then uploads the outbox; 3 new widget tests prove it
- [x] Auto-start confirmation persists across restarts (R-030, D-017) — fixed 2026-12-10 in v0.1.2: stored in SharedPreferences under `autostart_confirmed`; 2 new widget tests prove a persisted confirmation opens the app at once; the gate body is scrollable now (the fixed Column overflowed by 29 px on a short screen)
- [x] Background/foreground service on Android so the app always runs and sends notifications (R-020) — built 2026-12-10 (D-021): native foreground service with persistent notification, START_STICKY, boot restart, started only after the permission gate passes. Honest limit: it keeps the process alive but hosts no background Flutter engine yet — SMS received while the process is dead are applied by the inbox re-scan, never lost
- [x] Notifications for new bank transactions and sync problems (R-020) — built 2026-12-10 (D-020): bank name + direction only, never an amount; sync-problem notification when an entry reaches 3 failed attempts

### Phase 4: Auth / PIN
Goal: The app opens only with the owner's PIN.

- [x] PIN authentication screen and storage (R-014) — built 2026-12-10 (D-022): setup (enter twice) + lock screen, salted PBKDF2-SHA256 hash in SharedPreferences, 5-failure/30s lockout growing on repeat (cap 10 min), PIN change in Settings requiring the old PIN, gate -> PIN -> bank accounts flow, no SMS/sync/background work before the PIN, re-lock on resume after 5 minutes; `flutter analyze --no-fatal-infos` 0 errors, `flutter test` 189/189 passed (31 new tests). Honest limit: the PIN locks the app on the device only; it does not yet authenticate sync-ingest calls (D-012)
- [x] Correct the R-011 note (R-011) — the row said the SMS channel was "not yet wired into the app" while the code shows it is wired and the page uses it; corrected 2026-12-10 to In progress with the honest state: wired, used, not yet verified on a real device

### Phase 5: Properties / Transactions / Accounting
Goal: The core real estate and accounting features of Paradise.

- [x] Properties module (R-015) — built 2026-12-10 (D-024, D-027): list with همه/فروش/اجاره tabs, search, sort, endless list; add/edit form with per-type fields, all optional, province Ardabil / city Sarein defaults, one address field, two-way per-metre/total pricing, random 6-digit code; preview-first detail (no owner/code/street/coordinates in the preview); photos JPEG/PNG/WebP by magic bytes, full-screen viewer; deletes go to trash, purge after one month
- [x] People module (R-015) — built 2026-12-10: list/add/edit people; deals carry buyer/seller names as plain text (old R-097)
- [x] Deals module (R-015) — built 2026-12-10: simple ledger form (file, kind, final price, total commission with automatic half split, buyer/seller text); commission donut (received/remaining); receipts including cheque/installment kinds; remaining commission schedulable as a cheque or installment plan; completes only when commission is fully received and archives the file; cancelling returns the file
- [x] Obligations module (R-015, R-016) — built 2026-12-10: cheques, installments and debts on ONE page with three tabs and an upcoming-dues overview; direct creation of each kind; partial/full debt settlement with live remaining balance; due alerts 7 days, cheques 3 days (rule built; bell notifications not wired yet)
- [x] Accounting module: income, expenses, transfers, reports (R-016) — built 2026-12-10: double-entry journal (transfers between own accounts are neither income nor expense, old R-010); transaction list/add; monthly reports over a Jalali month (commission, cash flow, dues — old R-170, R-180; no Excel export yet)
- [x] Personal assets (R-015, R-016) — built 2026-12-10 (D-025): gold, coins, dollars, cash and other assets with amount/unit/purchase price; live TGJU prices with source and time, falling back to purchase price offline; quantity changes need a reason, asset deletion needs a reason (old R-064, R-066, R-238)
- [x] Dashboard (R-015, R-016) — built 2026-12-10 (D-028): total wealth hero in Toman, per-account balances, latest deposit/withdrawal, assets summary, recent activity, needs-action card, My reminders card (old R-167); no asset-value trend chart (old R-203)
- [x] Bottom navigation with five tabs (old R-201) — built 2026-12-10 (D-028): Home / Assets / Files / Obligations / More; bank accounts reachable from Assets
- [x] Persian RTL interface, Jalali dates, Persian digits (R-009, R-010) — built 2026-12-10 (D-026): RTL throughout, Jalali dates, Persian digits everywhere; Dastkhat Regular + Bold bundled (v1.220, OFL). Honest limit: dark-theme hex values are still approximations and the dark theme is not enabled yet
- [x] Supabase Phase 5 schema + write path (R-023, D-023) — migration 20261210000003 applied 2026-12-10 (properties, people, deals, obligations, personal_assets, journal_entries, phase5_trash; RLS on, no policies); private Storage bucket `property-photos` created; sync-ingest v3 deployed and verified end-to-end (valid property + balanced journal applied 2, unbalanced journal 400, deal with unknown property 400; test rows deleted, tables empty). Dart payload builders in lib/sync/phase5_payloads.dart; the app does not yet enqueue Phase 5 rows into the sync outbox — that is Phase 6
- [x] Tests — 27 new tests (26 core + 1 home-shell widget test); `flutter analyze --no-fatal-infos` 0 errors and 0 warnings, `flutter test` 216/216 passed
- [x] Release v0.2.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005) — published 2026-12-10, versionCode 6 (pubspec 0.2.0+6)

### Phase 6: Sync / Sharing
Goal: The same data on Android and Windows, with public sharing.

- [x] Offline-first local storage with Supabase sync (R-008, R-019) — built 2026-12-10 (D-029): every Phase 5 write enqueues into the durable outbox through the store hook; deletes propagate through a `delete` entity in sync-ingest v4; one SyncCoordinator runs upload, then pull, then the photo drain
- [x] Windows sees Android SMS data through sync (R-017) — built 2026-12-10 (D-029): new `sync-pull` Edge Function returns a full snapshot of all nine tables; the app merges it last-write-wins (pending outbox entries win); verified live end-to-end (property + transaction pulled back)
- [x] Public sharing as in the old Paradise (R-017) — built 2026-12-10 (D-031): `share_links` table (migration 20261210000004, RLS on, no policies), `share-links` Edge Function (create/list/revoke, token, expiry) and `public-share` Edge Function (public page, no account, public allowlist only, location only if allowed); verified live end-to-end (page 200 with public info only, 404 after revoke)
- [x] Property photo upload to Storage (old R-040, R-087) — built 2026-12-10 (D-030): `photo-upload` Edge Function (service_role write path, magic bytes + 5 MB checks) and `photo-url` for signed display URLs; photos picked offline wait in a durable queue and upload when online; verified live end-to-end (upload + signed URL + non-image 400)
- [x] Due-date bell notifications (old R-104, R-154, R-148) — built 2026-12-10 (D-032): dashboard bell with badge count, opens the Obligations tab; one summary notification per due per day, no amounts
- [x] Tests — 28 new tests (sync enqueue, pull round-trip, photo queueing, share visibility, due alerts); `flutter analyze --no-fatal-infos` 0 errors and 0 warnings, `flutter test` 244/244 passed
- [ ] Release v0.3.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005) — versionCode 7 (pubspec 0.3.0+7); tag v0.3.0, verify the workflow run succeeds and the Release contains only the two assets

### Phase 7: Complete v1.0.0 parity audit
Goal: The Flutter app contains every feature from the old web app (v1.0.0), with the only platform exception that Windows cannot read SMS itself. Audit section 6 of REQUIREMENTS.md against the real app, close the remaining gaps, and release v1.0.0.

- [x] Release v0.1.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-026) — published 2026-12-10, run 48410573541
- [x] Release v0.1.1 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-028) — fixes the post-permission-gate hang; versionCode 2 (pubspec 0.1.1+2); published 2026-12-10, run 48414979429
- [x] Release v0.1.2 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-029, R-030) — fixes the empty bank accounts page on a fresh install (automatic sender discovery) and the gate asking for auto-start on every launch (persisted confirmation); versionCode 3 (pubspec 0.1.2+3); published 2026-12-10, run 48418631794
- [x] Release v0.1.3 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-019, R-020) — Phase 3: persistent sync outbox, automatic upload trigger, background/foreground service and notifications; versionCode 4 (pubspec 0.1.3+4); published 2026-12-10, run 48423253178
- [x] Release v0.1.4 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-014) — Phase 4: PIN authentication; versionCode 5 (pubspec 0.1.4+5); published 2026-12-10, run 48425544552
- [x] Release v0.2.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-015, R-016) — Phase 5: Properties / Transactions / Accounting; versionCode 6 (pubspec 0.2.0+6); published 2026-12-10, run 48429487008
- [x] Release v0.3.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-017) — Phase 6: Sync / Sharing; versionCode 7 (pubspec 0.3.0+7); published 2026-12-10
- [ ] Full parity audit: compare every old R- row in REQUIREMENTS.md section 6 with the real Flutter app; list what is complete, partial or missing; close the gaps
- [ ] Excel export for the three reports (old R-170, R-180) — Phase 7 polish, not built yet
- [ ] Dark theme (old R-053) — light theme only so far; dark-theme hex values are still approximations
- [ ] Tap-on-map location picker (old R-041) — coordinates fields only so far
- [ ] Full test pass on Android and Windows on real devices (R-003) — releases built and published, but not yet installed and tried on a real phone and PC
- [ ] Release v1.0.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005)

## Ideas parking lot

Ideas I haven't approved yet. Please don't build these until I say yes and they're written into `REQUIREMENTS.md`.

- No idea is approved yet.
