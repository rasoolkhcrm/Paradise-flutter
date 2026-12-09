# STATUS.md: Where the project is right now

This is a live snapshot of the project. Anyone who reads it, human or AI, should quickly understand what's been done, what's happening now and what comes next. It's the most useful file when I switch from one assistant to another, so it gets updated at the end of every work session. It's written in English only.

Last updated: 2026-12-10
Updated by: PØKI (Muse)

---

## In one line

Building: docs, SMS engine, skeleton, permission gate (four permissions) and release workflow are pushed to rasoolkhcrm/Paradise-flutter and verified on GitHub; the app has not been compiled yet and the new Supabase project does not exist yet.

## Current phase

Building

## Done

- Documentation system set up (README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP, docs/PERSIAN_RTL.md, .gitignore, .env.example)
- SMS engine logic ported from the Locket SMS Engine into Dart (parser, bank detector, ledger, Paradise UI)
- 104/104 Dart tests passed, including 39/39 SMS Pack samples detected from the message body alone with an empty sender
- All 38 project files pushed to rasoolkhcrm/Paradise-flutter (branch main) and verified on GitHub by listing every folder, including the release workflow (`.github/workflows/release.yml`)
- Offline-first, background and permission-gate requirements recorded (R-019, R-020, R-021), Phase 3 and D-008 added, sync outbox design note and background service stub written
- Permission gate updated to the owner's exact four permissions in order: Notifications, SMS, Ignore battery optimization, Auto start (manual manufacturer setting, counted only on the owner's confirmation)

## In progress

- Flutter app skeleton (package name `paradise`, folders lib/sms, lib/accounting, lib/ui, lib/pages, lib/sync, lib/background, lib/permissions, test/, android/) — files uploaded, not yet compiled (no Flutter SDK on this VM)
- GitHub Actions release workflow (only Windows Portable x64 and Android APK ARMv8, version in filename) — file uploaded, never run yet (no v* tag pushed)
- Sync outbox design (R-019): outbox model in lib/sync/sync_outbox.dart, Supabase upload worker not built yet
- Background service (R-020): stub only in lib/background/background_service.dart, platform work not built yet

## Next step (one clear action)

Create the new Supabase project Paradise-Flutter (region eu-central-1) — this needs a database password from the owner.

## Known problems and risks

| Problem | Impact | Related requirement |
|---|---|---|
| Flutter/Android SDK not on this VM, so `flutter build`, `flutter analyze` and `flutter test` have not been run yet | The Flutter pages, theme, widgets and SMS channel code are not yet compiled | R-002, R-011 |
| Kotlin package `com.paradise.paradise` is a guess, to confirm when wiring the SMS channel | The Android SMS channel may need a package rename | R-011 |
| Dastkhat font file not bundled yet | The app falls back to a default font until the font file is added | R-010 |
| Supabase project not created yet | No backend or sync until it exists | R-006 |
| Dark-theme hex values in the SMS port are approximations | Dark mode must be verified against the old Paradise styles before shipping | R-010 |
| Background service not built yet | The app cannot stay alive in the background or send notifications until the Android foreground service is built | R-020 |
| Sync upload worker not built yet | Outbox entries queue up but nothing uploads to Supabase until the worker and the new Supabase project exist | R-019 |
| Auto-start cannot be verified by code | It is a manufacturer setting the owner must enable manually; the gate counts it only when the owner confirms it | R-021 |

## Waiting on the owner

Questions or approvals I need to give before work can continue.

- Database password for the new Supabase project Paradise-Flutter.
- Confirm the Kotlin package name `com.paradise.paradise`, or give the correct one.

## How to run / test right now

Not runnable yet on this VM: the Flutter SDK is not installed here. Once it is: `flutter pub get`, then `flutter run -d windows` or `flutter run -d android`. Pure Dart logic tests: `dart test test/` if a Dart SDK is present.

## Session log

Newest first, one short entry per session.

- 2026-12-10 PØKI: End of session — pushed everything to rasoolkhcrm/Paradise-flutter and verified all 38 files on GitHub by listing every folder; REQUIREMENTS.md checked against the real repo (R-005 workflow uploaded but never run, R-007 pushed and verified).
- 2026-12-10 PØKI: Recorded the owner's exact four-permission list (Notifications, SMS, Ignore battery optimization, Auto start, in that order) in R-021, D-008 and the permission gate; auto-start is a manual manufacturer setting, counted only on the owner's confirmation.
- 2026-12-10 PØKI: Recorded the owner's new requirements first (R-019 fully offline-first with auto-sync, R-020 background service and notifications, R-021 permission gate), added Phase 3 and D-008, and added the sync outbox design note, background service stub and permission gate in main.dart.
- 2026-12-10 PØKI: Set up the documentation system for Paradise-Flutter and recorded the SMS engine port (104/104 tests passed) in REQUIREMENTS, DECISIONS and ROADMAP.
