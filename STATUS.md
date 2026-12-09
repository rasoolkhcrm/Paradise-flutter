# STATUS.md: Where the project is right now

This is a live snapshot of the project. Anyone who reads it, human or AI, should quickly understand what's been done, what's happening now and what comes next. It's the most useful file when I switch from one assistant to another, so it gets updated at the end of every work session. It's written in English only.

Last updated: 2026-12-10
Updated by: PØKI (Muse)

---

## In one line

Released: v0.1.1 is published on GitHub with exactly the two assets (Windows Portable x64 zip and Android APK ARMv8). It fixes the v0.1.0 hang the owner reported: the app now opens offline immediately after the permission gate (no loading screen, no waiting for Supabase at startup) and connects to Supabase in the background with retry; the sync write path is live (Edge Function sync-ingest deployed and verified end-to-end), GitHub Actions secrets are set, the release signing key and versionCode check are in place, and Flutter 3.50.2 verifies the app on this VM: analyze 0 errors, test 113/113 passed.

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
- Secure sync write path built and deployed (R-019, R-023, D-012): Edge Function `sync-ingest` (`supabase/functions/sync-ingest/`) is the only write path into the financial tables; migration `20261210000002_rls_and_sync.sql` applied (balance_rial >= 0, amount_rial <> 0, still zero RLS policies, anon still closed). Deployed via the Management API deploy endpoint on 2026-12-10 (ACTIVE, version 2, verify_jwt true). End-to-end verified: valid entry applied, re-sent entry skipped (200, skipped 1 — a duplicate-handling bug found by the test and fixed), invalid entry rejected with 400 and nothing applied, direct anon insert still rejected by RLS; test rows deleted afterwards, tables empty again. No custom secret was needed: Supabase injects SUPABASE_SERVICE_ROLE_KEY into Edge Functions automatically (the `SUPABASE_` prefix is reserved, Management API returns 400 for it).
- GitHub Actions secrets set 2026-12-10 (names verified, values never printed or committed): SUPABASE_URL, SUPABASE_ANON_KEY, ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD
- Release workflow updated (R-005, R-025, D-013): both builds pass Supabase `--dart-define` values from secrets and use Flutter 3.50.2; Android and Windows platform runners generated with `flutter create` (the repo previously had no runnable app); SMS channel moved into the Android source set and wired into MainActivity; SMS permissions merged into the real AndroidManifest.xml
- In-place upgrade support built (R-027, D-014): one fixed package name `com.paradise.paradise`; one release keystore created 2026-12-10 (RSA 2048, PKCS12 via openssl — no JDK on this VM), stored only as GitHub Actions secrets, restored by the workflow before the Android build, release signing in `android/app/build.gradle.kts` (debug fallback locally); `versionCode` starts at 1 for v0.1.0 (`pubspec.yaml` 0.1.0+1) and the workflow fails the build if it did not increase vs the previous tag; user data lives outside the app folder (`lib/storage/paradise_paths.dart`, %APPDATA% on Windows); local schema-version migrations (`lib/storage/local_schema.dart`, version 1) with tests; README documents the upgrade rules
- Flutter re-verified after all of the above on 2026-12-10: `flutter analyze --no-fatal-infos` 0 errors and 0 warnings, `flutter test` 110/110 passed (104 SMS/ledger tests + 6 new local-schema migration tests)

- First release v0.1.0 (R-026): PUBLISHED 2026-12-10 — release https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v0.1.0 with exactly two assets: paradise-0.1.0-windows-portable-x64.zip (12,631,087 bytes) and paradise-0.1.0-android-armv8.apk (18,982,513 bytes). Workflow run 48410573541: all three jobs succeeded (build-windows, build-android, release). The first attempt (run 48409376146) failed in the Windows job at "Set up Flutter" (`unzip: command not found`); fixed by adding Git usr/bin to PATH, tag recreated at the fixed commit.
- Offline-open fix released as v0.1.1 (R-028, D-015): the owner reported on v0.1.0 that after confirming auto-start the app showed only a bare loading spinner forever. Cause verified in code: SupabaseBootstrap awaited Supabase.initialize() with no timeout and it hung on a slow/blocked network. The app now opens offline immediately (bootstrap shows the child on the first frame, no loading screen, no await at startup) and connects to Supabase in the background with retry backoff (5s, 15s, 30s, 60s, 120s) until it connects, then uploads the sync outbox; the retry timer is cancelled on dispose. SupabaseService keeps 8-second timeouts, the permission check has a 10-second timeout, the SMS re-scan has an 8-second timeout, and the duplicate "Open settings" button on the gate screen was removed. 3 new widget tests prove the child shows immediately with a hanging initialize and that a failing initialize is retried until it connects. Release v0.1.1 (pubspec 0.1.1+2, versionCode 2) PUBLISHED 2026-12-10: https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v0.1.1, run 48414979429, all three jobs succeeded, exactly two assets (paradise-0.1.1-windows-portable-x64.zip, 12,633,536 bytes; paradise-0.1.1-android-armv8.apk, 18,982,517 bytes).

## In progress

- Sync outbox upload (R-019): the write path is deployed and verified end-to-end, but the automatic upload trigger and the persistent (on-disk) outbox are not built yet — the queue is still in-memory
- Background service (R-020): stub only in lib/background/background_service.dart, platform work not built yet
- PIN / owner authentication (R-014, D-012): not built yet — the sync-ingest function currently trusts any caller with a valid anon-key JWT

## Next step (one clear action)

Install the v0.1.1 APK over the v0.1.0 install (no uninstall) to confirm the hang is gone and the in-place upgrade works, then start the next phase: PIN authentication (R-014).

## Known problems and risks

| Problem | Impact | Related requirement |
|---|---|---|
| `flutter analyze` exits 1 with the default fatal-infos setting (47 info-level issues remain: 36 relative imports, 10 `deprecated_member_use` including Flutter 3.50 deprecating `package:flutter/material.dart` and supabase_flutter deprecating `anonKey` in favour of `publishableKey`, 1 `prefer_final_locals`); `flutter analyze --no-fatal-infos` exits 0 | No errors or warnings, but the plain analyze command reports a failure exit code and the deprecations will need a migration later | R-002, R-022 |
| Android SDK not installed on this VM | No Android APK build has run yet; the release workflow builds Android on GitHub Actions instead | R-003, R-005 |
| Linux desktop toolchain missing (clang++, ninja, GTK 3.0 dev) | No Linux desktop build on this VM | R-003 |
| Repo is PUBLIC (D-011) | Any secret committed by mistake would be visible to everyone; every push must be checked for secrets first | R-024 |
| The sync-ingest function trusts any caller with a valid anon-key JWT until PIN/auth exists (D-012) | Anyone holding the anon key could call the function; the strict payload validation still applies, but there is no per-owner authentication yet | R-014, R-019 |
| Release signing key and passwords exist only as GitHub Actions secrets (and one local 0600 keystore file, gitignored) | If the secrets were deleted, no new APK could be signed with the same key and Android would refuse updates; never rotate the key (D-014) | R-027 |
| First release build succeeded 2026-12-10 (run 48410573541) | Both builds and the release job passed; the two assets are published | R-005, R-026 |
| Dastkhat font file not bundled yet | The app falls back to a default font until the font file is added | R-010 |
| BUG (owner report 2026-12-10, v0.1.0): after confirming auto-start in the permission gate, the app showed only a bare loading spinner forever. Cause verified in code: `SupabaseBootstrap` awaited `Supabase.initialize()` with no timeout, and it can hang indefinitely on a slow/blocked network. FIXED in v0.1.1 (D-015): the app opens offline immediately with no loading screen and connects in the background with retry backoff (5s–120s), plus 8-second service timeouts, a 10-second permission-check timeout, an 8-second SMS re-scan timeout, and the duplicate settings button removed | Fixed in v0.1.1 — install it over v0.1.0 (no uninstall) to confirm on the phone | R-019, R-021, R-028 |
| Dark-theme hex values in the SMS port are approximations | Dark mode must be verified against the old Paradise styles before shipping | R-010 |
| Background service not built yet | The app cannot stay alive in the background or send notifications until the Android foreground service is built | R-020 |
| Auto-start cannot be verified by code | It is a manufacturer setting the owner must enable manually; the gate counts it only when the owner confirms it | R-021 |

## Waiting on the owner

Questions or approvals I need to give before work can continue.

- None right now. The owner approved continuing on 2026-12-10 (RLS/Edge Function write path, GitHub Actions secrets, release workflow changes, first release) and added the in-place upgrade requirement (R-027) in the same session.

## How to run / test right now

Flutter SDK 3.50.2 is installed on this VM at ~/flutter (run it with `TAR_OPTIONS="--no-same-owner"` set, because the shell runs as root). `flutter analyze --no-fatal-infos` (0 errors, 0 warnings), `flutter test` (113/113 passed, including 3 new Supabase bootstrap timeout/retry tests), then `flutter run -d windows` or `flutter run -d android` (Android needs the Android SDK, not installed here). Pure Dart logic tests: `dart test test/` with the Dart SDK at ~/dart-sdk-full.

## Session log

Newest first, one short entry per session.

- 2026-12-10 PØKI: Release v0.1.1 PUBLISHED — fixes the post-permission-gate hang the owner reported on v0.1.0. Run 48414979429: build-windows, build-android and release all succeeded; release https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v0.1.1 has exactly the two assets (paradise-0.1.1-windows-portable-x64.zip, 12,633,536 bytes; paradise-0.1.1-android-armv8.apk, 18,982,517 bytes). App opens offline immediately, background Supabase connect retries with backoff until it connects and then uploads the outbox; `flutter analyze --no-fatal-infos` 0 errors, `flutter test` 113/113 passed.
- 2026-12-10 PØKI: Sync write path, secrets, signing and upgrade rules — Edge Function sync-ingest deployed via the Management API deploy endpoint (ACTIVE v2, verify_jwt true) and verified end-to-end (valid applied, re-send skipped, invalid 400, anon insert still rejected; duplicate-handling bug found and fixed); GitHub Actions secrets set (SUPABASE_URL, SUPABASE_ANON_KEY, 4 Android signing secrets); release workflow updated with dart-define values, Flutter 3.50.2 and Android/Windows runners; release keystore created (PKCS12) with versionCode check; local schema migrations added; `flutter analyze` 0 errors, `flutter test` 110/110 passed. First release v0.1.0 ready to tag.
- 2026-12-10 PØKI: First release v0.1.0 PUBLISHED — first run (48409376146) failed in the Windows job at "Set up Flutter" (`unzip: command not found`, exit 127); fixed by adding Git usr/bin to PATH, tag recreated at the fixed commit. Second run (48410573541) succeeded: build-windows, build-android and release all passed; release https://github.com/rasoolkhcrm/Paradise-flutter/releases/tag/v0.1.0 has exactly the two assets (paradise-0.1.0-windows-portable-x64.zip, 12,631,087 bytes; paradise-0.1.0-android-armv8.apk, 18,982,513 bytes).
- 2026-12-10 PØKI: First release run failed, fix applied — tag v0.1.0 pushed, run 48409376146 failed: build-android succeeded (keystore restore, versionCode check and APK build all work), build-windows failed at "Set up Flutter" (`setup.sh: line 54: unzip: command not found`, exit 127; the windows-latest runner's Git Bash has no unzip on PATH). Fixed by adding `C:\Program Files\Git\usr\bin` (which ships unzip.exe) to PATH before the Flutter setup step. Tag v0.1.0 to be recreated at the fixed commit and the run repeated; no release was published.
- 2026-12-10 PØKI: Flutter verification — Flutter 3.50.2 installed at ~/flutter; `flutter analyze` 0 errors and 0 warnings (47 info-level issues) and `flutter test` 104/104 passed, verified again by hand; fixed the 8 analyze errors (pubspec fonts key, String.fromEnvironment, CardThemeData, duplicate isFaLocale); pushed the Supabase wiring, core schema migration and docs to GitHub after a final secret check and verified the pushed files.
- 2026-12-10 PØKI: Supabase wiring phase — anon key fetched for the new project only and written to the local .env file (never printed or committed); core schema applied and verified in Paradise-Flutter only (bank_accounts, transactions, sync_outbox, RLS on); Supabase wired into the app after the permission gate; repo made PUBLIC by the owner (verified) and recorded as R-024/D-011 with a full secret scan (only .env holds a key); found that the release workflow has no Supabase dart-define values, so release builds would run offline-only until the workflow is updated with owner approval.
- 2026-12-10 PØKI: End of session — pushed everything to rasoolkhcrm/Paradise-flutter and verified all 38 files on GitHub by listing every folder; REQUIREMENTS.md checked against the real repo (R-005 workflow uploaded but never run, R-007 pushed and verified).
- 2026-12-10 PØKI: Recorded the owner's exact four-permission list (Notifications, SMS, Ignore battery optimization, Auto start, in that order) in R-021, D-008 and the permission gate; auto-start is a manual manufacturer setting, counted only on the owner's confirmation.
- 2026-12-10 PØKI: Recorded the owner's new requirements first (R-019 fully offline-first with auto-sync, R-020 background service and notifications, R-021 permission gate), added Phase 3 and D-008, and added the sync outbox design note, background service stub and permission gate in main.dart.
- 2026-12-10 PØKI: Set up the documentation system for Paradise-Flutter and recorded the SMS engine port (104/104 tests passed) in REQUIREMENTS, DECISIONS and ROADMAP.
