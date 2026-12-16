# Paradise-Flutter

This is the front page of the project. It says what the project is, why it exists and how to run it. It's written in English only, and I try to keep it short and accurate.

---

## What is this project?

Paradise-Flutter is a rewrite of Paradise (formerly MIZAN) in Dart and Flutter. Paradise is a Persian-first, offline-first real estate management and accounting app for a single owner. Its main feature is reading bank SMS messages on Android, detecting the bank, creating in-app cards matching the bank account, and professionally managing the resulting transactions.

## Goal

Rebuild Paradise as a modern Flutter app that runs on Android and Windows, reads bank SMS on Android, stores money exactly, and works offline first — while keeping the live web version (the old Paradise project) untouched until the new app is ready.

## Who is it for?

The single owner of Paradise: a real estate manager who tracks properties, transactions and bank accounts in Persian, mostly on an Android phone, with a Windows computer as a second screen.

## Current status

The live status is in `STATUS.md`. In one line: v1.9.17 published 2026-12-16 — https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v1.9.17 (Windows Portable x64 zip + Android APK ARMv8, versionCode 36); `flutter analyze` 0 errors and the full Flutter + Deno test suites pass in CI (exact counts: the `flutter test` / `deno test` run output is the only authority — headline numbers in docs drifted before, 1099 vs 1095, so none is quoted here; count declarations plus loop expansion only as a cross-check). It ships the R-368 Assets section UI/UX redo (fixed unit per asset kind with live preview form, proportional share-bar composition chart, no floating add button over the chart, bank-tab all-accounts total, rate high/low dates), superseding v1.9.16 (R-367 stuck pending-sync fix). No newer release is built until the owner says so.

## How to run it

You need the Flutter SDK installed.

1. Install the Flutter SDK and make sure `flutter doctor` reports no blocking problems. Flutter 3.50.2 or newer is required (see `pubspec.yaml`).
2. Copy `.env.json.example` to `.env.json` and fill in the real Supabase URL and anon key of the Paradise-Flutter project. Never commit the real `.env.json` file. Run with `flutter run --dart-define-from-file=.env.json` (or `flutter run -d windows` / `-d android` with the same flag). The app reads the two values from `--dart-define` only (R-315): there is no `.env` file loading and no flutter_dotenv — the old `.env` flow silently left the app offline. In CI and releases the same two values come from the GitHub Actions secrets `SUPABASE_URL` and `SUPABASE_ANON_KEY` as `--dart-define` values.
3. Run `flutter pub get` to install dependencies.
4. Run `flutter run --dart-define-from-file=.env.json` to start the app. Use `flutter run -d windows` on Windows or `flutter run -d android` on Android (with the same `--dart-define-from-file=.env.json` flag).
5. To run the test suite: `flutter test` (most test files import flutter_test, so `dart test` cannot run them). Edge Functions: `cd supabase/functions && deno test --allow-all .` with the pinned Deno 2.9.9.

## Upgrading to a new version (R-027)

A new version always installs OVER the previous one. Never uninstall first, and never delete user data to upgrade.

- **Android:** install the new APK over the old app. This works because the package name never changes (`com.paradise.paradise`), every APK is signed with the same release key, and `versionCode` goes up by 1 on every release. If any of the three changes, Android refuses the update.
- **Windows Portable:** unpack the new zip over the previous folder. User data is NOT inside that folder: it lives in the platform app-data directory (on Windows, under `%APPDATA%`, for example `%APPDATA%\Paradise` — see `lib/storage/paradise_paths.dart`). Replacing the portable folder never deletes it.
- **Local data:** stored local data carries a schema version (`lib/storage/local_schema.dart`). A newer app migrates it forward step by step and never drops tables or deletes stored rows. Data written by a newer app version than the one being installed is refused rather than opened, so it cannot be corrupted.
- **Database (Supabase):** schema changes ship only as numbered migrations under `supabase/migrations/`. Migrations only add things; they never drop a table or a column — with one owner-approved exception: `20261211000001_drop_people.sql` dropped the `people` table (R-265 cleanup), which was empty, referenced by nothing, and backed up first. That exception does not change the rule for future migrations.

## Project structure

```
Paradise-flutter/
├── AGENTS.md        Rules for AI assistants
├── CLAUDE.md        Points to AGENTS.md
├── README.md        This file
├── REQUIREMENTS.md  What the owner has asked for
├── STATUS.md        Where the project is now
├── DECISIONS.md     Important choices and reasons
├── ROADMAP.md       Planned work
├── .env.json.example Fake example settings (copy to .env.json and fill in real values)
├── docs/            Guides (PERSIAN_RTL.md, DESIGN_SYSTEM.md) + share/ public page
├── lib/             Dart source code
│   ├── sms/         SMS parsing and bank detection
│   ├── accounting/  Ledger, accounts and money rules
│   ├── phase5/      Properties, deals, obligations, assets, TGJU prices
│   ├── reports/     Excel report export
│   ├── supabase/    Supabase client, bootstrap after the permission gate, outbox upload
│   ├── auth/        PIN authentication (setup/lock screens, salted PBKDF2 hash)
│   ├── sync/        Sync outbox queue model, persistent store, payloads, upload trigger
│   ├── storage/     User-data location and local schema migrations
│   ├── background/  Background service (Android foreground service)
│   ├── notifications/ Local notifications (new transaction, sync problem)
│   ├── permissions/ Permission gate (four permissions, in order)
│   ├── ui/          Theme, formatting and shared widgets
│   └── pages/       App screens
├── supabase/
│   ├── migrations/  Database migrations for the new Paradise-Flutter project
│   └── functions/   Edge Functions (device-proof authenticated; public-share is the one public read)
├── test/            Flutter tests (run with `flutter test`, not `dart test`)
├── android/         Android app code, including the SMS channel
├── windows/         Windows portable runner
└── .github/workflows/  GitHub Actions CI + release workflows
```

## Where to find things

| If you want to know... | Read |
|---|---|
| The rules for working on this project | `AGENTS.md` |
| What was requested | `REQUIREMENTS.md` |
| What is done and what is next | `STATUS.md` |
| Why something was built a certain way | `DECISIONS.md` |
| What is planned for the future | `ROADMAP.md` |
| How to add Persian and right-to-left support | `docs/PERSIAN_RTL.md` |
