# REQUIREMENTS.md: Everything the owner has asked for

This is my request book. Everything I ask for goes here: structure, appearance, behavior, rules, and every later change. It's the one place to check "what does the owner want?", so nothing I've said should be missing from it. It's written in English only. If I speak another language, my meaning is translated into clear English when it's recorded.

Last updated: 2026-12-10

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
| R-008 | The app works offline first with local storage on the device, and syncs through Supabase when online. | In progress | 2026-12-10 | Outbox uploader now calls the deployed sync-ingest Edge Function instead of inserting directly (D-012); write path verified end-to-end 2026-12-10. Automatic upload trigger and persistent on-disk outbox still missing |
| R-022 | Wire Supabase into the Flutter app: add the Supabase client, load the project URL and anon key from a local `.env` file (or `--dart-define` in CI, from GitHub Actions secrets), and initialize Supabase only AFTER the permission gate passes. No real key is ever committed. | Done | 2026-12-10 | lib/supabase/supabase_service.dart and lib/supabase/supabase_bootstrap.dart; init runs inside PermissionGate in lib/main.dart; app still opens offline if init fails |
| R-023 | Create the core database schema in the NEW Supabase project only: `bank_accounts`, `transactions`, `sync_outbox`, with Row Level Security enabled on all three and money as bigint Rial. Keep the schema reproducible as a migration file in the repo. | Done | 2026-12-10 | Tables created and verified in Paradise-Flutter (ref rswkfachflzbpzzhhesg) 2026-12-10; migration supabase/migrations/20261210000001_core_schema.sql. RLS enabled with deliberately NO permissive policies; the write path is the deployed sync-ingest Edge Function (D-012, migration 20261210000002_rls_and_sync.sql adds balance_rial >= 0 and amount_rial <> 0). End-to-end verified 2026-12-10 |
| R-025 | The release workflow passes the Supabase URL and anon key to both builds as `--dart-define` values from the GitHub Actions secrets SUPABASE_URL and SUPABASE_ANON_KEY, so release builds can connect to Supabase. No secret is ever printed or committed. | Done | 2026-12-10 | Secrets set 2026-12-10 (names verified); workflow updated 2026-12-10 (D-013); proven only when the first release run succeeds |
| R-026 | Build the first release v0.1.0: tag v0.1.0, let the release workflow run, and publish ONLY paradise-0.1.0-windows-portable-x64.zip and paradise-0.1.0-android-armv8.apk. | Done | 2026-12-10 | Published 2026-12-10: https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v0.1.0, run 48410573541, all three jobs succeeded. First attempt failed on the Windows `unzip` problem, fixed by adding Git usr/bin to PATH (D-013) |
| R-027 | Later versions of the app must install OVER the previous version without any problem (in-place upgrade, no uninstall, no data loss). Android: one fixed package name (com.paradise.paradise), every APK signed with the SAME release signing key stored as GitHub Actions secrets, versionCode +1 on every release, versionName from the tag. Windows Portable: the zip unpacks over the previous folder without wiping user data — user data lives OUTSIDE the app folder (for example %APPDATA%/Paradise). Local data migrates forward with a schema version and is never dropped on upgrade. The release workflow fails the build if versionCode did not increase vs the previous tag. | In progress | 2026-12-10 | Built 2026-12-10 (D-014): keystore created and stored as 4 GitHub Actions secrets, signing wired in build.gradle.kts, versionCode check in the workflow, pubspec 0.1.0+1, data directory in lib/storage/paradise_paths.dart, schema migrations in lib/storage/local_schema.dart with 6 tests, upgrade rules in README.md. Proven only when v0.1.0 and the next release both install cleanly |

## 3. Appearance and user interface

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-009 | Persian right-to-left (RTL) interface, Jalali dates, and Persian digits. | Planned | 2026-12-10 | Follow docs/PERSIAN_RTL.md |
| R-010 | Design follows the old Paradise palette R-207: dark emerald and antique gold on warm stone neutrals, no blue. Dastkhat font. | Planned | 2026-12-10 | Dark-theme hex values in the SMS port are approximations; verify before shipping. Dastkhat font file not bundled yet |

## 4. Features and behavior

| ID | Requirement | Status | Date | Notes |
|---|---|---|---|---|
| R-011 | Android reads bank SMS through the native channel `paradise/android/sms` and applies them to the ledger. | Planned | 2026-12-10 | Channel code ported; not yet wired into the app |
| R-012 | The bank is detected from the SMS body (message text) alone. The sender may be empty and must never be required. | Planned | 2026-12-10 | Verified on 39 SMS Pack samples with empty sender |
| R-013 | Money is stored as Rial (whole numbers, bigint in the database). Money is displayed as Toman, truncated toward zero, never rounded. 1 Toman = 10 Rial. | Planned | 2026-12-10 | Binding rule; see AGENTS.md section 10 |
| R-014 | PIN authentication to open the app (as in the old Paradise). | Planned | 2026-12-10 | |
| R-015 | Properties module: manage real estate properties. | Planned | 2026-12-10 | |
| R-016 | Transactions and accounting modules: record, list and report income, expenses and transfers. | Planned | 2026-12-10 | |
| R-017 | Sync and sharing: the Android phone is the SMS source; Windows sees the same data through Supabase sync. Public sharing as in the old Paradise. | Planned | 2026-12-10 | Windows cannot read SMS itself (D-007) |
| R-019 | Fully offline-first: the app must run completely offline with no problem. It opens offline immediately and never waits for Supabase at startup (R-028). When the internet connects, it goes online and automatically uploads the data to Supabase (auto-sync): the background connect retries with a growing backoff until it succeeds at the first opportunity, and then the sync outbox is uploaded. There is no manual sync button. | In progress | 2026-12-10 | Extends R-008: local-first with a sync outbox, automatic upload on reconnect (D-008). Uploader now calls the deployed sync-ingest Edge Function (D-012), verified end-to-end 2026-12-10. Background connect with retry backoff built 2026-12-10 (D-015). Automatic trigger and persistent on-disk outbox still missing |
| R-020 | The app sends notifications to the user and always runs in the background. | Planned | 2026-12-10 | Background/foreground service is Planned, not built yet (D-008) |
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

## Change log

Every change of mind goes here, newest first, like this:
`YYYY-MM-DD: R-XXX (old request) replaced by R-YYY (new request). Reason: ...`

- [none yet]

## Open questions for the owner

Things the assistant isn't sure about and needs to ask me before recording or building.

- Confirm the Kotlin package name `com.paradise.paradise` for the Android SMS channel, or give the correct one.
