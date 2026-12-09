# STATUS.md: Where the project is right now

This is a live snapshot of the project. Anyone who reads it, human or AI, should quickly understand what's been done, what's happening now and what comes next. It's the most useful file when I switch from one assistant to another, so it gets updated at the end of every work session. It's written in English only.

Last updated: 2026-12-10
Updated by: PØKI (Muse)

---

## In one line

Building: docs, SMS engine, permission gate and release workflow are pushed to rasoolkhcrm/Paradise-flutter (now PUBLIC, verified); the new Supabase project Paradise-Flutter exists with the core schema, Supabase is wired into the app, and Flutter 3.50.2 verifies it on this VM: analyze 0 errors, test 104/104 passed.

## Current phase

Building

## Done

- Documentation system set up (README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP, docs/PERSIAN_RTL.md, .gitignore, .env.example)
- SMS engine logic ported from the Locket SMS Engine into Dart (parser, bank detector, ledger, Paradise UI)
- 104/104 Dart tests passed, including 39/39 SMS Pack samples detected from the message body alone with an empty sender
- All 38 project files pushed to rasoolkhcrm/Paradise-flutter (branch main) and verified on GitHub by listing every folder, including the release workflow (`.github/workflows/release.yml`)
- Offline-first, background and permission-gate requirements recorded (R-019, R-020, R-021), Phase 3 and D-008 added, sync outbox design note and background service stub written
- Permission gate updated to the owner's exact four permissions in order: Notifications, SMS, Ignore battery optimization, Auto start (manual manufacturer setting, counted only on the owner's confirmation)
- New Supabase project Paradise-Flutter created 2026-12-10 (ref rswkfachflzbpzzhhesg, eu-central-1, ACTIVE_HEALTHY, Postgres 17); old Paradise project untouched
- Core schema applied and verified in the new project only: bank_accounts, transactions, sync_outbox, RLS enabled on all three, money as bigint Rial (migration supabase/migrations/20261210000001_core_schema.sql)
- Supabase wired into the Flutter app (lib/supabase/): client loads URL and anon key from the local .env file or --dart-define, initializes only after the permission gate passes, app still opens offline if init fails; minimal outbox uploader written
- Repo made PUBLIC by the owner on 2026-12-10 to avoid GitHub Actions billing limits (verified private=false, visibility=public; R-007 superseded by R-024, D-011). Full secret scan of the repo on 2026-12-10: no anon key, service key, DB password or token anywhere in the files to be pushed — only the local .env file (gitignored, never pushed) holds a key; .env.example has fake values only
- Flutter 3.50.2 (stable) installed on this VM at ~/flutter with Dart 3.14.2; `flutter analyze` gives 0 errors and 0 warnings (47 info-level issues remain, see below) and `flutter test` passes 104/104. Fixes made for Flutter 3.50: empty `fonts:` key in pubspec.yaml, `String.fromEnvironment` not constant in lib/supabase/supabase_service.dart, `CardTheme` to `CardThemeData` in lib/ui/paradise_theme.dart, ambiguous duplicate `isFaLocale` hidden in the two pages' bank_detector imports

## In progress

- Supabase wiring + core schema + docs updates (R-006, R-022, R-023, R-024, D-009, D-010, D-011) — written locally, being pushed now after the Flutter verification and a final secret check
- GitHub Actions release workflow (only Windows Portable x64 and Android APK ARMv8, version in filename) — file uploaded, never run yet (no v* tag pushed)
- Sync outbox upload (R-019): minimal uploader written, uploads currently rejected by RLS by design until authenticated policies or an Edge Function write path are added
- Background service (R-020): stub only in lib/background/background_service.dart, platform work not built yet

## Next step (one clear action)

Add authenticated RLS policies (or an Edge Function write path) for the new project's tables so the outbox uploader can actually upload, then add the SUPABASE_URL and SUPABASE_ANON_KEY GitHub Actions secrets and --dart-define values to the release workflow (needs owner approval) and build the first release.

## Known problems and risks

| Problem | Impact | Related requirement |
|---|---|---|
| `flutter analyze` exits 1 with the default fatal-infos setting (47 info-level issues remain: 36 relative imports, 10 `deprecated_member_use` including Flutter 3.50 deprecating `package:flutter/material.dart` and supabase_flutter deprecating `anonKey` in favour of `publishableKey`, 1 `prefer_final_locals`); `flutter analyze --no-fatal-infos` exits 0 | No errors or warnings, but the plain analyze command reports a failure exit code and the deprecations will need a migration later | R-002, R-022 |
| Android SDK not installed on this VM | No Android APK build has run yet; the release workflow builds Android on GitHub Actions instead | R-003, R-005 |
| Linux desktop toolchain missing (clang++, ninja, GTK 3.0 dev) | No Linux desktop build on this VM | R-003 |
| Repo is PUBLIC (D-011) | Any secret committed by mistake would be visible to everyone; every push must be checked for secrets first | R-024 |
| Release workflow has no Supabase `--dart-define` values and no GitHub Actions secrets for them | A release build would start with no anon key and run offline-only until the workflow is updated (workflow changes need owner approval) | R-022 |
| RLS has no permissive policies yet (by design, D-010) | Anon-key outbox uploads are rejected and entries stay queued until authenticated policies or an Edge Function write path are added | R-019, R-023 |
| Kotlin package `com.paradise.paradise` is a guess, to confirm when wiring the SMS channel | The Android SMS channel may need a package rename | R-011 |
| Dastkhat font file not bundled yet | The app falls back to a default font until the font file is added | R-010 |
| Dark-theme hex values in the SMS port are approximations | Dark mode must be verified against the old Paradise styles before shipping | R-010 |
| Background service not built yet | The app cannot stay alive in the background or send notifications until the Android foreground service is built | R-020 |
| Auto-start cannot be verified by code | It is a manufacturer setting the owner must enable manually; the gate counts it only when the owner confirms it | R-021 |

## Waiting on the owner

Questions or approvals I need to give before work can continue.

- Confirm the Kotlin package name `com.paradise.paradise`, or give the correct one.
- Approval to add the SUPABASE_URL and SUPABASE_ANON_KEY GitHub Actions secrets and `--dart-define` values to the release workflow, so release builds can connect to Supabase (changing a workflow needs owner approval per AGENTS.md).

## How to run / test right now

Flutter SDK 3.50.2 is installed on this VM at ~/flutter (run it with `TAR_OPTIONS="--no-same-owner"` set, because the shell runs as root). `flutter analyze --no-fatal-infos` (0 errors, 0 warnings), `flutter test` (104/104 passed), then `flutter run -d windows` or `flutter run -d android` (Android needs the Android SDK, not installed here). Pure Dart logic tests: `dart test test/` with the Dart SDK at ~/dart-sdk-full.

## Session log

Newest first, one short entry per session.

- 2026-12-10 PØKI: Flutter verification — Flutter 3.50.2 installed at ~/flutter; `flutter analyze` 0 errors and 0 warnings (47 info-level issues) and `flutter test` 104/104 passed, verified again by hand; fixed the 8 analyze errors (pubspec fonts key, String.fromEnvironment, CardThemeData, duplicate isFaLocale); pushed the Supabase wiring, core schema migration and docs to GitHub after a final secret check and verified the pushed files.
- 2026-12-10 PØKI: Supabase wiring phase — anon key fetched for the new project only and written to the local .env file (never printed or committed); core schema applied and verified in Paradise-Flutter only (bank_accounts, transactions, sync_outbox, RLS on); Supabase wired into the app after the permission gate; repo made PUBLIC by the owner (verified) and recorded as R-024/D-011 with a full secret scan (only .env holds a key); found that the release workflow has no Supabase dart-define values, so release builds would run offline-only until the workflow is updated with owner approval.
- 2026-12-10 PØKI: End of session — pushed everything to rasoolkhcrm/Paradise-flutter and verified all 38 files on GitHub by listing every folder; REQUIREMENTS.md checked against the real repo (R-005 workflow uploaded but never run, R-007 pushed and verified).
- 2026-12-10 PØKI: Recorded the owner's exact four-permission list (Notifications, SMS, Ignore battery optimization, Auto start, in that order) in R-021, D-008 and the permission gate; auto-start is a manual manufacturer setting, counted only on the owner's confirmation.
- 2026-12-10 PØKI: Recorded the owner's new requirements first (R-019 fully offline-first with auto-sync, R-020 background service and notifications, R-021 permission gate), added Phase 3 and D-008, and added the sync outbox design note, background service stub and permission gate in main.dart.
- 2026-12-10 PØKI: Set up the documentation system for Paradise-Flutter and recorded the SMS engine port (104/104 tests passed) in REQUIREMENTS, DECISIONS and ROADMAP.
