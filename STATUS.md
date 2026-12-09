# STATUS.md: Where the project is right now

This is a live snapshot of the project. Anyone who reads it, human or AI, should quickly understand what's been done, what's happening now and what comes next. It's the most useful file when I switch from one assistant to another, so it gets updated at the end of every work session. It's written in English only.

Last updated: 2026-12-10
Updated by: PØKI (Muse)

---

## In one line

Building: documentation system done, SMS engine logic ported and tested, Flutter skeleton and release workflow in progress.

## Current phase

Building

## Done

- Documentation system set up (README, AGENTS, REQUIREMENTS, STATUS, DECISIONS, ROADMAP, docs/PERSIAN_RTL.md, .gitignore, .env.example)
- SMS engine logic ported from the Locket SMS Engine into Dart (parser, bank detector, ledger, Paradise UI)
- 104/104 Dart tests passed, including 39/39 SMS Pack samples detected from the message body alone with an empty sender

## In progress

- Flutter app skeleton (package name `paradise`, folders lib/sms, lib/accounting, lib/ui, lib/pages, test/, android/)
- GitHub Actions release workflow (only Windows Portable x64 and Android APK ARMv8, version in filename)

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

## Waiting on the owner

Questions or approvals I need to give before work can continue.

- Database password for the new Supabase project Paradise-Flutter.
- Confirm the Kotlin package name `com.paradise.paradise`, or give the correct one.

## How to run / test right now

Not runnable yet on this VM: the Flutter SDK is not installed here. Once it is: `flutter pub get`, then `flutter run -d windows` or `flutter run -d android`. Pure Dart logic tests: `dart test test/` if a Dart SDK is present.

## Session log

Newest first, one short entry per session.

- 2026-12-10 PØKI: Set up the documentation system for Paradise-Flutter and recorded the SMS engine port (104/104 tests passed) in REQUIREMENTS, DECISIONS and ROADMAP.
