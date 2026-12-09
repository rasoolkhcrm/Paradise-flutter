# REQUIREMENTS.md: Everything the owner has asked for

This is my request book. Everything I ask for goes here: structure, appearance, behavior, rules, and every later change. It's the one place to check "what does the owner want?", so nothing I've said should be missing from it. It's written in English only. If I speak another language, my meaning is translated into clear English when it's recorded.

Last updated: 2026-12-10

## Contents

- [1. Goal and scope](#1-goal-and-scope)
- [2. Structure and architecture](#2-structure-and-architecture)
- [3. Appearance and user interface](#3-appearance-and-user-interface)
- [4. Features and behavior](#4-features-and-behavior)
- [5. General rules and constraints](#5-general-rules-and-constraints)
- [6. Requirements carried over from the old Paradise web app](#6-requirements-carried-over-from-the-old-paradise-web-app-read-from-end-to-beginning-2026-12-10)
- [Change log](#change-log)
- [Open questions for the owner](#open-questions-for-the-owner)

---

## How to edit this file

1. **Write it down first, build second.** Record each new request here before starting the work.
2. **Summarize, don't reinterpret.** Keep my meaning, be brief but complete, and ask if you're unsure.
3. **Never delete a row.** If I change my mind, set the old row to `Superseded` or `Cancelled` and add a new row. Delete a row only if I clearly say so.
4. **IDs are permanent.** Use `R-001`, `R-002`, ... Never reuse or renumber them.
5. **Point out conflicts** with existing requirements and ask me which one wins.
6. **Only I can set `Verified`.**

## Status values

| Status | Meaning |
|---|---|
| `Planned` | Written down, work not started |
| `In progress` | Work has started |
| `Done` | Built and working, waiting for me to check |
| `Verified` | I've confirmed it's correct |
| `Cancelled` | I no longer want it |
| `Superseded` | Replaced by a newer requirement (name the new ID) |

---

## 1. Goal and scope

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-001 | Rewrite Paradise (formerly MIZAN) in Dart/Flutter as a new app, Paradise-Flutter. | In progress | 2026-12-10 | Docs done; SMS logic ported; Flutter compile not yet done |
| R-002 | Port the SMS engine (bank SMS parsing, bank detection, ledger) from the Locket SMS Engine into Paradise-Flutter. | Done | 2026-12-10 | Logic ported; 104/104 Dart tests passed. Flutter compile not yet done |
| R-003 | The app runs on Android and Windows. | Planned | 2026-12-10 | |
| R-004 | The app is Persian-first and offline-first, for a single owner. | Planned | 2026-12-10 | |

## 2. Structure and architecture

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-005 | Releases are built by GitHub Actions with ONLY two artifacts: Windows Portable x64 and Android APK ARMv8, with the version in the filename. No other artifacts. | Done | 2026-12-10 | Release v0.1.0 published 2026-12-10 with exactly the two artifacts (run 48410573541, all jobs succeeded). Initial release workflow is owner-approved (D-006); the 2026-12-10 update was owner-approved in chat (D-013, D-014) |
| R-006 | Use a NEW Supabase project named Paradise-Flutter, region eu-central-1. The old Paradise Supabase project must stay untouched. | Done | 2026-12-10 | Project created 2026-12-10: ref rswkfachflzbpzzhhesg, eu-central-1, ACTIVE_HEALTHY, Postgres 17. Old project untouched |
| R-007 | Use a NEW private GitHub repo rasoolkhcrm/Paradise-flutter, branch main. The old Paradise repo must stay untouched. | Superseded | 2026-12-10 | Superseded by R-024: the owner made the repo public on 2026-12-10 to avoid GitHub Actions billing limits. The old Paradise repo still stays untouched |
| R-024 | The repo rasoolkhcrm/Paradise-flutter is PUBLIC so GitHub Actions minutes are free and there is no billing problem. Because it is public, no real secret (anon key, service key, DB password, token) may ever be committed to it — only .env.example with fake values; real keys live in the local .env file and in GitHub Actions secrets. | Done | 2026-12-10 | Visibility changed to public 2026-12-10 and verified (private=false). Secret scan of the whole repo 2026-12-10: only the local .env file (never pushed) contains a key |
| R-008 | The app works offline first with local storage on the device, and syncs through Supabase when online. | Done | 2026-12-10 | Persistent on-disk outbox built 2026-12-10 (SharedPreferences, D-019) and automatic upload trigger built (connectivity regain + local change while online + after background connect, D-019); payloads built by the real Dart builders verified live end-to-end 2026-12-10 (applied 2, re-send skipped, invalid 400, test rows deleted, tables empty again). On-device check of the live upload from the phone is still the owner's check |
| R-022 | Wire Supabase into the Flutter app: add the Supabase client, load the project URL and anon key from a local `.env` file (or `--dart-define` in CI, from GitHub Actions secrets), and initialize Supabase only AFTER the permission gate passes. No real key is ever committed. | Done | 2026-12-10 | lib/supabase/supabase_service.dart and lib/supabase/supabase_bootstrap.dart; init runs inside PermissionGate in lib/main.dart; app still opens offline if init fails |
| R-023 | Create the core database schema in the NEW Supabase project only: `bank_accounts`, `transactions`, `sync_outbox`, with Row Level Security enabled on all three and money as bigint Rial. Keep the schema reproducible as a migration file in the repo. | Done | 2026-12-10 | Tables created and verified in Paradise-Flutter (ref rswkfachflzbpzzhhesg) 2026-12-10; migration supabase/migrations/20261210000001_core_schema.sql. RLS enabled with deliberately NO permissive policies; the write path is the deployed sync-ingest Edge Function (D-012, migration 20261210000002_rls_and_sync.sql adds balance_rial >= 0 and amount_rial <> 0). End-to-end verified 2026-12-10 |
| R-025 | The release workflow passes the Supabase URL and anon key to both builds as `--dart-define` values from the GitHub Actions secrets SUPABASE_URL and SUPABASE_ANON_KEY, so release builds can connect to Supabase. No secret is ever printed or committed. | Done | 2026-12-10 | Secrets set 2026-12-10 (names verified); workflow updated 2026-12-10 (D-013); proven only when the first release run succeeds |
| R-026 | Build the first release v0.1.0: tag v0.1.0, let the release workflow run, and publish ONLY paradise-0.1.0-windows-portable-x64.zip and paradise-0.1.0-android-armv8.apk. | Done | 2026-12-10 | Published 2026-12-10: https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v0.1.0, run 48410573541, all three jobs succeeded. First attempt failed on the Windows `unzip` problem, fixed by adding Git usr/bin to PATH (D-013) |
| R-027 | Later versions of the app must install OVER the previous version without any problem (in-place upgrade, no uninstall, no data loss). Android: one fixed package name (com.paradise.paradise), every APK signed with the SAME release signing key stored as GitHub Actions secrets, versionCode +1 on every release, versionName from the tag. Windows Portable: the zip unpacks over the previous folder without wiping user data — user data lives OUTSIDE the app folder (for example %APPDATA%/Paradise). Local data migrates forward with a schema version and is never dropped on upgrade. The release workflow fails the build if versionCode did not increase vs the previous tag. | In progress | 2026-12-10 | Built 2026-12-10 (D-014): keystore created and stored as 4 GitHub Actions secrets, signing wired in build.gradle.kts, versionCode check in the workflow, pubspec 0.1.0+1, data directory in lib/storage/paradise_paths.dart, schema migrations in lib/storage/local_schema.dart with 6 tests, upgrade rules in README.md. Proven only when v0.1.0 and the next release both install cleanly |

## 3. Appearance and user interface

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-009 | Persian right-to-left (RTL) interface, Jalali dates, and Persian digits. | Done | 2026-12-10 | Follow docs/PERSIAN_RTL.md  Built in Phase 5 (v0.2.0): Persian RTL throughout, Jalali dates and Persian digits on every new page; inputs accept Persian digits (docs/PERSIAN_RTL.md). |
| R-010 | Design follows the old Paradise palette R-207: dark emerald and antique gold on warm stone neutrals, no blue. Dastkhat font. | Done | 2026-12-10 | Dark-theme hex values in the SMS port are approximations; verify before shipping. Dastkhat font file not bundled yet  Built in Phase 5 (v0.2.0): Paradise palette R-207 (dark emerald + antique gold, no blue) in the light theme; Dastkhat Regular + Bold bundled from v1.220 with OFL licence (D-026). Honest limit: dark-theme hex values are still approximations and the dark theme is not enabled yet. |

## 4. Features and behavior

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-011 | Android reads bank SMS through the native channel `paradise/android/sms` and applies them to the ledger. | In progress | 2026-12-10 | Channel IS wired into the app: MainActivity registers ParadiseSmsChannel and BankAccountsPage re-scans the inbox and listens through it (verified in code and by widget tests, 2026-12-10). The earlier note "not yet wired into the app" was wrong and is corrected here. Still not verified on a real device |
| R-012 | The bank is detected from the SMS body (message text) alone. The sender may be empty and must never be required. | Planned | 2026-12-10 | Verified on 39 SMS Pack samples with empty sender |
| R-013 | Money is stored as Rial (whole numbers, bigint in the database). Money is displayed as Toman, truncated toward zero, never rounded. 1 Toman = 10 Rial. | Planned | 2026-12-10 | Binding rule; see AGENTS.md section 10 |
| R-014 | PIN authentication to open the app (as in the old Paradise). | Done | 2026-12-10 | Built 2026-12-10 (D-022): first launch sets a 4-8 digit PIN (entered twice); afterwards the app opens only with the correct PIN. PIN stored only as a salted PBKDF2-SHA256 hash (100,000 iterations, fresh 16-byte salt) in SharedPreferences, never plaintext. 5 wrong attempts lock the screen for 30s, doubling on repeated lockouts (60s, 120s, ... capped at 10 min). PIN change in Settings requires the old PIN. Flow: permission gate first, then PIN, then bank accounts; no SMS scan, sync or background service starts before the PIN. Resume from background after 5 minutes asks for the PIN again. 31 new tests (21 logic + 10 widget); flutter test 189/189 passed. Honest limit: the PIN locks the app on the device only; it does not yet authenticate sync-ingest calls to Supabase (D-012) |
| R-015 | Properties module: manage real estate properties. | Done | 2026-12-10 |  Built in Phase 5 (v0.2.0): properties, people, deals, obligations, personal assets and the dashboard/home shell; flutter test 216/216 passed. Honest limits: property photos stay on the device (upload is Phase 6, D-027); location is coordinates fields, not a tap-on-map picker (D-024). |
| R-016 | Transactions and accounting modules: record, list and report income, expenses and transfers. | Done | 2026-12-10 |  Built in Phase 5 (v0.2.0): double-entry journal (income/expense/transfer), transaction list/add, monthly reports over a Jalali month (commission, cash flow, dues). Honest limit: no Excel export yet (old R-170/R-180 stay In progress). |
| R-017 | Sync and sharing: the Android phone is the SMS source; Windows sees the same data through Supabase sync. Public sharing as in the old Paradise. | Done | 2026-12-10 | Built in Phase 6 (v0.3.0, D-029..D-032): Phase 5 rows enqueue into the durable outbox on every local write (deletes propagate through a `delete` entity in sync-ingest v4); sync-pull downloads the server snapshot to Windows (last-write-wins, pending outbox entries win); property photos upload to the private bucket through the photo-upload Edge Function with an offline queue; public sharing via share-links + public-share Edge Functions (token, expiry, revoke, location only if allowed); due-date bell badge + once-a-day notifications. flutter test 244/244 passed. Windows cannot read SMS itself (D-007) |
| R-019 | Fully offline-first: the app must run completely offline with no problem. It opens offline immediately and never waits for Supabase at startup (R-028). When the internet connects, it goes online and automatically uploads the data to Supabase (auto-sync): the background connect retries with a growing backoff until it succeeds at the first opportunity, and then the sync outbox is uploaded. There is no manual sync button. | Done | 2026-12-10 | Extends R-008: local-first with a sync outbox, automatic upload on reconnect (D-008). Uploader now calls the deployed sync-ingest Edge Function (D-012), verified end-to-end 2026-12-10. Background connect with retry backoff built 2026-12-10 (D-015). Persistent on-disk outbox and automatic upload trigger built 2026-12-10 (D-019): SharedPreferences queue surviving restart and upgrade, upsert per record, stable uuid payloads, upload on connect / connectivity regain / local change while online; 158/158 tests pass. Payloads verified live end-to-end 2026-12-10 with the real Dart builders (applied 2, re-send skipped 1, invalid 400, test rows deleted) |
| R-020 | The app sends notifications to the user and always runs in the background. | Done | 2026-12-10 | Built 2026-12-10 (D-020, D-021): Android foreground service with persistent notification, START_STICKY, boot restart, started only after the permission gate passes; notifications for a new bank transaction (bank name + direction only, never an amount) and for sync problems (an entry reaching 3 failed attempts); 158/158 tests pass. Honest limit: the service keeps the process alive but hosts no background Flutter engine yet — SMS received while the process is dead are applied by the inbox re-scan, never lost. On-device check of the service and notifications is still the owner's check |
| R-021 | The app must NOT start working until the owner has granted ALL four permissions, in this exact order: (1) Notifications, (2) SMS (READ_SMS + RECEIVE_SMS), (3) Ignore battery optimization (REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, so the background service is not killed), (4) Auto start (manufacturer auto-start / allow background start, for example Xiaomi, Oppo, Vivo, Huawei). No SMS scanning or sync starts before all four are granted. | Planned | 2026-12-10 | Permission gate in lib/main.dart and lib/permissions/permission_gate.dart (D-008). Auto-start has no runtime permission dialog: it is a manufacturer setting the owner enables manually, and the gate counts it only when the owner confirms it. |
| R-028 | The app opens OFFLINE immediately: it must never hang on a loading spinner after the permission gate, and it must not wait for Supabase at startup at all — not even with a timeout. The bootstrap shows the app on the first frame with no loading screen; Supabase is initialized in the background (fire-and-forget) and, if the first attempt fails, retried in the background with a growing backoff (5s, 15s, 30s, 60s, then 120s) until it connects at the first opportunity, and then the sync outbox is uploaded. The permission check and the bank-accounts page load must also time out after at most 10 seconds instead of waiting forever. The permission gate screen must not show a duplicate "Open settings" button. | Done | 2026-12-10 | Bug reported by the owner 2026-12-10 on v0.1.0: after confirming auto-start, the app showed only a bare loading spinner forever (Supabase.initialize() hung on a slow/blocked network with no timeout, so the bootstrap never returned). Owner clarified 2026-12-10: the app must open offline altogether, and connect to Supabase at the first opportunity. Fixed in v0.1.1 (D-015): bootstrap shows the child immediately, background connect with retry backoff, 8s service timeouts, 10s permission-check timeout, 8s SMS re-scan timeout, duplicate button removed; 3 new widget tests prove it, flutter test 113/113 passed |
| R-029 | On a fresh install, bank accounts must be created automatically from bank SMS already in the inbox — no manual sender setup, no sender list to confirm. The re-scan reads the whole inbox, detects the bank from the SMS body alone (R-012), and creates the account (and its transactions) from the first real bank SMS it finds; OTP and advertising messages never create an account. The sender of a detected bank SMS is recorded as a discovered sender for live listening, but the sender is never a filter: a message is never skipped just because its sender is not on a list. The bank accounts page has a visible "Scan SMS" button (in the empty state and in the header) that re-scans the inbox on demand. | Done | 2026-12-10 | Bug reported by the owner 2026-12-10 on v0.1.1: the bank accounts page was empty ("No bank account registered") even though bank SMS are in the inbox. Cause verified in code: _rescanAndListen() returned early when the monitored-senders list was empty, _applyMessage() refused every SMS whose sender was not monitored, and nothing in the app ever called saveMonitoredSenders() — the DetectedSendersPage that used to fill the list does not exist in this app, so the list stayed empty forever. The empty state also told the owner to tap "Scan SMS" on a dashboard that does not exist. Fixed in v0.1.2 (D-016): whole-inbox re-scan with body-only detection, account auto-created from the first real bank SMS, discovered senders recorded as a cache never a filter, visible "Scan SMS" button in the empty state and the header; 3 new widget tests prove a Refah SMS and a sender-less Mellat SMS create accounts and an OTP-only inbox creates none, flutter test 118/118 passed |
| R-030 | The owner's auto-start confirmation must survive app restarts: once confirmed, the permission gate must not ask for auto-start again on the next launch. The confirmation is stored on the device (SharedPreferences) and loaded when the gate checks. | Done | 2026-12-10 | Bug reported by the owner 2026-12-10 on v0.1.1: the permission gate asked for auto-start again on every launch. Cause verified in code: _autoStartConfirmed was kept only in memory for one launch. Fixed in v0.1.2 (D-017): confirmation persisted in SharedPreferences under `autostart_confirmed` and loaded before the first check; 2 new widget tests prove a persisted confirmation opens the app at once and an unconfirmed one still shows the gate. The same fix made the gate body scrollable: the fixed Column overflowed by 29 px on a short screen and the overflow failed the widget test |

## 5. General rules and constraints

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-000 | Project documents, code and commit messages are in English. Requested app translations live only in translation files. | Verified | 2026-12-10 | Applies to all files |
| R-018 | The old Paradise project (GitHub repo rasoolkhcrm/Paradise and its Supabase project) stays untouched. All new work goes into Paradise-Flutter only. | Planned | 2026-12-10 | |

---

## 6. Requirements carried over from the old Paradise web app (read from end to beginning, 2026-12-10)

These are the old Paradise web app's requirements, carried over on 2026-12-10. Their IDs are the OLD app's IDs — write "old R-xxx" when referring to them; they are a different namespace from the new Flutter R-xxx in sections 1–5 above. "Done in the old app" means "Done in the old app — to be rebuilt in Flutter", so the Flutter status here is Planned unless the feature is already built in Flutter (see Notes). Only still-active requirements were carried over.

Excluded, not carried over: 17 old items marked Superseded (15) or Cancelled (2) — the owner replaced or dropped them, so they are not requirements anymore. Also not carried over: 71 web-only, separate-SMS-app, one-off or old-project items, and the two-manager rows (4), superseded by the single-manager decision (D-018).

### Flutter adaptations (owner decisions, 2026-12-10)

- One Flutter app instead of a web app plus a separate SMS app: no pairing, no pairing codes, no separate SMS phone. Sender discovery is automatic (new R-029, D-016) — no admin discovery panel and no per-sender confirm flow.
- Android and Windows instead of phone-only. Windows cannot read SMS itself: SMS reading and bank detection stay on Android, and Windows sees the same data through Supabase sync (new R-017).
- Web-only tech is not applicable to Flutter and was not carried over: static hosting, Vercel, the /sb proxy, the WebView shell, the service worker, and VITE_ variables.
- Hidden launcher icon, dialer-code revival and show-icon flow for a separate SMS phone are not applicable — same phone, one app, no hidden icon.
- The old R-021 cancellation was about the old web v2 rewrite, NOT the Flutter rewrite.
- Two-manager model: superseded by the single-manager decision (D-018, owner confirmed 2026-12-10). One owner/manager only — no solo/shared record visibility, no consent flow, no roles or permissions for a second manager. Do not build any two-manager logic.

### 6.1 Goal and scope

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-001 | Build the platform (originally named MIZAN): properties and people, transactions, contracts and commissions, a professional double-entry accounting core, an offline sync engine, and public property … | Planned | 2026-11-12 | Old status: Done; Founding build, phases 0-12 (repo docs/ROADMAP.md) |
| R-024 | A personal plus work accounting app for a real-estate owner who is the single admin (personal life and business in one app) | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 0 |
| R-025 | Alongside accounting: property files for sale and rent, sharing with customers, and deal recording | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 0 |
| R-026 | The app must not grow into a heavy enterprise CRM; future features must not complicate the first version without need | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 0 |

### 6.2 Structure and architecture

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-002 | Organize the app into five destinations: Dashboard, Assets and Accounts, Properties, Transactions, and Settings | Done | 2026-11-12 | Old status: Done; Final UX Reconstruction, 2026-11-12  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-054 | Build in sequential usable phases and do not start the next phase until the previous one is stable | Planned | 2026-11-16 | Old status: Done; Phases document, overview |
| R-116 | Every change must be live on GitHub: main always mirrors the live state, and changes are never left only local | Planned | 2026-11-18 | Old status: Done; Standing order, 2026-11-18 |
| R-122 | Every production deploy is traceable: the live app reports the exact main commit it was built from | Planned | 2026-11-19 | Old status: Done; Decision log (item 201) |
| R-156 | Create the 7-file documentation system (README, AGENTS, CLAUDE, REQUIREMENTS, STATUS, DECISIONS, ROADMAP) on the owner's templates, backfilled with the project's real history from day one; everything … | Done | 2026-11-22 | Old status: Done; already built in Flutter (docs system exists in Flutter); Owner order and brief, 2026-11-22 |

### 6.3 Appearance and user interface

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-053 | Use the Paradise design system: Persian-first RTL interface with English support, light and dark themes, mobile-first | In progress | 2026-11-16 | Old status: Done; Founding requirements v4, sections 1 and 11  Flutter Phase 5 (v0.2.0): Persian-first RTL interface in the light theme; the dark theme is not enabled yet (dark hex values are approximations). |
| R-070 | Bank account cards mask numbers by default with an eye toggle and provide a refresh action | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 163) |
| R-071 | Add Sheba (IBAN) to bank accounts, shown grouped in fours under the same masking, with a copy button beside each of card, account and Sheba numbers | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 164) |
| R-072 | Rename the account name label to account holder name | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 164) |
| R-073 | Show the Tehran time of the last successful market quotes refresh beside the refresh button, keeping the previous time on a failed refresh | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 165) |
| R-074 | Render card number, account number and Sheba on the bank card at one unified size and weight | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 166) |
| R-129 | Settings keeps only devices, account mappings, auto-accept settings, and ingestion health; every dangerous action is two-step | Planned | 2026-11-19 | Old status: Done; Owner program, decision log (item 231) |
| R-158 | Replace the main project's app icon with the owner-picked gold palm on dark green (web favicon and PWA icons, Android wrapper, Windows portable); the SMS app icon is unchanged | Planned | 2026-11-23 | Old status: Done; Owner order, 2026-11-23; artwork generated with the assistant, owner picked option 1 of 4 |
| R-168 | Settings must be ONE page with four groups (عمومی / پیامک بانکی / داده و امنیت / همگام‌سازی و تشخیص); the separate subpage routes redirect into the matching group | Planned | 2026-11-23 | Old status: Done; Restructure plan v2 (owner-approved 2026-11-23, phase A4). Today settings is five … |
| R-172 | UX/UI redesign program, phase A (audit): a full inventory of every page, control, action and dependency, mapped against the owner's redesign brief (2026-11-24) and his 10 reference screenshots, with … | Planned | 2026-11-24 | Old status: Done; Owner brief §2 + §10 phase A. Nothing is redesigned on guesses; conflicts with existing … |
| R-173 | UX/UI redesign program, phase B (shared patterns): the design tokens (color, type, spacing, radius) are extended so color is meaningful and semantic — brand, success, warning, error, info, financial … | Planned | 2026-11-24 | Old status: Planned; Owner brief §1, §4, §5, §9. Hard-coded scattered colors are avoided; both themes keep … |
| R-181 | Settings redesign (brief §6.9): stays ONE page, regrouped into five clear groups — ۱ حساب کاربری (profile) · ۲ ظاهر برنامه (theme, density, gold display) · ۳ پیامک بانکی (devices, receive/process … | Planned | 2026-11-24 | Old status: Done; Owner brief §6.9; refines R-168's four groups into the brief's five. |
| R-187 | Persian digits everywhere + UI text review (owner request 2026-11-24; reference: the ali2000hos/persian-writing toolkit): no Latin digit may be visible anywhere in the app — values typed with Latin … | Done | 2026-11-24 | Old status: Done; His words: . Most of the app already complied (formatToman, toFaDigits displays, …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-200 | Structural UI redesign (owner brief, 2026-11-25, overnight autonomous mission): simpler, more consistent, prettier mobile-first UI … | Planned | 2026-11-25 | Old status: Done; Owner brief, 2026-11-25 (overnight mission; decisions delegated to the agent and recorded … |
| R-201 | Bottom navigation returns to FIVE tabs (owner order, 2026-11-25, after reviewing the R-200 result live): Files is restored as its own bottom-bar tab between Assets and تعهدات (Home / Assets / Files / … | Done | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 ().  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-202 | Home cards take the hero card's gradient as their model (owner order, 2026-11-25, from his light/dark screenshots of the live R-200 home): (a) BUG — the hero total rendered in --primary-text, which … | Planned | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 ( + ). |
| R-205 | Remove the Filesی ملکی entry row from the grouped Assets page (owner order, 2026-11-25; supersedes the files-row clause of R-200/R-201): property files live ONLY in the bottom navigation's Files tab; … | Done | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 ().  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-206 | Bank cards redesign (owner order, 2026-11-25): (a) every bank account card takes its OWN bank's brand colour as a full-card gradient theme (his example: Tejarat is blue; each of the colour-mapped … | Planned | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25. |
| R-207 | Full colour-palette redesign from scratch (owner order, 2026-11-25 — he dislikes BOTH current themes: the light theme mixes white + cream + blue that do not harmonize): the agent is explicitly free … | Done | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 ().  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-209 | Mobile-first UI/UX audit remediation (owner priority: mobile view): fix dark-theme contrast on MarketQuotesCard and dashboard hero/distribution indicators, add mobile bottom FAB clearance while … | Planned | 2026-11-25 | Old status: Done; Owner order after UI/UX audit, prioritizing mobile viewport ergonomics; all 10 audit … |
| R-210 | Replace the web app's Vazirmatn font with Dastkhat (dastyar-io/dastkhat-font, SIL OFL 1.1) using bundled Dastkhat-Variable.woff2, updated font-sans tokens, PDF canvas font rendering, and offline … | Done | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25; verified in the production build and service-worker …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-212 | Owner fix round (8 items): (a) bottom nav — highlight the active tab's text label as well as its icon; (b) bank cards — fix the reversed swipe direction in the Assets pager (RTL-natural: drag follows … | Planned | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25; implemented + full suite 1623/1623 + build + budget … |
| R-213 | Owner correction round on the R-212 result (from his screenshots): (a) Obligations page — the active tab's add button ( / قسط / بدهی) moves into the tabs row (چک‌ها/اقساط/بدهی‌ها), at the left end, … | Planned | 2026-11-25 | Old status: Done; Owner order in chat with screenshots, 2026-11-25 |
| R-242 | Buttons must never land where they cannot be tapped: on some screens a button sits in a bad spot and clashes with the Back gesture/button (owner field report 2026-11-27) … | Planned | 2026-11-27 | Old status: Done; Owner |

### 6.4 Dashboard and assets

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-004 | Provide a personal assets register covering gold, real estate, cash and other assets with purchase date and purchase price | Done | 2026-11-12 | Old status: Done; Decision log, transformation (item 144)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-005 | Keep valuations and market prices as append-only history so a correction is a new row and is never overwritten | Planned | 2026-11-12 | Old status: Done; Decision log, transformation (item 144) |
| R-030 | The dashboard is a summary of everything: total cash and non-cash assets in Toman, per-account bank balances and their total, the latest deposits and withdrawals, values of gold, currency, coin and … | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 3  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-035 | Personal assets (gold, property, any asset) are registered manually with quantity, unit, description and initial value; each asset's value and the total are shown in Toman | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 4.3  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-036 | Gold prices come from TGJU, with the source and last update time shown; priced assets also include dollar, molten gold, coins and similar items, each manually priceable as a fallback | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 4.3 (priced items extended in v4 changes)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-064 | Deleting a personal asset requires a mandatory reason of up to 500 characters and the asset leaves lists and totals while its history remains | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 161)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-065 | Add coin and dollar as personal asset kinds with quantity, per-unit purchase price, and a computed total | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 162)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-066 | Changing the quantity of a quantity-bearing asset requires a stated reason | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 162)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-067 | Mark coin and dollar assets to live TGJU quotes, falling back to stored valuation or purchase price | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 162)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-119 | A personal real-estate asset must name its property type and, after area, ask for an estimated sale price in addition to the purchase price, informational only and feeding no totals | Done | 2026-11-19 | Old status: Done; Decision log, transformation (item 195)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-167 | The standalone Reminders page must be retired: manual reminders become a My reminders card on the dashboard (create + upcoming list, due ones also surface in the bell); the conditional nav entry … | Done | 2026-11-23 | Old status: Done; Restructure plan v2 (owner-approved 2026-11-23, phase A3). Two parallel systems (bell + a …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-174 | Dashboard redesign (brief §6.1 order): estimated total assets → breakdown → a prominent Needs action block (unreviewed bank SMS, dues near/overdue, important reminders) → quick access (new deal, new … | In progress | 2026-11-24 | Old status: Done; Owner brief §6.1. Charts sit BELOW operational information; incomplete/stale data is …  Flutter Phase 5 (v0.2.0): dashboard has the hero, breakdown, needs-action block and reminders; quick-access actions are not built yet. |
| R-175 | Bank accounts + personal assets redesign (brief §6.2/§6.3): account cards show only bank/name, balance, last update, detail/history access (card/account numbers and IBAN live in the detail with … | Planned | 2026-11-24 | Old status: Done; Owner brief §6.2, §6.3, §7. |
| R-184 | Owner-reported bug (2026-11-24): the dashboard needs-action card and the notification bell link for posted-but-unclassified SMS transactions to the SMS review page, but the page always opens on the … | Planned | 2026-11-24 | Old status: Done; Found from the owner's screenshots 2026-11-24: the dashboard counted 5 … |
| R-196 | Dashboard hero rebuilt to the owner's reference model (owner screenshot 2026-11-24): one brand-gradient card carrying total balance (total balance, Toman), two glass chips this month's income / this … | Done | 2026-11-24 | Old status: Done; Owner screenshot + message 2026-11-24  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-203 | Remove the asset value trend (portfolio value trend) section from the dashboard ENTIRELY (owner order, 2026-11-25): the chart section, its dashboard data wiring (snapshot read + daily write-back as … | Done | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 ().  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-204 | Home colour discipline (owner order, 2026-11-25; NARROWS R-202): everything on the home page became too blue — ONLY estimated total assets (the hero) and asset distribution keep the brand gradient; … | Done | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 ().  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-238 | Asset edit must not demand a quantity-change reason when the quantity did not change: the editor compares the raw field value against the stored quantity, so any representation drift on the device … | Done | 2026-11-27 | Old status: Done; Owner report 2026-11-27 (gold edit would not save; weight field showed 02, reason …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |

### 6.5 Properties

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-012 | Support property images for property files in a private store | Planned | 2026-11-12 | Old status: Done; Decision log, transformation (item 147) |
| R-037 | A client's property file (for sale or rent) never counts as the admin's personal asset; the two concepts stay separate | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 4.4 |
| R-039 | Property fields differ per property type, and all fields are optional: the form must not force unneeded detail | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 5; detailed shape recorded at item 173  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-040 | Multiple images per property file with a gallery; images are stored only in Supabase Storage; a photo added while offline stays on the phone and uploads when back online | Done | 2026-11-16 | Old status: Done; Founding requirements v4, sections 5 and 4-changes  Flutter Phase 6 (v0.3.0, D-030): photos upload to the private `property-photos` bucket through the photo-upload Edge Function (service_role write path, no public policy); photos picked offline wait in a durable queue and upload when online; display resolves short signed URLs through the photo-url function. Verified live end-to-end 2026-12-10 (upload + signed URL + non-image 400). |
| R-041 | A property's location is picked by tapping a point on a map (Leaflet with OpenStreetMap) and the coordinates are stored | In progress | 2026-11-16 | Old status: Done; Founding requirements v4, section 5  Flutter Phase 5 (v0.2.0): coordinates are stored (latitude/longitude fields); the tap-on-map picker is not built (D-024). |
| R-080 | Files page: remove the explainer subtitle and all status views/filters so the list always shows every file | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 172)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-081 | Files page: keep only sale/rent as a toggle filter and move the search box to the top of the page | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 172)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-082 | Property form asks only the chosen type's physical questions (land: total land area alone; apartment: unit area, rooms, floor, total floors, units per floor, year built, deed status; … | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 173)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-083 | Property pricing is two-way: typing either per-metre or total recomputes the other from the area basis | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 173)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-085 | Property form address defaults province to Ardabil and city to Sarayn, collapses neighbourhood/district/street into a single address field, and takes coordinates only by map click with no manual … | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 173)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-086 | Remove the file code field from the form; every file automatically gets a random 6-digit code | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 173)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-087 | Images can be staged at file creation, and creating a file while offline queues the whole file including staged images | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 173)  Flutter Phase 6 (v0.3.0, D-029, D-030): creating a file offline stores it on the device, enqueues the file in the sync outbox and queues its photos for upload; both drain automatically when online. |
| R-089 | Files list is endless with batch reveal; remove numbered pagination and the showing X-Y of Z range | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 174)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-091 | Add land kind and apartment scope refinements, asked only for their own property type and shown on the list card | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 175)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-092 | Main owner returns as its own form section with name and phone only, and the owner never appears in the preview or a share payload | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 175)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-093 | File detail is preview-first: opening a file shows only the customer face with an Edit button, and the tabbed admin surface appears only in edit mode | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 175)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-094 | Remove the disowned internal sections (private details, owners and shares, advisor assignment) from the file detail page | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 175)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-095 | Property form section order is basic, physical, financial, address and map, images, main owner, internal, and description always last | Done | 2026-11-17 | Old status: Done; Decision log, transformation (item 175)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-096 | Move the sale/rent tabs out of the files list toolbar to directly under the page header, with no All segment | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 175e)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-131 | The files list thumbnail is always the per-type icon with its tint | Done | 2026-11-19 | Old status: Done; Owner program, decision log (item 233)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-159 | Property photos picked from a phone gallery must work: formats the app cannot store directly (for example HEIC or AVIF camera photos) are converted to JPEG on the device at pick time, and a file that … | Planned | 2026-11-23 | Old status: Done; Owner report, 2026-11-23: a gallery photo picked for a new property file never appeared … |
| R-160 | Picking a property photo must never fail silently: when the phone's picker hands over a file whose bytes the browser cannot read directly, the app falls back to decoding the image itself, and the … | Planned | 2026-11-23 | Old status: Done; Owner report, 2026-11-23 (after R-159): the photo still does not add and nothing at all … |
| R-162 | Tapping a property photo must open it: a full-screen photo viewer (with previous/next when there is more than one photo) opens from the property gallery, the saved-images section and the form's … | Done | 2026-11-23 | Old status: Done; Owner report, 2026-11-23: tapping a photo to display it does nothing — no photo viewer …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-176 | Property files redesign (brief §6.4): list with همه/فروش/اجاره tabs, search, type + status filters, sort; card shows title/code, city/type, key price, file status and share-link status; detail in … | Done | 2026-11-24 | Old status: Done; Owner brief §6.4, §7.  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |

### 6.6 Deals, obligations and reports

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-042 | Record deals of buy, sell and rent kinds: pick an existing file by its code and turn it into a deal without re-entering the property details; record final price, date, kind and notes, and keep the … | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 6; the deal surface was later rebuilt (item 176)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-043 | Deal profit is the net amount settled into the account (commission, a bonus, or similar) and is matched to asset transactions by the admin, manually | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 6 |
| R-044 | A deal may be recorded without any transaction (manual entry), and multiple transactions may be linked to one deal; the data model supports this from the start | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 6  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-045 | Images of old deals can be deleted under a controllable policy (by age or admin confirmation) without deleting the property data, final price, profit or deal history; automatic deletion without a … | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 6 |
| R-097 | Rebuild Deals from scratch as a simple book: one simple form (file by code/title, kind, final price, total commission with auto-half splits, buyer/seller names typed as text, notes), no person … | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 176)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-098 | Deal list cards carry a commission donut showing received versus remaining | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 176)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-099 | A deal page holds receipts plus cheques/installments for the remaining commission, with a register-receipt action | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 176)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-100 | Creating or completing a deal archives its file as sold/rented; cancelling the deal returns the file to available; incomplete deals read as incomplete | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 176); QA round 4 (2026-11-21) found the complete-deal …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-102 | Accepting an SMS transaction with the commission preset creates a draft deal and an SMS-sourced receipt; the reverse flow lets the deal form pick an unlinked accepted commission transaction | Planned | 2026-11-18 | Old status: Done; Decision log, transformation (item 177) |
| R-103 | A partial commission SMS can state the total commission, keeping the receipt at the SMS amount and scheduling the remainder as a cheque or installment plan; a total below the transaction amount … | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 178)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-104 | Bell alerts for deal payment plans due within 7 days or overdue, with cheque alerts re-firing at 3 days | Done | 2026-11-18 | Old status: Done; Decision log, transformation (items 178-179)  Flutter Phase 6 (v0.3.0, D-032): the dashboard bell shows the count of dues needing an alert and opens the Obligations tab; one summary notification fires per due per day (no amounts, D-020). 28 new tests, flutter test 244/244 passed. |
| R-105 | Add cross-deal Cheques, Installments, and Debts and Receivables pages under Deals | Done | 2026-11-18 | Old status: Done; Decision log, transformation (item 179)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-128 | Classification reasons are interconnected: commission creates or links a deal, a cleared cheque links the cheque, an installment links the plan or a new one, and debt in/out links the debt … | Planned | 2026-11-19 | Old status: Done; Owner program, decision log (item 230) |
| R-152 | Add direct creation to the Cheques, Installments, and Debts pages, each with options specific to its section, designed professionally | Done | 2026-11-21 | Old status: Done; Owner order, decision log (item 254)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-153 | Debts are first-class records: direct creation, partial or full settlement, and a live remaining balance, shown alongside the SMS-classified debt groups without double counting | Done | 2026-11-21 | Old status: Done; Decision log (item 254), migration 94  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-154 | The new standalone cheques, plans, and debts are integrated with the notification bell (due and overdue alerts) and with SMS classification (they are link targets, and settling from any surface … | In progress | 2026-11-21 | Old status: Done; Owner order, decision log (item 254)  Flutter Phase 6 (v0.3.0, D-032): bell integration is built (dashboard badge + once-a-day due notifications); SMS classification linking is not built yet. |
| R-165 | Cheques, installments and debts must live on ONE Obligations (obligations) page with three tabs and a shared upcoming dues overview on top (all dues sorted by date, with month totals and overdue rows … | Done | 2026-11-23 | Old status: Done; Restructure plan v2 (owner-approved 2026-11-23, phase A1). The three pages are the same …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-169 | A deal must be completable: a Complete deal action (available once the commission is fully received) marks the deal completed and archives its property file; cancelling returns the file as today … | Done | 2026-11-23 | Old status: Done; Restructure plan v2 (owner-approved 2026-11-23, phase B); also closes the QA round 4 open …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-170 | A Reports page must exist with three ready reports over a selectable period (this month / last month / fiscal year / custom): commissions (received vs remaining, per deal), cash flow (per bank … | In progress | 2026-11-23 | Old status: Done; Restructure plan v2 (owner-approved 2026-11-23, phase C; Excel export and the calendar …  Flutter Phase 5 (v0.2.0): the three reports exist over a selectable Jalali month (commissions, cash flow, dues); Excel export is not built yet. |
| R-177 | Deals redesign (brief §6.5): list with sale/rent tabs and INDEPENDENT kind and status filters + sort; card shows linked file, kind, amount, total commission, received, remaining, status, date; detail … | In progress | 2026-11-24 | Old status: Done; Owner brief §6.5. No new deal status is invented.  Flutter Phase 5 (v0.2.0): deal list with commission donut and detail; kind/status filters and sort are not built yet. |
| R-178 | Obligations redesign (brief §6.6 + §6.8): stays ONE page with the three tabs; a top summary shows due today / upcoming / overdue / settled; filters for status, due range, search, sort and direction … | In progress | 2026-11-24 | Old status: Done; Owner brief §6.6, §6.8. Bounced-cheque state and settlement history are preserved (§7).  Flutter Phase 5 (v0.2.0): one Obligations page with three tabs and the top due-today/upcoming/overdue/settled summary plus status/search filters; sort and direction filters are not built yet. |
| R-180 | Reports redesign (brief §6.8): stays one page with the three reports (commissions / cash flow / dues), one shared changeable period, and each report's Excel export inside that report; the dues … | In progress | 2026-11-24 | Old status: Done; Owner brief §6.8; builds on R-170.  Flutter Phase 5 (v0.2.0): one Reports page with the three reports and one shared changeable period; Excel export per report is not built yet. |

### 6.7 Money

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-006 | Store market prices verbatim from their provider with source and retrieval time, never recomputed or substituted | Planned | 2026-11-12 | Old status: Done; Decision log, transformation (item 144) |
| R-010 | Support transfers between own bank accounts as neither income nor expense | Done | 2026-11-12 | Old status: Done; Decision log, transformation (item 145)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-020 | Bank SMS amounts are stated in Rials and are copied verbatim by parsers; the Toman conversion applies only to human entry in the app UI | Done | 2026-11-13 | Old status: Done; already built in Flutter (new R-002); Decision log, transformation (item 155) |
| R-031 | Register multiple bank accounts with bank name, account title and opening balance; show each account's balance separately and their total | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 4.1; account creation was later reshaped by the … |
| R-048 | Bank SMS amounts are in Rial and the app displays Toman; internal storage is integer Rial with one consistent, unambiguous conversion | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 9.2  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-068 | Bank account descriptive info (account holder name, bank name, account number, card number) is editable via a gear/edit action on the card | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 163) |
| R-069 | Bank balances change only through bank SMS; remove deposit, withdraw, transfer and confirm-balance surfaces from the Accounts page | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 163) |
| R-182 | Cash-kind personal assets count in the totals (dashboard estimated total and the assets total), like every other asset kind | Done | 2026-11-24 | Old status: Done; Owner decision 2026-11-24 (D-027), closing QA round 4 item A4-1. The earlier exclusion …  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |

### 6.8 Bank SMS

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-032 | Only new SMS are processed (no old history import); when an account is first registered and the app has no data for it, the opening balance comes from the most recent SMS that states a balance | Done | 2026-11-16 | Old status: Done; already built in Flutter (new R-029); Founding requirements v4, section 4.1 |
| R-034 | When the admin opens the app, the reason for each transaction is asked; unknown SMS and transactions are shown to the admin for review, and every ambiguity is resolved by asking the admin | Planned | 2026-11-16 | Old status: Done; Founding requirements v4, section 4.2; the timing of reason assignment later changed to … |
| R-051 | SMS processing detects the bank/sender, amount, kind (deposit or withdrawal), date, and any stated balance; matches the message to a registered account; and resists duplicate registration even if a … | Done | 2026-11-16 | Old status: Done; already built in Flutter (new R-002); Founding requirements v4, section 9.3; matching was later generalized by smart detection … |
| R-075 | Smart bank detection: the SMS app detects the owner's banks itself instead of a manual sample-per-bank setup | Done | 2026-11-17 | Old status: Done; already built in Flutter (new R-002); Decision log, transformation (item 168); owner approval 2026-11-17 |
| R-076 | Attribute digital bank brands to their parent bank under the brand name (BluBank to Saman, Vipad to Pasargad, Bankino to Middle East) | Done | 2026-11-17 | Old status: Done; already built in Flutter (new R-002); Decision log, transformation (item 169) |
| R-078 | Remove the manual SMS mapping step as unnecessary; confirming an account creates its SMS mapping automatically | Done | 2026-11-17 | Old status: Done; already built in Flutter (new R-029); Decision log, transformation (item 171) |
| R-079 | Never invent account or card numbers; numbers are trusted only from a message that actually parsed as a transaction | Done | 2026-11-17 | Old status: Done; already built in Flutter (new R-002); Decision log, transformation (item 171) |
| R-090 | Support a bank-level SMS mapping (no account/card hint) for banks whose messages never state a number, such as BluBank | Planned | 2026-11-17 | Old status: Done; Decision log, transformation (item 175) |
| R-101 | SMS review reason is a direction-aware preset pick first, with free text only as the Other preset | Planned | 2026-11-18 | Old status: Done; Decision log, transformation (item 177) |
| R-110 | Read the opening balance directly from the bank SMS and post it when a detected-bank suggestion is resolved against an account | Done | 2026-11-18 | Old status: Done; already built in Flutter (new R-029); Decision log, transformation (item 185) |
| R-111 | The app must apply the SMS opening balance by itself; no manual server-side application by the assistant | Done | 2026-11-18 | Old status: Done; already built in Flutter (new R-029); Decision log, transformation (item 186) |
| R-112 | The reported balance is read from the inbox itself, newest first, not from kept samples | Done | 2026-11-18 | Old status: Done; already built in Flutter (new R-029); Decision log, transformation (item 187) |
| R-113 | Remove the manual New Account button; accounts arrive only through the detected-bank flow | Done | 2026-11-18 | Old status: Done; already built in Flutter (new R-029); Decision log, transformation (item 188) |
| R-123 | SMS catch-up must not miss messages: a durable checkpoint-driven sweep with per-page completeness checks | Planned | 2026-11-19 | Old status: Done; Phase 209, decision log items 209-220; closed as PASS (item 227) |
| R-126 | The SMS accept dialog's reason picker is a clear list with a manual free-text field beside it, not a cloud of chips | Planned | 2026-11-19 | Old status: Done; Owner request from a screenshot, decision log (item 228) |
| R-127 | Every bank SMS matched to a mapped account posts to the ledger immediately at ingest and updates the balance; the reason is assigned afterwards and classification is metadata only | Planned | 2026-11-19 | Old status: Done; Owner program, decision log (items 229-233), completed 2026-11-20 |
| R-137 | Build dedicated parsers for Sepah and Blu from the real SMS samples the owner provided, and generalize the smart detection grammar so other banks are covered by pattern | Done | 2026-11-20 | Old status: Done; already built in Flutter (new R-002); Decision log (item 241), from the owner's 2026-11-20 samples |
| R-146 | Every mapped bank SMS posts at ingest whether or not it carries a bank reference number | Planned | 2026-11-21 | Old status: Done; Owner decision 2026-11-21 (decision log item 249) |
| R-147 | A hint-less (NULL-hint) SMS matches the bank's single active mapping when there is exactly one, regardless of the hint stored on that mapping | Planned | 2026-11-21 | Old status: Done; Decision log (item 250) |
| R-149 | The SMS review is a section at the bottom of the bank accounts page, below the accounts list | Planned | 2026-11-21 | Old status: Done; Owner correction, decision log (item 252) |
| R-166 | The SMS review queue must have its OWN page (Bank SMS, under Accounts in the nav) instead of living at the bottom of the bank-accounts page; the accounts page keeps only the bank cards and … | Planned | 2026-11-23 | Old status: Done; Restructure plan v2 (owner-approved 2026-11-23, phase A2). The review queue is the … |
| R-179 | Bank SMS redesign (brief §6.7): three clear views — نیازمند بررسی / ثبت‌شده / ردشده — with bank, date, amount and narrative visible for pending items; fast actions تأیید و ثبت / اصلاح / رد / مشاهده … | Planned | 2026-11-24 | Old status: Done; Owner brief §6.7. |
| R-186 | Bank SMS review redesign (owner request 2026-11-24; reference = the transactions-list screenshots he sent): the review list is grouped by Jalali day with per-day in/out sums; each row is a card with … | Planned | 2026-11-24 | Old status: Done; His words: and . The reference's manual button is deliberately NOT copied: bank money … |
| R-189 | Smart bank discovery — on-device classification engine (owner mission 2026-11-24): for each sender, the selected messages are analysed TOGETHER on the phone (offline, no external AI service): … | Done | 2026-11-24 | Old status: Done; already built in Flutter (new R-002); Mission §3 + §4. Builds on BankDetector signals, MessageClassifier and the … |
| R-195 | Duplicate-account guard (owner report 2026-11-24, found live after the discovery release): re-pairing the phone created a new device, and re-adding the same banks created NEW cash accounts instead of … | Planned | 2026-11-24 | Old status: Done; Owner report + cleanup decision 2026-11-24 |
| R-228 | SMS parser, non-transaction filtering, and balance-chaining audit and hardening (owner request with 15 real bank SMS screenshots): improve `GenericBankParser` and shared detection/classification so … | Done | 2026-11-26 | Old status: Done; already built in Flutter (new R-002); Owner order in chat with 15 SMS screenshots; Kotlin + TS changes + tests completed; … |

### 6.10 Auth and PIN

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-211 | Replace email and password login with PIN-code-only authentication: remove email, password, password-reset link, and demo credential list from LoginPage; allow entering a PIN once so it is securely … | Planned | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25; reviewed + full suite 1623/1623 by Muse and deployed to … |

### 6.11 Sync and offline

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-050 | The app works offline as far as possible, including SMS checking and balance updates | In progress | 2026-11-16 | Old status: Done; covered by new R-019 (In progress); Founding requirements v4, sections 1 and 10 |
| R-148 | Bell notifications appear live, without navigating between pages | Done | 2026-11-21 | Old status: Done; Decision log (item 251); implemented as foreground polling  Flutter Phase 6 (v0.3.0, D-032): the dashboard bell badge counts dues needing an alert and opens the Obligations tab; the due notification fires when the dashboard loads, without navigating. |

### 6.12 Sharing

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-046 | A public customer page per file or share: the customer opens it without an account and sees only public information and selected images; links can be disabled and support expiry and revocation; the … | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 8  Flutter Phase 6 (v0.3.0, D-031): public sharing via the share-links Edge Function (create/list/revoke, token, optional expiry) and the public-share Edge Function (public page, no account, public allowlist only, location only if allowed). Verified live end-to-end 2026-12-10 (page 200 with public info only, 404 after revoke). |
| R-120 | Improve the property preview presentation (hero photo, price anchor, spec tiles) while rendering exactly the same public allowlist and never owner, code, street, coordinates or internal status | Done | 2026-11-19 | Old status: Done; Decision log, transformation (item 196)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-218 | Product naming (owner order): the web app's name is exactly and the SMS app's name is exactly — no descriptions, suffixes or prefixes anywhere the name appears (page title, PWA manifest name/short … | Planned | 2026-11-25 | Old status: Done; Owner order in chat, 2026-11-25 |

### 6.13 Backup, security and general rules

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-000 | All project documents and code must be in English only. | Verified | 2026-11-22 | Old status: Verified; Applies to all files |
| R-013 | Storage cleanup for property images must be disabled by default, with dry-run first and no deletion while disabled or unconfigured | Planned | 2026-11-12 | Old status: Done; Decision log, transformation (item 148) |
| R-014 | Never delete images of active listings or of properties with an open deal during storage cleanup | Planned | 2026-11-12 | Old status: Done; Decision log, transformation (item 148) |
| R-016 | Never accept, store or log raw SMS message text on the server; ingestion carries structured fields only | Planned | 2026-11-12 | Old status: Done; Decision log, transformation (item 149) |
| R-047 | Everything is editable and deletable (assets, accounts, transactions, files, deals); deletion goes to a trash bin and is permanently purged after one month | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 9.1  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-049 | Dates are stored as ISO-8601 UTC and displayed in the Jalali calendar | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 9.2  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-052 | Financial data, private files and public links are kept separate, with appropriate access control | Done | 2026-11-16 | Old status: Done; Founding requirements v4, section 9.4  Flutter Phase 6 (v0.3.0, D-029, D-031): financial tables, the private photo bucket and share_links are all RLS-closed with no permissive policies; the only paths are validating Edge Functions (sync-ingest, photo-upload, photo-url, share-links, sync-pull) and the public-share function, which reads only the public allowlist. |
| R-117 | At client handover, wipe all business data so the client starts clean (structure and configuration stay); the cleanup runs only on the owner's separate explicit order | Planned | 2026-11-18 | Old status: Done; Owner statement, 2026-11-18; production-cleanup plan written, execution pending the … |
| R-132 | QA rule: only real execution counts - run the project from zero, test every page, button, form and feature in a real browser with real-pattern data and bad inputs, reproduce each bug before fixing, … | Planned | 2026-11-20 | Old status: Done; Owner's standing QA directive, 2026-11-20 (QA round 1) |
| R-136 | Check magic bytes before property photo upload (JPEG, PNG, WebP only) and reject a non-image with a Persian error | Done | 2026-11-20 | Old status: Done; QA round 3, owner decisions 2026-11-20 (finding F-B4)  Flutter Phase 5 (v0.2.0): rebuilt in Flutter. |
| R-143 | Fix problems in the app itself; never patch the owner's data by hand on the server | Planned | 2026-11-21 | Old status: Done; Owner rule, 2026-11-21 (decision log item 247 context) |

## Change log

Every change of mind goes here, newest first, like this:
`YYYY-MM-DD: R-XXX (old request) replaced by R-YYY (new request). Reason: ...`

- 2026-12-10: Carried over 148 active requirements from the old Paradise web app as section 6 (old R-xxx IDs, read from end to beginning); 17 Superseded/Cancelled items, 71 web-only / old-architecture / one-off items and the two-manager rows were not carried over. Single-manager decision recorded as D-018.

## Open questions for the owner

Things the assistant isn't sure about and needs to ask me before recording or building.

- Confirm the Kotlin package name `com.paradise.paradise` for the Android SMS channel, or give the correct one.
