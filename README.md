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

The live status is in `STATUS.md`. In one line: Building — documentation system done, SMS engine logic ported and tested, Supabase project and core schema created, Supabase wired into the app, Flutter compile in progress.

## How to run it

You need the Flutter SDK installed. (Note: the Flutter SDK was not installed on the VM used to set up this project, so the app has not been built or run yet.)

1. Install the Flutter SDK and make sure `flutter doctor` reports no blocking problems.
2. Copy `.env.example` to `.env` and fill in the real Supabase URL and anon key of the Paradise-Flutter project. Never commit the real `.env` file. In CI, the same two values come from the GitHub Actions secrets `SUPABASE_URL` and `SUPABASE_ANON_KEY` as `--dart-define` values.
3. Run `flutter pub get` to install dependencies.
4. Run `flutter run` to start the app. Use `flutter run -d windows` on Windows or `flutter run -d android` on Android.
5. To run the pure Dart logic tests only (no Flutter SDK needed beyond the Dart SDK): `dart test test/`.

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
├── .env.example     Fake example settings (copy to .env and fill in real values)
├── docs/            Guides, including PERSIAN_RTL.md
├── lib/             Dart source code
│   ├── sms/         SMS parsing and bank detection
│   ├── accounting/  Ledger, accounts and money rules
│   ├── supabase/    Supabase client, bootstrap after the permission gate, outbox upload
│   ├── sync/        Sync outbox queue model
│   ├── background/  Background service (stub)
│   ├── permissions/ Permission gate (four permissions, in order)
│   ├── ui/          Theme, formatting and shared widgets
│   └── pages/       App screens
├── supabase/migrations/  Database migrations for the new Paradise-Flutter project
├── test/            Dart tests (SMS engine, ledger)
├── android/         Android app code, including the SMS channel
└── .github/workflows/  GitHub Actions release workflow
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
