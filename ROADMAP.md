# ROADMAP.md: Planned work, in priority order

This is the plan for the future: what gets built, and in what order. `STATUS.md` looks at the present and `REQUIREMENTS.md` records what I asked for, while this file looks ahead. Every item here should trace back to a requirement. It's written in English only.

Last updated: 2026-12-11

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
- [x] Automatic sender discovery: fresh installs create accounts from bank SMS bodies with no manual sender setup; monitored list is a cache, never a filter; visible "Scan SMS" button (R-029, D-016) — fixed 2026-12-10 in v0.1.2: 3 new widget tests prove a Refah SMS and a sender-less Mellat SMS create accounts and an OTP-only inbox creates none. SUPERSEDED 2026-12-10 by R-246 (D-046): confirm-first discovery — the scan only detects candidates and the owner confirms each one; nothing is auto-created any more.
- [x] Bundle the Dastkhat font and verify the design tokens (R-010) — Dastkhat Regular + Bold bundled in Phase 5 (D-026); design tokens verified in Phase 7 (D-034): dark-theme hex values copied verbatim from the old app, theme mode in Settings

### Phase 3: Offline-first, background and permissions
Goal: The app works fully offline, syncs itself when online, stays alive in the background, and never starts working before all permissions are granted.

- [x] Record the requirements (R-019, R-020, R-021) and the design decision (D-008)
- [x] Design note for the sync outbox and background service (docs/SYNC_AND_BACKGROUND.md)
- [x] Permission gate in the app entry point: no SMS scanning or sync starts before all required permissions are granted (R-021)
- [x] Sync outbox: local writes queue up offline and upload automatically on reconnect, with no manual sync button (R-019, R-008) — write path deployed and verified end-to-end 2026-12-10 (Edge Function sync-ingest, D-012); persistent on-disk outbox (SharedPreferences, survives restart and upgrade) and automatic upload trigger (on connect, on connectivity regain, on local change while online) built 2026-12-10 (D-019); payloads built by the real Dart builders verified live end-to-end the same day (applied 2, re-send skipped, invalid 400, test rows deleted); `flutter analyze --no-fatal-infos` 0 errors, `flutter test` 158/158 passed
- [x] App opens offline immediately and connects in the background with retry (R-028, D-015) — fixed 2026-12-10 in v0.1.1: bootstrap shows the child on the first frame with no loading screen, background connect retries with backoff (5s, 15s, 30s, 60s, 120s) until it connects and then uploads the outbox; 3 new widget tests prove it
- [x] Auto-start confirmation persists across restarts (R-030, D-017) — fixed 2026-12-10 in v0.1.2: stored in SharedPreferences under `autostart_confirmed`; 2 new widget tests prove a persisted confirmation opens the app at once; the gate body is scrollable now (the fixed Column overflowed by 29 px on a short screen)
- [x] Background/foreground service on Android so the app always runs and sends notifications (R-020) — built 2026-12-10 (D-021): native foreground service with persistent notification, START_STICKY, boot restart, started only after the permission gate passes. Update (Phase 7, D-037): the background Flutter engine is now built too, so SMS while the process is dead are applied by the engine; compile-verified only, the inbox re-scan remains the fallback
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
- [x] Persian RTL interface, Jalali dates, Persian digits (R-009, R-010) — built 2026-12-10 (D-026): RTL throughout, Jalali dates, Persian digits everywhere; Dastkhat Regular + Bold bundled (v1.220, OFL). Update (Phase 7, D-034): the dark theme is now enabled with the verified old-app tokens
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
- [x] Release v0.3.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005) — published 2026-12-10, run 48433599016, versionCode 7 (pubspec 0.3.0+7)

### Phase 7: Complete v1.0.0 parity audit
Goal: The Flutter app contains every feature from the old web app (v1.0.0), with the only platform exception that Windows cannot read SMS itself. Audit section 6 of REQUIREMENTS.md against the real app, close the remaining gaps, and release v1.0.0.

- [x] Release v0.1.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-026) — published 2026-12-10, run 48410573541
- [x] Release v0.1.1 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-028) — fixes the post-permission-gate hang; versionCode 2 (pubspec 0.1.1+2); published 2026-12-10, run 48414979429
- [x] Release v0.1.2 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-029, R-030) — fixes the empty bank accounts page on a fresh install (automatic sender discovery) and the gate asking for auto-start on every launch (persisted confirmation); versionCode 3 (pubspec 0.1.2+3); published 2026-12-10, run 48418631794
- [x] Release v0.1.3 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-019, R-020) — Phase 3: persistent sync outbox, automatic upload trigger, background/foreground service and notifications; versionCode 4 (pubspec 0.1.3+4); published 2026-12-10, run 48423253178
- [x] Release v0.1.4 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-014) — Phase 4: PIN authentication; versionCode 5 (pubspec 0.1.4+5); published 2026-12-10, run 48425544552
- [x] Release v0.2.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005, R-015, R-016) — Phase 5: Properties / Transactions / Accounting; versionCode 6 (pubspec 0.2.0+6); published 2026-12-10, run 48429487008
- [x] Full parity audit: compare every old R- row in REQUIREMENTS.md section 6 with the real Flutter app; list what is complete, partial or missing; close the gaps — done 2026-12-10 (docs/PARITY_AUDIT.md): all 148 rows audited against the code. Before: 77 Done / 9 In progress / 61 Planned / 1 Verified. After: 125 Done / 16 In progress / 5 Planned / 1 Verified / 1 Superseded
- [x] Excel export for the three reports (old R-170, R-180) — built 2026-12-10 (D-035): real .xlsx per report with a period selector (this/last month, fiscal year, custom month)
- [x] Dark theme (old R-053) — built 2026-12-10 (D-034): verified old-app tokens, theme mode in Settings
- [x] Tap-on-map location picker (old R-041) — built 2026-12-10 (D-036): OpenStreetMap picker fills lat/lng; manual fields stay as the offline fallback
- [x] Server-side device PIN authentication for sync (D-012 → D-033) — built and verified live 2026-12-10 (D-033): device key derived from the PIN, HMAC proof on every protected Edge Function, pin-register for first registration/rotation, 5-failure/5-minute lockout
- [x] Bank SMS review page + SMS-to-deal/obligation link (old R-102, R-128, R-154, R-166, R-179, R-186) — built 2026-12-10 (D-039): three tabs, grouped by Jalali day with per-day sums, shared reason sheet with commission/obligation links and reject
- [x] Bank account edit / Sheba / holder name / eye toggle / refresh (old R-068, R-070, R-071, R-072, R-031, R-206) — built 2026-12-10: edit sheet, masked numbers with eye toggle, per-bank brand gradients, holder_name synced
- [x] Settings regroup, photo cleanup, price history, Windows autostart, deals/obligations filters (old R-129, R-168, R-181, R-013, R-014, R-005, R-177, R-178, R-213, R-174) — built 2026-12-10 (D-038, D-040)
- [x] Background Flutter engine for SMS while the process is dead (D-021 limit) — built 2026-12-10 (D-037): receiver + engine, compile-verified only; inbox re-scan remains the fallback
- [ ] Full test pass on Android and Windows on real devices (R-003) — releases built and published, but not yet installed and tried on a real phone and PC
- [x] Release v1.0.0 with only two artifacts: Windows Portable x64 and Android APK ARMv8 (R-005) — published 2026-12-10, run 48446331730, versionCode 8 (pubspec 1.0.0+8); first attempt (run 48445107116) failed on the Windows unzip step, fixed (see D-013), tag recreated at the fixed commit
- [x] Release v1.1.0 TEST release (R-245, D-045) — published 2026-12-10 at the owner's explicit request so he can test on his real phone; run 48554675434, versionCode 9 (pubspec 1.1.0+9), exactly two assets. Honestly a test release: parity audit V2 still shows 11 In progress + 2 Planned.
- [x] Release v1.2.0 (R-251, D-046..D-049) — published 2026-12-10 at the owner's explicit request: confirm-first account discovery, Assets two-section redesign, only post-install transactions need a reason, chevron removal, premium notification; pubspec 1.2.0+10, versionCode 10, run 48571623457, exactly two assets. First attempt (run 48569339899) failed on a Kotlin comment syntax error, fixed and retagged. Honestly a test release: parity audit V2 still shows 11 In progress + 2 Planned.
- [x] Release v1.3.0 TEST release (R-265) — tag v1.3.0+11 pushed 2026-12-11 at d7c324b (pubspec 1.3.0+11, versionCode 11) per the owner's pre-approved choice, after the redesign brief R-260..R-265 (People removed, simplification, Trigen refinement, screen redesign, motion audit). V3 audit finding (2026-12-11): the workflow run for that tag FAILED (2026-12-10T20:53:41Z) and NO release was ever published for v1.3.0+11 — the tag form breaks the workflow version gate (pubspec name "1.3.0" ≠ tag "1.3.0+11"). The redesign reached the owner via v1.3.1 instead (plain tag). This is exactly why v1.4.0 must use a plain tag (see below).
- [x] Release v1.3.1 (R-266, R-267..R-273) — built by the owner himself: tag v1.3.1, run 48659651940 (all jobs succeeded), published 2026-12-10T22:17:03Z, exactly two assets (paradise-1.3.1-windows-portable-x64.zip, 14,317,216 bytes; paradise-1.3.1-android-armv8.apk, 22,563,279 bytes); pubspec 1.3.1+12, versionCode 12. Includes the server-side people-table cleanup (R-266: public.people backed up with 0 rows and dropped) and the v1.3.1 feedback fixes (R-267..R-273) plus the screenshot-review fixes (R-274..R-281, D-064).
- [x] Release v1.4.0 — the owner's pipeline order (2026-12-11): fix everything, screenshot every section, deep-audit the whole project, fix problems, then release. PUBLISHED 2026-12-11: https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v1.4.0, run 48687635979, all jobs succeeded on the FIRST attempt, exactly two assets (paradise-1.4.0-windows-portable-x64.zip, 14,327,263 bytes; paradise-1.4.0-android-armv8.apk, 22,563,395 bytes); pubspec 1.4.0+13, versionCode 13, PLAIN tag v1.4.0. Steps 1–4 done (v1.3.1 feedback fixes R-267..R-273, screenshot fixes R-274..R-281, deep audit docs/PARITY_AUDIT_V3.md: 139 Done / 6 In progress / 2 Planned / 0 Verified / 1 Superseded; notification count verified exact; live Supabase verified; secret scan clean; upgrade continuity holds).
- [x] Release v1.5.0 (R-325) — owner's explicit order 2026-12-11 19:04: the first release that can connect to Supabase at all. PUBLISHED 2026-12-11T19:59:14Z (run 48848971570, second attempt after the Actions-queue stall; all four jobs green), exactly two assets: paradise-1.5.0-android-armv8.apk 22,727,987 bytes and paradise-1.5.0-windows-portable-x64.zip 14,436,402 bytes. https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v1.5.0 Pubspec 1.5.0+14, versionCode 14, PLAIN tag v1.5.0, same package and signing key. Includes the INTERNET-permission fix (R-285) and signed uploads, the ChatGPT-audit security fixes with the v2 signature protocol (R-289..R-306), the MIT LICENSE (R-304), the bootstrap code (R-290), branch protection (R-306), and the Claude-audit fixes (R-307..R-324). fresh CI run on the bump commit must go green before tagging (earlier run 48814113114 stalled queued ~3h and was cancelled); flutter analyze 0 errors / 0 warnings (114 info); flutter test 821/821 (verified locally on 32f0b66c). Exactly two assets: paradise-1.5.0-windows-portable-x64.zip and paradise-1.5.0-android-armv8.apk.
- [x] Deep update round (R-327, D-095/D-096, 2026-12-12): every direct dependency at its latest resolvable version (launch_at_startup 0.6.0 migrated to the LaunchAtLogin API with a Windows-only native build; flutter_lints 6 with the 6 new lint infos fixed; the rest in-range), the four Dependabot action bumps as SHA pins at the new majors, all 8 Edge Functions redeployed from main (live had been one revision behind since the audit round), the 9 unformatted files formatted, and the stalled Actions runs cleared with the v1.5.0 release run re-triggered. Analyze 0 errors / 0 warnings, format clean, tests 821/821. Not in v1.5.0 — rides on main for the next owner-approved release.
- [ ] Owner phone-feedback fixes + Release v1.6.0 (R-328, D-097/D-098, 2026-12-12): the three v1.5.0 complaints fixed on main — (1) false "device offline": every offline verdict (wipe gate, scheduler uploads, Supabase connect) is now verified by a real HTTP probe before it is issued, and a merely timed-out connect probe falls through to the heavy initialize (the owner's VPN phone made connectivity_plus report `none` while the internet worked); (2) bank accounts off Home ships (R-326 was already on main but v1.5.0 predates it); (3) the deformed Assets/Obligations segmented capsule fixed (the pill was measured against the outer track width instead of the inner area). Analyze 0 errors / 0 warnings, format clean, flutter test 848/848, 12 goldens regenerated (assets + obligations). Pubspec 1.6.0+15; plain tag v1.6.0 pushed after a green CI run per the owner's explicit build order; close after the release publishes and the owner confirms on his phone (wipe gate with VPN on, notification to متصل, outbox draining, capsule rendering).

## Ideas parking lot

Ideas I haven't approved yet. Please don't build these until I say yes and they're written into `REQUIREMENTS.md`.

- No idea is approved yet.
