# DECISIONS.md: Important choices and why they were made

This file records the important technical and design decisions, with the reasons behind them. It helps a later assistant understand a choice instead of questioning it or quietly undoing it. Please add an entry whenever a meaningful choice is made. It's written in English only.

---

## Rules

- Never delete an entry. If a decision changes, mark the old one `Replaced by D-XXX` and add a new entry.
- Keep entries short: what was decided, why, and what else was considered.
- Link to the related requirement ID when there is one.

## Entry template

```
### D-XXX: [Short title]
- Date: YYYY-MM-DD
- Status: Active / Replaced by D-YYY
- Decision: [What was decided]
- Reason: [Why]
- Alternatives considered: [Other options and why they weren't chosen]
- Related requirements: [R-XXX, ...]
```

---

## Decisions

### D-001: All project content is written in English only
- Date: 2026-12-10
- Status: Active
- Decision: Project files, code comments and commit messages are in English. Requested app translations live only in translation files.
- Reason: It keeps the project consistent and easy for any AI assistant or tool I use to read.
- Alternatives considered: Mixed languages (rejected because it causes confusion between assistants).
- Related requirements: R-000

### D-002: Rewrite Paradise in Dart/Flutter
- Date: 2026-12-10
- Status: Active
- Decision: Rebuild Paradise as a new Dart/Flutter app (Paradise-Flutter) for Android and Windows, instead of continuing the old React web app.
- Reason: One code base for both Android and Windows; Flutter gives a native-feeling app on the phone, which is where bank SMS is read.
- Alternatives considered: Keep the React web app and add a separate Android app (rejected: two code bases to maintain); React Native (rejected: the owner chose Flutter).
- Related requirements: R-001, R-003

### D-003: New repo and new Supabase project; old project untouched
- Date: 2026-12-10
- Status: Active
- Decision: All new work goes into the new private GitHub repo rasoolkhcrm/Paradise-flutter (branch main) and a new Supabase project named Paradise-Flutter (region eu-central-1). The old repo rasoolkhcrm/Paradise and the old Supabase project stay untouched.
- Reason: The live Paradise app must keep working while the rewrite is built; a clean start avoids breaking production data.
- Alternatives considered: Rewrite inside the old repo and project (rejected: too risky for the live app).
- Related requirements: R-006, R-007, R-018

### D-004: Money stored as Rial, displayed as Toman truncated toward zero
- Date: 2026-12-10
- Status: Active
- Decision: All money is stored as whole Rial (bigint in the database). 1 Toman = 10 Rial. Money shown on screen is divided by 10 and truncated toward zero — never rounded. Display values never feed back into calculations.
- Reason: Storing Rial keeps every amount exact; storing Toman would lose the Rial remainder (for example a balance of 21,775,398 Rial). Truncation matches the old Paradise rule.
- Alternatives considered: Store Toman and divide at parse time (rejected: loses the remainder, as the Locket engine did).
- Related requirements: R-013

### D-005: SMS engine simplified from the Locket engine
- Date: 2026-12-10
- Status: Active
- Decision: Port the SMS parsing, bank detection and ledger logic from the Locket SMS Engine v0.15.0, keeping the logic verbatim, but rewrite the UI with Paradise components, rename the native channel to `paradise/android/sms`, and store Rial instead of Toman.
- Reason: The Locket engine's parsing and ledger logic was already tested; only its storage choice and design system did not fit Paradise.
- Alternatives considered: Write a new parser from scratch (rejected: more work, more risk, and the SMS Pack samples already proved the ported logic).
- Related requirements: R-002, R-011, R-012, R-013

### D-006: Releases contain only two artifacts
- Date: 2026-12-10
- Status: Active
- Decision: GitHub Actions releases publish ONLY Windows Portable x64 and Android APK ARMv8, with the version in the filename. No other artifacts.
- Reason: The owner uses exactly these two: a portable Windows app (no installer) and an Android phone app. Fewer artifacts means fewer mistakes.
- Alternatives considered: Add a Windows installer or an Android App Bundle (rejected: the owner did not ask for them).
- Related requirements: R-005

### D-007: Windows cannot read SMS; Android is the SMS source
- Date: 2026-12-10
- Status: Active
- Decision: SMS reading and bank detection stay on Android. Windows sees the same data through Supabase sync; the Android phone remains the SMS source.
- Reason: Windows has no access to phone SMS. Syncing through Supabase is the only way Windows can see bank transactions.
- Alternatives considered: Read SMS on Windows some other way (rejected: not possible without the phone).
- Related requirements: R-011, R-017

### D-008: Offline-first with a sync outbox, background service, and a permission gate
- Date: 2026-12-10
- Status: Active
- Decision: The app is local-first. Every local change is written to local storage and also queued in a sync outbox; when the internet connects, the outbox uploads itself to Supabase automatically, with no manual sync button. The app runs in the background (Android foreground service) and sends notifications. No SMS scanning, sync, or background work starts until the owner has granted ALL four required permissions, in this exact order: (1) Notifications, (2) SMS (READ_SMS + RECEIVE_SMS), (3) Ignore battery optimization (REQUEST_IGNORE_BATTERY_OPTIMIZATIONS), (4) Auto start (manufacturer auto-start / allow background start). A permission gate at the app entry point enforces this, checking and requesting them one by one in that order. Auto-start has no runtime permission dialog: it is a manufacturer setting the owner enables manually, and the gate counts it only when the owner confirms it.
- Reason: The owner needs the app to work with no internet at all, never lose a bank transaction, and always stay active — a missed SMS or a stopped service means a wrong balance.
- Alternatives considered: Manual sync button (rejected: the owner asked for automatic upload); sync only when the app is open (rejected: the app must always run in the background); start SMS reading with partial permissions (rejected: the owner said all permissions are required before any work starts).
- Related requirements: R-008, R-019, R-020, R-021

### D-009: Supabase wiring — client in the app, init after the permission gate
- Date: 2026-12-10
- Status: Active
- Decision: Use the `supabase_flutter` package. The project URL and anon key are loaded from a local `.env` file (never committed) or from `--dart-define` values supplied by GitHub Actions secrets in CI. Supabase is initialized in `lib/supabase/supabase_bootstrap.dart`, mounted only inside the PermissionGate, so no sync ever starts before all four permissions are granted. If initialization fails (no internet or no key), the app still opens and works fully offline.
- Reason: The anon key is a publishable key but must still never sit in committed code; `.env` plus dart-define keeps it out of the repo while letting CI build without a checked-in file. Initializing after the gate keeps the R-021 rule true for sync as well as for SMS.
- Alternatives considered: Hard-code the URL and key in Dart (rejected: the key would be committed); initialize Supabase in `main()` before the gate (rejected: sync could start before permissions).
- Related requirements: R-006, R-019, R-021, R-022

### D-010: Core schema — three tables, RLS on, no permissive policies yet
- Date: 2026-12-10
- Status: Active
- Decision: The new Paradise-Flutter project has three core tables: `bank_accounts` (bank_name, account_number_last4, balance_rial bigint), `transactions` (bank_account_id, amount_rial bigint, balance_rial bigint, direction in/out, sms_hash unique), and `sync_outbox` (entity, entity_id, payload jsonb, status pending/uploaded/failed). Row Level Security is enabled on all three, with deliberately NO permissive policies yet. The schema is stored as migration `supabase/migrations/20261210000001_core_schema.sql` so it is reproducible.
- Reason: A minimal core is enough to start syncing bank data; everything else (properties, PIN, accounting) gets its own migration later. RLS with no policies is the secure default — the anon key cannot read or write financial data until authenticated policies or an Edge Function write path are added. This matches the old Paradise rule of no direct client writes to financial data.
- Alternatives considered: Permissive "allow all" policies so the first upload works immediately (rejected: it would expose financial data to anyone with the anon key); copying the old project's 90+ tables now (rejected: too much at once, and the old schema is being simplified).
- Related requirements: R-006, R-013, R-019, R-023

### D-011: Repo is public to avoid GitHub Actions billing limits
- Date: 2026-12-10
- Status: Active
- Decision: The repo rasoolkhcrm/Paradise-flutter is PUBLIC (changed from private by the owner on 2026-12-10, verified private=false, visibility=public), so GitHub Actions minutes are free and there is no billing problem.
- Reason: A private repo has limited free Actions minutes; the owner asked for the change so releases do not cost anything.
- Alternatives considered: Keep the repo private and pay for Actions minutes (rejected by the owner).
- Consequence (binding): because the repo is public, NO real secret may ever be committed to it — no anon key, no service key, no DB password, no token. Only `.env.example` with fake values. Real keys live in the local `.env` file (gitignored, never pushed) and in GitHub Actions secrets for CI. Every push must be checked for secrets first.
- Related requirements: R-007, R-024

### D-012: Edge Function sync-ingest is the only write path; anon stays closed
- Date: 2026-12-10
- Status: Replaced by D-033
- Decision: (see D-033 — the write path is unchanged; only the authentication changed: every protected function now requires a device proof derived from the owner's PIN, so the anon JWT alone is no longer enough.)
- Related requirements: R-006, R-008, R-013, R-019, R-023

### D-013: Release workflow passes Supabase values and builds on Flutter 3.50.2
- Date: 2026-12-10
- Status: Active
- Decision: The release workflow (`.github/workflows/release.yml`) passes `--dart-define=SUPABASE_URL=${{ secrets.SUPABASE_URL }} --dart-define=SUPABASE_ANON_KEY=${{ secrets.SUPABASE_ANON_KEY }}` to both the Windows and Android builds, using the GitHub Actions secrets SUPABASE_URL and SUPABASE_ANON_KEY (set 2026-12-10, names verified, values never printed or committed). Both jobs use Flutter 3.50.2 (stable), the version verified locally on this VM (`flutter analyze` 0 errors, `flutter test` 104/104 at the time), instead of the 3.27.0 from the first workflow version. The Android and Windows platform runners (`android/`, `windows/`) were generated with `flutter create` on 2026-12-10 — the repo previously had only SMS snippets and no runnable app, so the workflow could never have built. The SMS channel file was moved into the Android source set (`android/app/src/main/kotlin/com/paradise/paradise/ParadiseSmsChannel.kt`) and wired into MainActivity; the SMS permissions were merged into the real `AndroidManifest.xml`.
- Reason: Release builds need the Supabase URL and anon key to connect; without the dart-define values they would run offline-only. Flutter 3.50.2 matches the locally verified SDK, so CI builds the same code that passed here. The runners were missing entirely, which would have failed both build jobs.
- Alternatives considered: Keep Flutter 3.27.0 in CI (rejected: the generated Android project targets newer Gradle/Kotlin versions from Flutter 3.50); hard-code the Supabase values in the workflow (rejected: the repo is public).
- 2026-12-10 fix: the first v0.1.0 run failed in the Windows job at "Set up Flutter" because flutter-action's setup script calls `unzip`, which is not on PATH in the Git Bash of windows-latest runners (`setup.sh: line 54: unzip: command not found`, exit 127). The Android job succeeded in the same run, proving the keystore restore, versionCode check and APK build work. Fixed by adding Git for Windows' usr/bin folder (which ships unzip.exe) to PATH in a step before "Set up Flutter".
- 2026-12-10 fix (v1.0.0): the first v1.0.0 run failed in the Windows job at "Make unzip available" because the runner image no longer ships unzip.exe in `C:\Program Files\Git\usr\bin` (`Write-Error: unzip.exe not found in C:\Program Files\Git\usr\bin`). The Android job succeeded in the same run, proving the new Kotlin background-engine code compiles. Fixed by searching three Git folders plus `where.exe`, and falling back to `choco install unzip -y` when it is nowhere; the tag was deleted and recreated at the fixed commit (same procedure as v0.1.0) and the second run (48446331730) succeeded.
- Related requirements: R-005, R-022, R-025

### D-014: In-place upgrades — fixed package, one signing key, rising versionCode, data outside the app folder
- Date: 2026-12-10
- Status: Active
- Decision: Every later version must install over the previous one with no uninstall and no data loss (R-027). Android: the package name is fixed forever as `com.paradise.paradise` (applicationId and namespace in `android/app/build.gradle.kts`, confirmed in `AndroidManifest.xml`); every release APK is signed with the ONE release keystore created 2026-12-10 (RSA 2048, PKCS12, generated with openssl because this VM has no JDK/keytool), stored only as the GitHub Actions secrets ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD, restored by the workflow into `key.properties` before the build; `versionCode` increases by +1 on every release (`pubspec.yaml` build number, starting at 1 for v0.1.0) and the workflow fails the build if it did not increase vs the previous tag or if the pubspec version does not match the tag. Windows Portable: user data lives OUTSIDE the app folder in the platform app-data directory (on Windows under `%APPDATA%`, see `lib/storage/paradise_paths.dart`), so unpacking the new zip over the old folder never wipes it. Local data carries a schema version (`lib/storage/local_schema.dart`, current version 1): a newer app migrates it forward step by step and never drops tables or rows; data from a newer app version is refused rather than opened. Supabase schema changes ship only as numbered migrations that only add things, never drop a table or column.
- Reason: Android refuses to install an update when the package name, signing key or versionCode rule is broken; a portable Windows update wipes anything stored next to the exe; and a careless migration could delete the owner's data. Each rule removes one of those failure modes.
- Alternatives considered: A new signing key per release (rejected: Android would refuse every update); debug signing for releases (rejected: the debug key is public and any rebuild could change it); storing local data next to the exe (rejected: the portable zip overwrites that folder); dropping and recreating local tables on upgrade (rejected: data loss).
- Related requirements: R-005, R-026, R-027

### D-015: App opens offline immediately; Supabase connects in the background with retry — never hang on a spinner
- Date: 2026-12-10
- Status: Active
- Decision: The app opens OFFLINE immediately and never waits for Supabase at startup at all — not even with a timeout. `SupabaseBootstrap` shows its child on the very first frame with NO loading screen and NO await before the first frame. Supabase is initialized in the background (fire-and-forget) after the child is shown. If the first background attempt fails (no internet), it keeps retrying in the background with a growing backoff — 5s, 15s, 30s, 60s, then 120s — until it connects at the first opportunity, and then the sync outbox is uploaded through `SupabaseService.uploadOutbox`. Each background attempt is bounded by a 10-second timeout so a hung attempt is abandoned and retried instead of blocking the loop. The retry loop never blocks the UI, never shows a loading screen, and never retries in a tight loop that drains the battery. `SupabaseService.initialize()` keeps its own 8-second timeouts on `.env` loading and `Supabase.initialize()` as a first defence. `PermissionGate._checkSteps()` wraps the permission checks in a 10-second timeout and falls back to treating the steps as granted rather than blocking the owner on a hung platform channel. `BankAccountsPage._load()` and `_refresh()` wrap the SMS re-scan in an 8-second timeout so a hung native SMS channel cannot keep the page in its loading state. The permission gate screen shows a single "Open settings" button (a duplicate button was removed).
- Reason: The owner reported on v0.1.0 (2026-12-10) that after confirming auto-start the app showed only a bare loading spinner forever. The cause was verified in code: `SupabaseBootstrap._init()` awaited `SupabaseService.initialize()` with no timeout, and `Supabase.initialize()` (GoTrue session restore) can hang indefinitely when the network to supabase.co is slow or blocked. A failure returns false and the app opens offline, but a hang never returns at all, so the design promise (R-019) was broken exactly when the owner needed offline mode most. The owner then clarified the design: the app must open offline altogether, and connect to Supabase at the first opportunity. A timeout alone would still have made the owner wait up to 10 seconds on every cold start; showing the app immediately and retrying in the background removes the wait entirely while still connecting as soon as the network allows.
- Alternatives considered: Keep the 10-second bootstrap timeout and show the child only after it (rejected by the owner: no waiting at startup at all); show a "retry" button on the spinner screen (rejected: the owner should not have to fix a hang by hand — the app must open by itself); a single background attempt with no retry (rejected: a phone that starts offline would never connect until restart — the owner wants it to connect at the first opportunity).
- Related requirements: R-019, R-021, R-028

### D-016: Automatic sender discovery from body detection — no manual sender list
- Date: 2026-12-10
- Status: Active
- Decision: Bank accounts are created automatically from the SMS body alone. On every inbox re-scan and for every live incoming SMS, the page runs bank detection and parsing on the message body; when the body is a real bank transaction (a bank is detected, it is not OTP/ad, and an amount or a balance parses), the account is created from that message (bank name from detection, account clue from the body, opening balance from the stated balance) and the transaction is applied — with no sender check at all. The sender of a detected bank SMS is recorded in the monitored-senders list as a discovered sender (a cache for live listening), but the list is never used as a filter: no message is ever skipped because its sender is not on the list. The bank accounts page has a visible "Scan SMS" button in the empty state and in the header that re-scans the inbox on demand. The old DetectedSendersPage manual-confirmation flow is gone and is not rebuilt.
- Reason: The owner reported on v0.1.1 (2026-12-10) that the bank accounts page was empty on a fresh install even though bank SMS are in the inbox. The cause was verified in code: the re-scan returned early when the monitored-senders list was empty, every apply refused unmonitored senders, and nothing in the app ever saved a monitored sender — the list could only have been filled by the DetectedSendersPage, which does not exist in this app. A manual sender list also contradicts the binding rule (R-012) that the bank is detected from the body alone and the sender is never required. Automatic discovery keeps that rule true on a fresh install.
- Alternatives considered: Rebuild the DetectedSendersPage so the owner confirms each bank sender by hand (rejected: the owner never asked to confirm senders, and it would leave a fresh install empty until he does); keep the monitored list as a filter but seed it from buildCandidates() on first launch (rejected: still a filter that can go stale, and the first scan would still need the body path — so the body path is the real fix).
- Related requirements: R-012, R-029

### D-017: Auto-start confirmation is persisted on the device
- Date: 2026-12-10
- Status: Active
- Decision: The owner's auto-start confirmation is stored in SharedPreferences under the key `autostart_confirmed` and loaded by the permission gate before it checks the four steps, so a confirmed auto-start stays confirmed across restarts and in-place upgrades. The other three steps are real system permissions and are re-checked from the system on every launch, as before.
- Reason: The owner reported on v0.1.1 (2026-12-10) that the gate asked for auto-start again on every launch. The cause was verified in code: `_autoStartConfirmed` was kept only in memory for one launch. Persisting it is the only fix, because auto-start has no system state the app can query.
- Alternatives considered: Keep it in memory and ask again on every launch (rejected by the owner: he already enabled it); store it in the ledger JsonStore (rejected: the gate should not depend on the ledger store, and SharedPreferences is already a dependency).
- Related requirements: R-021, R-030

### D-018: Single-manager only — no two-manager model
- Date: 2026-12-10
- Status: Active
- Decision: Paradise-Flutter has ONE owner/manager only. The old Paradise two-manager model (old R-003: each manager with solo and joint records, solo records visible to the other only by explicit consent) does not apply and is not rebuilt. No second manager, no roles, no permissions, no solo/shared record visibility, no consent flow for a second manager. The data model is a plain single-owner model. Do not build any two-manager logic.
- Reason: The owner confirmed on 2026-12-10 that the app is single-manager only.
- Alternatives considered: Carry over the old two-manager model (rejected by the owner: single-manager only).
- Related requirements: old R-003 (not carried over; superseded by this decision)

### D-019: Persistent sync outbox in SharedPreferences, stable uuid payloads, automatic upload trigger
- Date: 2026-12-10
- Status: Active
- Decision: The sync outbox is durable in SharedPreferences under the key `sync_outbox_v1` (one JSON string: `{'version': 1, 'entries': [...]}`), via `PersistentOutbox` (`lib/sync/persistent_outbox.dart`), which extends the in-memory `SyncOutbox` model and saves after every change. The queue is loaded once in main() before runApp, so entries queued offline survive a restart and an in-place upgrade (SharedPreferences lives in the app-data area, not the app folder, R-027). An entry leaves the queue only after the sync-ingest Edge Function confirms it (applied or skipped); failures stay queued with a growing attempt count. Upsert keeps one entry per record (same entity + entityId): a bank account's entry is replaced with the newest balance instead of queueing one entry per SMS, and an identical payload is a no-op so the ledger-snapshot re-enqueue after every inbox re-scan rewrites nothing. A corrupt stored queue or an unknown version is dropped, never crashes the app — the ledger is the source of truth and the snapshot rebuilds the queue. Local ledger ids are NOT uuids (`acc-<hash>`, `doc-<hash>`), so `syncUuidForLocalId` (`lib/sync/sync_payloads.dart`) maps each local id to one stable uuid deterministically (first 16 bytes of its SHA-256, version nibble 5, RFC 4122 variant), so a re-sent account upserts and a re-sent transaction is skipped by its sms_hash (the document id). Only kind == 'transaction' documents sync: opening and adjustment documents only carry money the account upsert already sends, and syncing them would double-count. Amounts are signed Rial (positive in, negative out); the direction follows the sign. Uploads trigger three ways, with no manual sync button: right after the background Supabase connect succeeds (SupabaseBootstrap), whenever connectivity returns, and right after a local change lands while online (`SyncUploadScheduler`, `lib/sync/sync_scheduler.dart`, connectivity_plus). While offline no upload is ever attempted, so a failed attempt always means the server rejected it. Uploads run one at a time; a trigger during an upload runs once right after. When connectivity cannot be determined the scheduler fails open and attempts uploads anyway.
- Reason: The queue was in-memory, so an app restart lost every unsynced change, and nothing ever enqueued anything (the page applied SMS to the ledger but never queued them). SharedPreferences is the store this project already uses for the ledger and the gate, and the queue is small (one entry per account plus one per SMS transaction), so a database would be heavier than the problem. The deterministic uuid mapping is required because sync-ingest rejects non-uuid ids with 400 — a random uuid per enqueue would create a new server row on every retry instead of upserting.
- Alternatives considered: A local JSON file via path_provider (rejected: more code for the same durability — the file would live in the same app-data area); drift/sqflite (rejected: a database for a queue that only needs "oldest first, remove by id"); a manual sync button (rejected: the owner asked for automatic upload); attempting uploads on a timer while offline (rejected: it would grow attempt counts and fire the sync-problem notification for "no internet", which is not a sync problem).
- Related requirements: R-008, R-019

### D-020: Notifications through the native platform channel; bank name and direction only, never an amount
- Date: 2026-12-10
- Status: Active
- Decision: Local notifications are sent through the existing `paradise/android/background` MethodChannel to the native NotificationManager (`ParadiseNotifications`, `lib/notifications/paradise_notifications.dart`, plus `BackgroundService.showNotification`), not through a new plugin. A new bank transaction notifies with the bank display name and the direction only (Persian: `تراکنش جدید — <bank> • واریز/برداشت`); there is deliberately no amount parameter anywhere in the notification code, so an amount cannot be passed by mistake, and tests prove the body contains no digits at all. A sync problem notifies when one outbox entry reaches exactly 3 failed attempts (`SupabaseService.onRepeatedSyncFailure`, threshold helper `reachesRepeatedFailureThreshold`): the body says sync is failing and the data is still safely queued on the device, and names no amount, account or bank. Only live incoming SMS notify; re-scanned old messages never notify.
- Reason: The notification needs no scheduling, actions or payload — only "show this text now" — and the channel already exists for the foreground service, so a plugin (flutter_local_notifications) would add a dependency, a second notification setup and Windows-support questions for no extra function. The no-amounts rule is enforced by construction (no amount parameter) rather than by convention.
- Alternatives considered: flutter_local_notifications (rejected: unnecessary dependency for a fire-and-forget text notification, and its Windows support is a separate question); including the amount in the notification (rejected: the owner did not ask for amounts on the lock screen, and the task requires bank name and direction only).
- Related requirements: R-020

### D-022: PIN authentication — local device lock, salted PBKDF2, 5-failure lockout, PIN before any work
- Date: 2026-12-10
- Status: Active
- Decision: The app opens only with the owner's PIN (R-014). First launch asks for a 4-8 digit PIN, entered twice to confirm; afterwards the PIN screen is the only way in. The PIN is stored only as a salted PBKDF2-SHA256 hash (100,000 iterations, fresh 16-byte random salt on every set/change, 32-byte key) in SharedPreferences under the key `pin_auth_v1` (`lib/auth/pin_auth.dart` pure Dart logic, `lib/auth/pin_store.dart` storage, `lib/auth/pin_lock.dart` screens) — never plaintext, never in a committed file. Persian and Arabic-Indic digits are normalized to Latin before hashing, the same rule as the old app's pin-auth Edge Function (old R-211). Five wrong attempts in a row lock the PIN screen for 30 seconds (the old app's 5-failure/30-second rule); a lockout that expires and is followed by 5 more wrong attempts locks again for twice as long (60s, 120s, 240s, 480s), capped at 10 minutes; a correct PIN clears the failure count and the growth. PIN change lives in Settings (`lib/pages/settings_page.dart`, reached from the bank accounts page header) and requires the old PIN — a wrong old PIN counts toward the same lockout, and a locked screen cannot change the PIN. Flow order: permission gate first, then PIN, then the bank accounts page (`PermissionGate -> PinLock -> SupabaseBootstrap -> BankAccountsPage` in lib/main.dart). No SMS scanning, sync or background work starts before the PIN is entered: SupabaseBootstrap only mounts after unlock, and the foreground service is started by PinLock after the first unlock of the launch — the gate passing alone no longer starts it (moved out of PermissionGate). On resume from the background after more than 5 minutes since the last unlock, the PIN screen shows again; a short switch away does not re-lock. There is no "forgot PIN" recovery in the app: the setup screen says so plainly, because a local-only PIN has no server to reset it.
- Reason: The owner is the only user and the phone holds his bank data; the app must not open to anyone who picks up the phone. PBKDF2 with 100,000 iterations and a fresh salt matches the old app's proven pin-auth construction, and a growing lockout stops guessing without permanently locking the owner out of his own app. Putting the PIN between the gate and everything else keeps the R-021 rule true and extends it: nothing — not even the background service — runs before the owner proves it is him.
- Alternatives considered: Server-side PIN via an Edge Function like the old app (rejected for this phase: the old pin-auth issues a Supabase Auth session for the owner's email, and this app has no Auth user yet — wiring that is a later step; the local PIN is the lock the owner asked for now); a fixed 30-second lockout that never grows (rejected: the task asks for a growing lockout on repeated failure); biometrics instead of a PIN (rejected: the owner asked for a PIN, as in the old app); storing the PIN obfuscated or encrypted with a device key (rejected: a salted slow hash is the standard for a short PIN and needs no key management).
- Honest limit: this PIN locks the app ON THE DEVICE. It does not yet authenticate the sync-ingest calls to Supabase — those still use the anon key (D-012). Anyone holding the anon key can still call the function; the strict payload validation still applies, but there is no per-owner server authentication yet. Server-side PIN authentication is a later step.
- 2026-12-10 update (Phase 7, D-033): the limit above is CLOSED — the PIN now also authenticates sync calls server-side (the device sync key is derived from the PIN and every protected Edge Function verifies an HMAC proof of it). The local lock above is unchanged.
- Related requirements: R-014, R-021, R-020, old R-211

### D-021: Android foreground service keeps the process alive; no background Flutter engine yet
- Date: 2026-12-10
- Status: Active
- Decision: The background service is a native Android foreground service (`ParadiseForegroundService`, `ParadiseBackgroundChannel`, `ParadiseBootReceiver`, under `android/app/src/main/kotlin/com/paradise/paradise/`), started from Dart (`BackgroundService.start()`) only after the permission gate passes, with a persistent ongoing notification ("Paradise is running — bank SMS are monitored"), START_STICKY so Android recreates it if killed, type dataSync (declared in the manifest, with the FOREGROUND_SERVICE_DATA_SYNC permission), and a BOOT_COMPLETED receiver (RECEIVE_BOOT_COMPLETED permission) that restarts it after a reboot. It respects the ignore-battery-optimisation and auto-start permissions the gate already required: with those granted, Android leaves the service alone. Every Dart call is best-effort and never throws; on Windows start is a no-op. Honest limit: the service keeps the app process alive so the existing in-app SMS listener keeps running, but it does NOT host its own background Flutter engine. If Android kills the process anyway, or before the first launch after a reboot, SMS received in the meantime are NOT lost — the bank accounts page re-scans the whole inbox when it opens and applies every missed message, and the snapshot re-enqueues them for sync. A background engine that applies SMS while the UI is destroyed is a later step, not this one.
- Reason: A foreground service is the Android-sanctioned way to stay alive; the owner needs the app always active so no bank SMS is missed. Building a background Flutter engine (a second engine, plugin registration, background isolate lifecycle) is a bigger step with its own failure modes, and the inbox re-scan already guarantees no SMS is ever lost — so the service ships now with the limit stated, instead of the app having no background presence at all.
- 2026-12-10 update (Phase 7, D-037): the background Flutter engine IS now built (D-037) — the receiver starts it when the UI is dead. It is compile-verified only (no Android SDK on this VM); the inbox re-scan remains the fallback.
- Alternatives considered: flutter_foreground_task plugin (rejected: a dependency for what ~150 lines of Kotlin do directly, with the same engine limitation); a background Flutter engine in this phase (rejected: bigger scope, and the re-scan already covers the loss case); no service, only the re-scan (rejected: the owner asked for the app to always run in the background).
- Related requirements: R-020, R-021

### D-023: Phase 5 sync write path — sync-ingest extended, payload builders ready, app sync wiring is Phase 6
- Date: 2026-12-10
- Status: Active
- Decision: The sync-ingest Edge Function (D-012) now also accepts the Phase 5 entities — property, person, deal, obligation, personal_asset, journal_entry, trash_record — upserted by id in dependency order after the same strict whole-request validation. A journal entry must be a balanced double-entry (debits equal credits, both positive, every line one-sided) and a deal's property_id / an obligation's or journal entry's deal_id must exist in the database or the same batch, or the whole request is rejected with 400. Migration `20261210000003_phase5.sql` created the seven tables (RLS enabled, no permissive policies) and was applied to the new project only; sync-ingest v3 was deployed and verified end-to-end (valid property + balanced journal applied 2; unbalanced journal 400; deal with unknown property 400; test rows deleted, tables empty again). The Dart payload builders (`lib/sync/phase5_payloads.dart`) produce the exact shapes the function accepts, with stable uuids (D-019) and ISO-8601 UTC dates. The app itself does NOT yet enqueue Phase 5 rows into the sync outbox — that wiring is Phase 6 (R-017); until then Phase 5 records are local-only and the app's docs say so.
- Reason: The tables and the write path must exist before Phase 6 can sync them, and validating them now proves the shapes; wiring the outbox in this phase would have doubled its scope. Local-first is the honest interim state.
- Alternatives considered: Permissive RLS policies so the client writes directly (rejected: same reason as D-010/D-012); a second Edge Function for Phase 5 (rejected: one write path is easier to audit than two).
- Related requirements: R-015, R-016, R-017, R-023

### D-024: Property location by coordinates fields, not a full map SDK
- Date: 2026-12-10
- Status: Active
- Decision: A property's location is stored as latitude/longitude typed into two optional coordinate fields in the form. No map library (flutter_map / google_maps_flutter) is bundled and no online tile service is used. The form says so plainly. The old requirement (old R-041: pick by tapping a point on a map) is therefore only partly rebuilt: the coordinates are stored the same way, but the tap-on-map picker is not.
- Reason: A map SDK would add a heavy dependency and an online tile service to an offline-first app, for a field the owner rarely needs on the phone; coordinates cover the data model and a picker can be added later without a migration.
- 2026-12-10 update (Phase 7, D-036): partly superseded — the tap-on-map picker IS now built (flutter_map + OpenStreetMap, D-036). The manual coordinate fields stay as the offline fallback, so the "no manual entry" clause of old R-085 is deliberately not followed.
- 2026-12-10 update (owner decision, D-054): fully superseded — the manual coordinate fields are REMOVED; offline, the form and the picker ask the owner to go online instead.
- Alternatives considered: flutter_map with OpenStreetMap tiles (rejected for now: online tiles + a new dependency for one optional field); a "pick on map" web view (rejected: same online dependency).
- Related requirements: old R-041, R-015

### D-025: Live TGJU prices from the call1.tgju.org feed, best-effort with purchase-price fallback
- Date: 2026-12-10
- Status: Active
- Decision: Live prices for dollar, gold (geram18) and coins (sekee/sekeb/nim/rob) come from the TGJU JSON feed at https://call1.tgju.org/ajax.json — the same feed tgju.org itself loads. The fetch has an 8-second timeout; any failure returns null and the asset value falls back to its stored purchase price, so the app still works fully offline. Prices are stored verbatim from the provider with source ("TGJU") and retrieval time, never recomputed or substituted (old R-006). The feed is undocumented: if TGJU changes it, the fetch fails loudly (null) and the fallback applies.
- Reason: TGJU publishes no documented public API; the ajax.json feed is the feed the site itself uses and was verified live on 2026-12-10 (dollar, geram18, sekee, sekeb, nim, rob all present with Rial prices and timestamps). A third-party wrapper API would add a dependency on a service the owner does not control.
- Alternatives considered: The api.tgju.org v1 endpoint (rejected: it returned 500 from this VM); a third-party TGJU wrapper (rejected: extra dependency, same data).
- Related requirements: old R-036, R-067, R-006

### D-026: Dastkhat font bundled (Regular + Bold, SIL OFL 1.1, v1.220)
- Date: 2026-12-10
- Status: Active
- Decision: The Dastkhat font file is now bundled: `assets/fonts/Dastkhat-Regular.ttf` and `Dastkhat-Bold.ttf` from the dastyar-io/dastkhat-font release v1.220, with its `OFL.txt` licence beside them, wired into pubspec.yaml under the `Dastkhat` family (the theme already named that family). Only the two static weights are bundled, not the 35 MB full release.
- Reason: The old app used Dastkhat (old R-210) and the theme already referenced the family name with a platform fallback; bundling the real files finally makes the font load.
- Alternatives considered: The variable font file (rejected: Flutter's variable-font weight handling is limited; two static weights are predictable); leaving the fallback (rejected: the owner asked for Dastkhat).
- Related requirements: R-010, old R-210

### D-027: Property photos stay on the device for now; Storage upload is Phase 6
- Date: 2026-12-10
- Status: Active
- Decision: Property photos are picked with image_picker, checked by magic bytes (JPEG/PNG/WebP only, old R-136), copied into the app-data directory and shown in a full-screen viewer. They are NOT yet uploaded to Supabase Storage. The private bucket `property-photos` was created in the new project, but Storage objects are RLS-protected and the anon key cannot write them: an upload needs a service_role write path (an Edge Function endpoint or signed upload URLs), which is Phase 6 work. The old rule (old R-040: a photo added offline stays on the phone and uploads when back online) is therefore half done — the offline half works, the upload half does not yet.
- Reason: Shipping a client-side upload with the anon key would need a permissive Storage policy, which the project forbids (D-010/D-012). The correct path is a server-side one, and it belongs with the Phase 6 sync work.
- Alternatives considered: A public Storage policy for the bucket (rejected: anyone with the anon key could write to it); uploading with the anon key and an open policy (rejected for the same reason).
- Related requirements: old R-040, R-015, R-017

### D-028: Home shell with five bottom-navigation tabs
- Date: 2026-12-10
- Status: Active
- Decision: After the PIN, the app opens on `HomeShell` (lib/pages/home_shell.dart): five bottom-navigation tabs — Home (dashboard) / Assets / Files / Obligations / More (old R-201). Property files live only in the Files tab (old R-205). The bank accounts page is reached from the Assets tab; people, deals, accounting/reports, trash and settings live under More. The dashboard is the new home: total wealth hero, per-account balances, latest deposit/withdrawal, assets summary, recent activity, needs-action and reminders cards (old R-030, R-174, R-196, R-167). No asset-value trend chart (old R-203: removed entirely) and only the hero keeps the brand gradient (old R-204).
- Reason: The old app's five-tab navigation is the structure the owner already approved; the previous home (bank accounts page alone) had no dashboard at all.
- Alternatives considered: Keep the bank accounts page as home (rejected: no dashboard, no navigation to the new modules).
- Related requirements: R-015, R-016, old R-201, R-205

### D-029: Phase 6 sync — outbox enqueue for Phase 5, delete propagation, server pull with last-write-wins
- Date: 2026-12-10
- Status: Active
- Decision: Every Phase 5 write flows through one shared store (`HomeShell` builds the only `Phase5Store`, with an `onSyncEnqueue` hook) that enqueues one outbox entry per record into the shared durable `PersistentOutbox` and notifies the upload scheduler, so a change uploads automatically when online and waits in the queue when offline (same confirm-only removal as bank SMS, D-019). A delete enqueues TWO entries: the trash audit row and a `delete` entry that removes the server row, so the deletion reaches the other device. sync-ingest v4 accepts the `delete` entity (`{table, id}`, table limited to the seven Phase 5 tables, id equal to entity_id; ledger tables can never be deleted this way). The pull is a new `sync-pull` Edge Function returning a full snapshot of all nine tables; the app merges it with last-write-wins by `updated_at` (transactions are immutable and match by `sms_hash`; a server trash row deletes the local record when the trash is at least as new). A record with a pending outbox entry is never overwritten by the pull — the local change wins until it uploads. A uuid maps to itself in `syncUuidForLocalId`, so a pulled row keeps the server uuid as its local id and re-enqueues to the same server row; matching also tries the uuid mapping, so a pull on the device that created the record does not insert a duplicate. One `SyncCoordinator.syncNow()` runs upload, then pull, then the photo drain, in order, never overlapping; the scheduler's upload callback and the bootstrap's post-connect upload both call it.
- Reason: Phase 5 records were local-only (D-023). The store hook is the one place every page writes through, so no page can forget to enqueue. Full-snapshot pull is simpler and safer than incremental cursors for one owner's data, and last-write-wins plus the pending-entry rule is the only merge rule a single-manager app needs — there is no concurrent editing by two people, only one owner on two devices.
- Alternatives considered: A manual sync button (rejected: R-019 forbids it); per-record `since` cursors for the pull (rejected: more state to get wrong for tables this small); overwriting local rows unconditionally on pull (rejected: it would clobber a change queued offline that has not uploaded yet); a second Edge Function for Phase 5 writes (rejected: one write path, D-023).
- Related requirements: R-017, R-019, R-008, old R-047

### D-030: Property photo upload through a photo-upload Edge Function; signed URLs for display
- Date: 2026-12-10
- Status: Active
- Decision: Photos picked on the phone are stored on the device first and queued in a durable SharedPreferences queue (`photo_upload_queue_v1`, same pattern as the outbox, D-019); the queue drains when online as step 3 of `SyncCoordinator.syncNow()`. Uploads go through the `photo-upload` Edge Function (verify_jwt true): it checks the property exists, the extension (jpg/png/webp), the 5 MB limit and the magic bytes server-side, stores the object under `<property uuid>/<random uuid>.<ext>` in the private `property-photos` bucket with the service_role key, and returns the storage reference `property-photos/<property uuid>/<file>`. The app records the reference in the property row (which then syncs through the outbox) and displays it by resolving a one-hour signed URL through the `photo-url` Edge Function, cached in memory for the session. The reference itself never expires; only the display URL does. A photo still only on the phone cannot be shared yet — the share page says so instead of offering it.
- Reason: The bucket is private with no permissive Storage policies (D-010/D-012), so the app cannot upload directly; a server-side upload keeps the bucket closed while letting photos sync. A durable queue is what old R-040 requires: a photo added offline stays on the phone and uploads when back online.
- Alternatives considered: A public Storage policy for the bucket (rejected: anyone with the anon key could write to it); long-lived signed URLs stored in the property row (rejected: they expire and would pollute the server's photo_urls with dead links); uploading from the app with the anon key and an open policy (rejected for the same reason as the public policy).
- Related requirements: R-017, old R-040, old R-136, old R-012

### D-031: Public sharing as two Edge Functions — share-links manages, public-share renders
- Date: 2026-12-10
- Status: Active
- Decision: Public sharing is two Edge Functions plus a `share_links` table (migration 20261210000004, RLS on, no policies). `share-links` (verify_jwt true) creates, lists and revokes links: the token is 32 random hex characters; a link stores its property, an optional expiry, an allow-location flag and the chosen photo references (each must be a storage reference inside that property's own folder); it returns the public URL built with the real project origin (old R-241). `public-share` (verify_jwt false, the only public function in the project) renders a small Persian RTL HTML page for `?token=...`: it checks the token (enabled, not expired), then shows exactly the public allowlist — type, purpose, title, province, city, area, rooms, floor, prices, description and the chosen photos as one-hour signed URLs — and never the owner, file code, street address, coordinates or internal status. Coordinates (with an OpenStreetMap link) appear only when the link allows the location. Every failure (missing/disabled/expired token, missing property) returns the same 404 page. All database text is HTML-escaped before rendering.
- Reason: The old app's public page (old R-046) needs a server read path, and the anon key cannot read the tables directly (D-010) — so the public page must be a function that reads with the service_role key. Two functions keep the trust boundary clean: management needs a JWT, the public page needs only the random token. A single function with verify_jwt false doing both would have let anyone create links.
- Alternatives considered: A signed-URL scheme with no table (rejected: expiry/revoke/disable need stored state); one function with verify_jwt false for both management and reading (rejected: anyone could create links); rendering the public page inside the Flutter app (rejected: the customer has no app and no account — the page must open in any browser).
- Related requirements: R-017, old R-046, old R-120, old R-241

### D-032: Due-date bell — dashboard badge plus one notification per due per day
- Date: 2026-12-10
- Status: Active
- Decision: The dashboard shows a bell with a badge counting obligations needing an alert (old R-104 rule: cheques 3 days, others 7 days, overdue always, settled never); tapping it opens the Obligations tab. Opening the dashboard also fires one summary local notification for dues that need an alert and have not been notified today; notified dues are recorded in SharedPreferences as `{obligationId: yyyy-mm-dd}`, so a due notifies at most once a day and again tomorrow if it is still open. The notification names only the count and the soonest title — no amount ever appears, the same discipline as the other notifications (D-020).
- Reason: The rule existed but nothing told the owner (STATUS.md honest gap). A badge alone is silent when the app is closed; a notification alone with no badge leaves nothing to tap. Once-per-day dedup stops the dashboard from spamming on every open while keeping the reminder alive.
- Alternatives considered: One notification per due (rejected: several dues at once would spam the lock screen); notifying on every dashboard open (rejected: the same due would notify ten times a day); a scheduled daily notification (rejected: the notification channel is fire-and-forget text, D-020, with no scheduler — the dashboard check is the trigger).
- Related requirements: R-017, old R-104, old R-154, old R-148

### D-033: Server-side device PIN authentication for every protected Edge Function (replaces D-012)
- Date: 2026-12-10
- Status: Active
- Decision: Every protected Edge Function (`sync-ingest` v5, `sync-pull` v2, `photo-upload` v2, `photo-url` v2, `share-links` v2) now requires a device proof in addition to the anon JWT. The device sync key is derived on the device from the owner's PIN: PBKDF2-SHA256, fixed salt `paradise-sync-v1`, 100,000 iterations, 32 bytes, hex (`lib/supabase/device_auth.dart`, `deriveSyncKeyHex`). A new `device_auth` table (migration `20261210000005_device_auth.sql`, RLS on, no policies) stores one row (`id='primary'`) with the key the device registered. The first registration happens through a new `pin-register` Edge Function (verify_jwt true): it accepts a 64-hex key when no row exists; when a row exists it requires a rotation proof signed with the OLD key. Every protected call sends headers `X-Sync-Timestamp` (unix seconds) + `X-Sync-Proof` (lowercase hex HMAC-SHA256 of `timestamp + "\n" + raw request body`, keyed by the sync key); the shared verifier (`supabase/functions/_shared/device_auth.ts`) checks the timestamp is within ±300 seconds, the proof in constant time, counts failures, and locks the device for 5 minutes after 5 failed proofs. The app signs every call centrally: `DeviceAuth.signedCall()` in `edge_functions.dart`, and `SupabaseService.ensureDeviceRegistered()` (best-effort, retries on the next upload) before the first sync upload. Changing the PIN in Settings derives a new key, keeps the old one as the previous key for the rotation proof, and re-registers. `public-share` stays public (token-based, untouched). Verified live end-to-end 2026-12-10 (no proof 401, wrong proof 401, register 200, correct proof 200 applied 1, sync-pull with proof returns the snapshot including `holder_name`, rotation works, lockout works; test device row and test rows deleted afterwards, tables empty).
- Reason: D-012 left the write path trusting any caller holding the anon key. The PIN already proves the owner on the device (D-022); deriving a device key from it gives the server the same proof without ever sending the PIN itself, and without adding a Supabase Auth user or an email/password flow.
- Alternatives considered: Supabase Auth email/password (rejected: the app is PIN-only by the owner's order, old R-211); a random device key stored on the device (rejected: a PIN change would not invalidate it, and the key would survive a PIN change that should rotate access); a shared static secret in the app (rejected: the repo is public — a static secret in the code is public).
- Known limitations: the first registration is authenticated only by the anon JWT — anyone holding the anon key could register first and block the owner (they gain nothing else; the remedy is deleting the `device_auth` row in the Supabase dashboard and re-registering). A reinstall with a NEW PIN needs the same remedy (no previous key on the fresh device, so rotation is impossible). Lockout is 5 minutes after 5 failed proofs.
- Related requirements: R-014, R-019, old R-211, old R-052

### D-034: Dark theme with the verified old-app tokens
- Date: 2026-12-10
- Status: Active
- Decision: The dark theme is now enabled and uses the exact tokens copied read-only from the old Paradise web app's stylesheet (`src/styles/index.css`, `.dark` block): background #0c110d, surface #141a15, surface-2 #1b231c, surface-3 #29312a, text #e4eae0, text-2 #a7b5a1, text-3 #93a48e, primary #79d2ac, primary-text #052a1e, brand-gold #d9a93c, and the full semantic set (success/danger/warning/info/violet + soft variants). All theme access goes through `ParadisePalette` (`lib/ui/paradise_theme.dart`) with a `BuildContext.paradisePalette` extension; the theme mode (system / light / dark, default system) is persisted in SharedPreferences (`lib/ui/theme_mode_store.dart`) and chosen in Settings. Bank cards take their own bank's brand gradient (`bankCardGradients`, 12 pairs from the old app, old R-206) with parent-bank mapping (Blu→Saman, Vipad→Pasargad, Bankino→Middle East, old R-076). `test/theme_mode_test.dart` asserts the exact token values.
- Reason: The dark theme shipped as approximations in Phase 5 and was never enabled. The old tokens were the source of truth, so copying them verbatim (not re-approximating) closes the gap.
- Alternatives considered: Keep the approximations (rejected: the audit found them wrong); a new palette designed from scratch (rejected: the owner already approved the old palette).
- Related requirements: old R-053, R-207, R-209, R-206, R-076

### D-035: Excel export for the three reports
- Date: 2026-12-10
- Status: Active
- Decision: Each report (commissions, cash flow, dues) has an "اکسل" export button that writes a real .xlsx file (`lib/reports/excel_export.dart`, `excel` package) into the app support directory under `exports/`, and tells the owner the file name. Amounts are in Toman truncated toward zero (the same rule as the screen), dates are Jalali text. The period selector covers this month / last month / fiscal year (Farvardin 1 to next Farvardin 1) / custom month. `test/excel_export_test.dart` covers all three builders.
- Reason: Old R-170/R-180 asked for Excel export per report; the reports existed since Phase 5 but only on screen.
- Alternatives considered: CSV export (rejected: the owner asked for Excel); PDF export (rejected: the old app exported Excel, and spreadsheets are what the owner opens).
- Related requirements: old R-170, R-180

### D-036: Tap-on-map property location picker (OpenStreetMap)
- Date: 2026-12-10
- Status: Active
- Decision: The property form has a "choose on map" button that opens a map page (`lib/pages/map_picker_page.dart`, `flutter_map` + OpenStreetMap tiles, default center Sarein 38.1556, 48.0714): tap to place a pin, confirm to fill the latitude/longitude fields. The manual coordinate fields stay as the offline fallback, and a banner on the map page says so. This partly supersedes D-024 (which said no map library).
- Reason: Old R-041 asked for tap-on-map; coordinates fields alone were only half the requirement.
- Alternatives considered: Google Maps (rejected: needs an API key and a Google account; OpenStreetMap needs neither); keeping coordinates-only (rejected: the audit marked R-041 incomplete).
- Related requirements: old R-041, old R-085

### D-037: Background Flutter engine for SMS while the process is dead
- Date: 2026-12-10
- Status: Active
- Decision: A background Flutter engine now exists. `ParadiseSmsReceiver` (manifest receiver for `SMS_RECEIVED`, exported with `BROADCAST_SMS`) skips when the UI is alive (`MainActivity.uiAlive`) or RECEIVE_SMS is not granted; otherwise it prefers starting the foreground service's `ACTION_PROCESS_SMS` path, and falls back to `BackgroundSmsEngine.start()` directly when Android 12+ refuses a foreground-service start from a dead process (with `goAsync()` + a 35-second wait). `BackgroundSmsEngine` creates one `FlutterEngine`, registers plugins including the SMS channel, executes the `smsBackgroundMain` entry point (which runs `backgroundSmsMain()` and then notifies native over the `paradise/android/background` channel), and destroys the engine after 60 seconds or on completion. The inbox re-scan remains the fallback if the engine never runs.
- Reason: D-021's honest limit was that SMS while the process was dead were only applied by the re-scan. The engine closes that gap; the re-scan stays because it is the only guarantee if the engine fails.
- Alternatives considered: Keep re-scan only (rejected: the audit flagged D-021 as an open limit); WorkManager (rejected: SMS_RECEIVED is a broadcast, not a deferrable job).
- Known limitation: compile-verified only — no Android SDK on this VM, so the first real-device run is still the owner's check.
- Related requirements: R-020, old R-051

### D-038: Windows autostart
- Date: 2026-12-10
- Status: Active
- Decision: Windows autostart is a Settings toggle (Windows only) backed by `launch_at_startup` (`lib/background/windows_autostart.dart`): the choice is stored in SharedPreferences (`windows_autostart`) and re-applied at startup (`applyOnStart`), so an upgrade does not lose it. On Android/Linux the setting is hidden and the OS call is skipped. `test/windows_autostart_test.dart` covers it with a fake backend.
- Reason: The owner asked for the app to always run in the background; on Windows that means starting with the system. There was no design for it before Phase 7.
- Alternatives considered: A registry edit by hand (rejected: the `launch_at_startup` package does exactly this, maintained and tested).
- Related requirements: R-020, old R-021

### D-039: Bank SMS review page and the SMS-to-deal/obligation link
- Date: 2026-12-10
- Status: Active
- Decision: The Bank SMS review page (`lib/pages/bank_sms_page.dart`) has three tabs (needs review / recorded / rejected), groups rows by Jalali day with per-day in/out sums, and opens a shared reason sheet (`lib/pages/reason_sheet.dart`) on tap. The sheet offers the reason (field + top-5 chips + own-transfer chip), a commission link (money-in only: creates a draft deal with an SMS-sourced receipt carrying the SMS transaction id), an obligation link (open cheques/installments/debts sorted by due date), and reject (removes the document from the pending list). `LedgerDocument` carries `dealId` and `rejected`; `CommissionReceipt` carries `transactionId`. Reached from the Assets page card and the Bank Accounts page header. `test/sms_link_flow_test.dart` covers the flow 8/8.
- Reason: Old R-102/R-128/R-154/R-166/R-179/R-186 asked for the review page and the link targets; the reason sheet existed only as a minimal inline sheet on the bank accounts page.
- Alternatives considered: Keep the review at the bottom of the bank accounts page (rejected: old R-166 moved it to its own page, and the page was already crowded).
- Known limitation: the reverse flow (deal form picks an unlinked commission transaction) was NOT built in Phase 7 (old R-102, partial). Fixed in the V2 re-audit (D-044): the deal form now picks an unlinked accepted commission transaction from the ledger.
- Related requirements: old R-102, R-128, R-154, R-166, R-179, R-186

### D-040: Photo cleanup tool and append-only price history
- Date: 2026-12-10
- Status: Active
- Decision: The photo cleanup tool (`lib/pages/photo_cleanup_page.dart`, `lib/storage/photo_cleanup.dart`) lists files in the `paradise_photos` directory, shows which are orphans (not referenced by ANY property, active/sold/trashed), matching by file NAME so a reinstall or moved folder cannot false-orphan a photo, and deletes only on a two-step confirm, each file independently, reporting the deleted count. Price history (`lib/phase5/price_history.dart`) is append-only in SharedPreferences (`tgju_price_history_v1`, capped at 30 entries, newest first), recorded on every successful TGJU fetch and shown as the last 5 entries on the Assets page. `test/cleanup_price_history_test.dart` covers both.
- Reason: Old R-013/R-014 (cleanup with dry-run, never delete active listings) and old R-005 (append-only valuations) were still Planned.
- Alternatives considered: Automatic cleanup on a schedule (rejected: the old rule says cleanup is disabled by default with dry-run first — the tool is on-demand with a preview instead).
- Related requirements: old R-013, R-014, R-005

### D-041: Paradise design system — tokens, components, motion
- Date: 2026-12-10
- Status: Active
- Decision: The UI audit (`docs/UI_AUDIT.md`) and the design system (`docs/DESIGN_SYSTEM.md`) are built. Tokens live in `lib/ui/paradise_theme.dart` (colours, typography with line heights, spacing, radii) and `lib/ui/paradise_tokens.dart` (elevation/shadow scale, borders, icon sizes, motion durations/curves, 48 dp targets). Motion helpers live in `lib/ui/paradise_motion.dart` (RTL-aware page transition, staggered entrance, press scale with guarded Android haptic, count-up money, shimmer, theme-aware container — all respect `MediaQuery.disableAnimations`). Every component lives in one file under `lib/ui/widgets/` (button, card, text field, search field, chip, section header, empty state, error state, skeleton, money text, badge, app bar, bottom nav, sheet, dialog, snackbar, transaction row, stat chip); `lib/ui/widgets/paradise_widgets.dart` is now a barrel re-exporting them plus the kept `ParadiseBanner` and `ParadisePrimaryButton` (which delegates to `ParadiseButton`), so no existing page or test breaks. One import covers everything: `lib/ui/paradise_ui.dart`. Each component has a widget test in `test/` (58 new tests; `test/paradise_tokens_test.dart` locks the WCAG AA ratios). Cards keep the hairline border and gain a soft emerald-tinted shadow so they stop looking flat. No screen was redesigned in this step — the "Before/after per screen" table in DESIGN_SYSTEM.md is a template for the screen-redesign agents.
- Reason: The audit found hard-coded colours/spacing/typography outside `lib/ui`, no motion anywhere, bare spinners on 7 loading states, no shared dialog/sheet/snackbar chrome, icon-only buttons without labels, and two contrast failures (light gold, white 70% on bank gradients). One design system with one import per screen fixes the cause instead of each symptom.
- Alternatives considered: Redesign the screens in the same step (rejected: that is separate work for the screen-redesign agents, and mixing it in would hide which change broke what); leave the theme as-is and fix contrast only in usage (rejected: the gold token itself failed AA, so any future use would fail again).
- Token change: light `gold` `#9A7B14` -> `#7A5F0E` (5.74:1 on surface, 4.91:1 on goldSoft — same hue, darker value; it was unused in `lib/`). Bank-card secondary text is pure white instead of white 70%. `ParadiseMoneyText` derives sign/colour from the truncated Toman value (sub-Toman negative shows plain "۰").
- Related requirements: R-207, R-197, old R-210, old R-206

### D-042: Golden palm app icon — standard Android adaptive + legacy and Windows multi-size .ico
- Date: 2026-12-10
- Status: Active
- Decision: The owner approved a new golden-palm artwork (large, bold palm on deep emerald green, generated with the assistant) and asked for it to be applied to standard on Android and Windows. Android: legacy `ic_launcher.png` at 48/72/96/144/192 px in mipmap-mdpi/hdpi/xhdpi/xxhdpi/xxxhdpi, each resized from the 1600 px source (never the same file copied into every density); adaptive icon in `mipmap-anydpi-v26/ic_launcher.xml` and `ic_launcher_round.xml` with a foreground layer and a background layer. The foreground is the palm only, extracted from the source with a soft gold mask and scaled to the central 66dp safe zone of the 108dp canvas (foreground PNGs 108/162/216/324/432 px), because the approved artwork fills the whole frame and the adaptive mask would otherwise clip the fronds — verified visually and by pixel check (palm bounding box inside the safe zone, corners fully transparent) and by a circular-mask simulation showing no clipping. The background layer is the solid emerald sampled from the source background (`#012D28`, sampled at several points, not guessed). The source image has white corners outside its rounded square, so the legacy icons are rebuilt as flat emerald + palm instead of copying the source, otherwise the corners would show white on square launchers. Windows: `windows/runner/resources/app_icon.ico` replaced with a proper multi-size .ico (16/32/48/256 px); `windows/runner/Runner.rc` already references `resources\app_icon.ico`, unchanged. A 512 px Play Store icon is kept as `docs/app-icon-512.png`. `AndroidManifest.xml` already had `android:icon="@mipmap/ic_launcher"` and was not changed. No release was tagged — the owner releases only when he says so, so the new icon is visible on phone/PC only after the next owner-approved release.
- Reason: The default Flutter icon was still in place (old R-158, unbuilt in Phase 7 because the old artwork file was never carried into this repo); the owner picked new artwork instead of sending the old file.
- Alternatives considered: Copying the source image as-is into every mipmap folder (rejected: same file at every density is not standard, and the white corners would show on square launchers); using the full-frame image as the adaptive foreground (rejected: the adaptive mask clips content outside the 66dp safe zone, and the fronds reach the frame edge).
- Related requirements: R-158, R-207

### D-043: Live persistent notification + daily-rate card
- Date: 2026-12-10
- Status: Active
- Decision: The persistent foreground-service notification no longer says "پارادایس در حال اجراست — پیامک‌های بانکی بررسی می‌شوند" (removed everywhere by owner order, R-244). Its text is built in pure Dart (`lib/notifications/service_notification.dart`) from the real state: "متصل به سوپابیس • در حال بررسی پیامک‌ها" when Supabase really connected (`SupabaseService.isConnected`, set only when `initialize()` succeeds), "آفلاین — به‌محض اتصال همگام می‌شود" before the first successful connect, plus "N تراکنش جدید" when new bank SMS transactions with no reason assigned yet are waiting (the existing pending-reason set from `LedgerStore.pendingReasonDocuments`; the owner corrected the wording on 2026-12-10 to "تراکنش جدید" and never "بدون دلیل" — only the wording changed, the counted set is the same). The builder takes only a count, so no amount, account number, card number or Sheba can ever appear in a notification (same rule as D-020). A `ServiceNotificationRefresher` pushes the text to the service whenever the state may have changed (Supabase connect via `SupabaseBootstrap.onConnected`, bank accounts page load, dashboard load, background SMS engine after applying messages); the native side (`ParadiseForegroundService.updateNotification`, new `updateServiceNotification` channel method) stores the text in SharedPreferences so a service restart restores it, and re-posts it. Tapping the persistent notification — or a transaction alert — opens the Bank SMS review page: the native side attaches a PendingIntent with the `bank_sms` target, `MainActivity` stashes it, Dart reads it once via `getLaunchTarget` and `HomeShell(openBankSmsReview: true)` pushes `BankSmsPage`. The dashboard daily-rate card (`lib/ui/widgets/paradise_rate_card.dart`, in the design system) is a compact card with dollar and gold tiles from the existing TGJU feed, prices in Toman (truncated), a sparkline drawn only from the real price history (no graphic with fewer than two points, never a faked trend), a neutral-colour trend chip, and the TGJU source + fetch time; offline it shows the last known price from history, clearly marked "آفلاین". The old one-line TGJU caption inside the assets summary was removed (replaced by the card). No business logic, money rule, parser, ledger, sync, PIN or accounting rule changed. No release was tagged.
- Reason: The owner sent a lock-screen screenshot of the old notification and dictated the spec himself: the old text says nothing useful, the notification should prove the app is monitoring and connected, show waiting transactions, and the rate card should be a proper graphic summary.
- Alternatives considered: Keep the static "running" text and add a second alert notification for pending transactions (rejected: the owner explicitly did not want the old text, and one live notification is calmer than two); show amounts in the notification (rejected: the lock screen must not reveal money details, D-020); put the rate card in the notification (rejected: a notification cannot carry a graphic card — the owner agreed it belongs in the app, on the dashboard).
- Known limitation: the real notification rendering on the owner's lock screen (and the tap-to-review flow on a real phone) is still to be confirmed by the owner — there is no Android device on the build machine. The background engine reports offline status honestly because it never initialises Supabase.
- Related requirements: R-244, R-020, old R-036, old R-067

### D-044: Parity re-audit V2 — re-verified against real code, 14 gaps fixed, v1.1.0 blocked
- Date: 2026-12-10
- Status: Active
- Decision: A full parity re-audit (docs/PARITY_AUDIT_V2.md) re-verified all 148 carried-over old requirements against the REAL code — not against the Phase 7 audit's claims — using five auditor agents, then four fix agents fixed the gaps. Result: 133 Done / 11 In progress / 2 Planned / 1 Verified / 1 Superseded (Phase 7 said 125 / 16 / 5 / 1 / 1). 14 rows fixed to Done; 6 rows downgraded from Done to Partial because the re-audit proved the Phase 7 claim wrong or incomplete. Two Phase 7 claims were flat wrong and are now fixed: R-073 (a failed refresh wiped the last known price/time instead of keeping it) and R-213 (no AppBar action existed — the add button was a pinned full-width button). A fail-open bug in the permission gate was found and fixed: a 10-second timeout or a single check error used to assume all permissions granted (`catch (_) → true`); the gate now stays BLOCKED with a retry button. **Release v1.1.0 was NOT built and no tag was created**: the owner's rule for this task allows the release only with zero Partial/Missing, and V2 shows 11 Partial + 2 Missing. The blocking list (docs/PARITY_AUDIT_V2.md "Release decision", STATUS.md "Waiting on the owner") is: HEIC/AVIF conversion (needs a real Android device + real samples), commit hash (needs a workflow change + owner approval), handover wipe (owner order only), real-device QA, device registration (device_auth has 0 rows — sync returns 401 until the owner registers from the app with his PIN; D-033 race open), and owner decisions on R-212(b), R-085, R-000, R-049, R-053, R-172, R-242.
- Reason: The owner ordered the re-audit ("a full parity re-audit, then a release if it is clean") because Phase 7's claims had never been checked against the code a second time. The re-audit found real gaps Phase 7 missed and two claims that were simply wrong.
- Alternatives considered: Trust the Phase 7 audit and release v1.1.0 (rejected: the re-audit proved 6 of its Done rows wrong and found a fail-open security bug in the permission gate).
- Known limitation: the R-123 Kotlin paging change (ParadiseSmsChannel.kt, `DATE <= ?`) is uncompiled — no Android SDK on this VM, it must compile once before an Android build. Screenshot goldens drift with the real clock (reminder rem-2 falls due 11 Dec 2026 12:00 and will shift dashboard goldens again). Four fix agents worked concurrently in one workspace; several pushes hit 409 (stale SHA) and were retried.
- Related requirements: all 148 carried-over old rows; new R-021, R-011, R-027, R-244

### D-045: Test release v1.1.0 at the owner's explicit request
- Date: 2026-12-10
- Status: Active
- Decision: The owner explicitly asked for a version to be built now so he can test on his real phone ("build a version now so I can test these things"). Release v1.1.0 (pubspec 1.1.0+9, versionCode 9) is built from main as a TEST release, containing the UI/UX redesign (R-243), golden palm icon (R-158) and live notification + daily-rate card (R-244). This one release overrides the D-044 "release only with zero Partial/Missing" condition — the owner gave his explicit say-so for this release. It is honestly labelled a test release: parity audit V2 still shows 11 In progress + 2 Planned (docs/PARITY_AUDIT_V2.md), and the 12 blocking items are still open. The standing rule is unchanged: any future release still needs the owner's explicit word.
- Reason: The owner needs a real build on his phone to test device registration, SMS reading, the background engine, the new notification and icon, and phone-to-Windows sync — none of which can be verified on the build machine.
- Alternatives considered: Wait until the audit is fully clean (rejected: the owner explicitly asked for a test build now, and real-device testing is itself how several blocking items get verified).
- Known limitation: the R-123 Kotlin paging change is uncompiled on this VM (no Android SDK) — the Actions Android build is the compile check; if it fails, the release is fixed and retagged, not claimed.
- Related requirements: R-245, R-243, R-158, R-244

### D-046: Confirm-first bank account discovery (replaces auto-create)
- Date: 2026-12-10
- Status: Active
- Decision: After testing v1.1.0 the owner reported the app had automatically identified and saved ALL his bank accounts, which he did not want. From now on no account is ever created automatically: the inbox scan only DETECTS candidate accounts from message bodies (body-only detection, sender never a filter — unchanged), and the owner confirms each one on a review page before it is created with its transactions applied. Skipped candidates are remembered (SharedPreferences 'discovered_bank_accounts') and shown again later as "discovered, not added", never silently re-created. The old auto-create rule (R-029, v0.1.2) is Superseded by R-246. Existing accounts and transactions on the owner's phone are never touched by this change.
- Reason: The owner wants to choose which of his accounts the app manages; auto-creating all of them took that choice away.
- Alternatives considered: Keep auto-create but add a delete flow (rejected: deletion after the fact is not consent, and the owner explicitly asked for confirm-first). Auto-create only the first account (rejected: same problem, smaller).
- Known limitation: Confirm creates the account from the OLDEST stored message's balance and applies stored messages oldest-first, because applyBankSms's stale guard would otherwise silently drop older transactions. Candidates store their own messages, because the R-123 checkpoint sweep advances past them.
- Related requirements: R-246, R-029 (Superseded), R-012

### D-047: Assets two-section layout + only post-install transactions need a reason
- Date: 2026-12-10
- Status: Active
- Decision: (1) The Assets page is two sections: bank accounts FIRST with their own per-bank gradient cards and ALL transactions below them (newest-first, new ones marked "جدید", every row naming its bank), then the personal-assets section showing only owner-registered assets. The reason sheet and cheque/installment links are unchanged — the owner said that mechanism was excellent. (2) Only transactions arriving AFTER the app is installed need a reason: a first-install timestamp (install moment) is recorded after the permission gate + PIN; SMS dated before it are historical — they still set the opening balance and discover candidates, but never ask for a reason and never count in the notification. On upgrade from v1.1.0 (accounts exist, no moment recorded) the moment falls back to the oldest account's createdAtMillis.
- Reason: The owner wants his bank accounts first on the Assets page, and his historical inbox (81 old transactions on v1.1.0) must not be treated as new work.
- Alternatives considered: A fixed cut-off date chosen by the owner (rejected: the install moment is the real boundary and needs no input). Deleting historical transactions (rejected: they are real history and feed the opening balance).
- Known limitation: The install moment is recorded in SharedPreferences; clearing app data resets it, and the fallback then uses the oldest account's creation time again.
- Related requirements: R-247, R-248

### D-048: Remove the chevron affordance app-wide
- Date: 2026-12-10
- Status: Active
- Decision: The owner disliked the arrow/triangle mark next to each tab. ParadiseForwardChevron is deleted and every usage removed (settings, more, dashboard, accounting month stepper — replaced with labelled "ماه قبل" / "ماه بعد" buttons — assets nav rows). Money-direction arrows (up/down on transaction rows) stay: they mark deposit/withdrawal direction, not navigation. docs/DESIGN_SYSTEM.md rule 3 now bans chevrons.
- Reason: The owner asked for it directly; the mark added visual noise next to every tab without carrying information.
- Alternatives considered: Replace chevrons with a subtler affordance everywhere (rejected: nothing was needed — rows are tappable cards and the app bar already signals navigation).
- Known limitation: None.
- Related requirements: R-249

### D-049: Premium notification — white palm small icon, golden palm large icon, headline titles
- Date: 2026-12-10
- Status: Active
- Decision: The owner's lock-screen screenshot of v1.1.0 showed a broken small icon (light-blue circle with a dark square) because Android draws a notification small icon from its alpha channel only and the app passed the full-colour launcher icon. The small icon is now a white palm silhouette on transparent background in all densities (res/drawable-*/ic_notification.png, derived from the golden palm artwork), the large icon is the golden palm (192 px), the accent is the brand emerald #012D28, expanded text uses BigTextStyle, every notification carries a "مشاهده" action opening the Bank SMS review page, and channel names/descriptions are Persian. Titles are real headlines ("متصل به سوپابیس", "N تراکنش جدید", "آفلاین") instead of a repeated "پارادایس". Due alerts get their own notification id (4) so they no longer share the transaction id. The notification count uses the same post-install pending-reason set as R-248, so historical inbox transactions can never inflate it.
- Reason: The owner asked for a premium notification after seeing the broken icon and the inflated "۸۱ تراکنش جدید" count on his lock screen.
- Alternatives considered: Keep the launcher icon and let Android tint it (rejected: that is exactly what produced the broken circle). A monochrome app-icon redraw by hand (rejected: the silhouette derived from the approved palm artwork is the same mark).
- Known limitation: Real lock-screen rendering can only be confirmed by the owner on his phone after the next release; a notification channel's name/description only applies when first created, so phones that already have the old English channels keep those names until app data is cleared. The Kotlin change is uncompiled on this VM (no Android SDK) — the Actions Android build is the compile check.
- Related requirements: R-250, R-244, R-248

### D-050: Epoch-millis local date storage is accepted (R-049)
- Date: 2026-12-10
- Status: Active
- Decision: Local dates stay stored as epoch millis. No ISO-string migration is done and no date storage code is touched. The requirement is closed as Done on this basis: display is always in the Jalali calendar, and server payloads are already ISO-8601 UTC, so the epoch-millis local form loses nothing the app or the server needs.
- Reason: The owner decided Jalali display is what matters and the rest does not. Migrating local storage to ISO strings would touch every date read/write for no user-visible benefit.
- Alternatives considered: Migrate local date storage to ISO-8601 strings (rejected: high-risk, zero user-visible benefit; the server contract is already ISO-8601 UTC).
- Known limitation: None — local storage code was deliberately left untouched.
- Related requirements: R-049

### D-051: Persian UI strings stay hardcoded in code — no locale files (R-000)
- Date: 2026-12-10
- Status: Active
- Decision: Persian user-visible strings stay hardcoded in Dart code. No locale-file refactor is done and no locales/fa.json is created. The TODO in lib/permissions/permission_gate.dart is closed with a comment recording this decision, and the matching stale reference in lib/notifications/paradise_notifications.dart is updated the same way. The R-000 row is closed by this owner decision; its status in REQUIREMENTS.md stays Verified because only the owner changes it.
- Reason: The owner said "whichever is better, you decide". The app is Persian-only (English support was removed by owner decision, D-052), so a locale-file refactor has no benefit — there is no second language to switch to — and only adds risk across ~40 files.
- Alternatives considered: Move every user-visible string into locales/fa.json as AGENTS.md section 10 prescribes (rejected: pure churn with no second locale; the only consumer would be the same Persian text).
- Known limitation: AGENTS.md section 10 and docs/PERSIAN_RTL.md still prescribe locale files for user-visible text; they were not rewritten in this change — this decision (D-051) is the record that overrides them for this app, and they should be updated if the rule is ever revisited.
- Related requirements: R-000, R-053

### D-052: English support removed — the app is Persian-only (R-053)
- Date: 2026-12-10
- Status: Active
- Decision: English support is NOT needed. The English locale is removed: supportedLocales in lib/main.dart is now const [Locale('fa')], and the screenshot test harness in test/screenshots_test.dart — which mirrored the app's MaterialApp locale config — is updated the same way. No English strings ever existed in the app, so nothing else had to change: the Persian locale setup (locale: Locale('fa'), the Global*Localizations delegates, RTL layout) is untouched, as is all Persian text. The R-053 row is closed as Done (not-needed) on this basis.
- Reason: Owner decision — English support is not needed for this app.
- Alternatives considered: Keep the English locale in supportedLocales (rejected: it advertised a language the app cannot actually serve — no English strings exist); build real English strings (rejected: the owner does not want English support).
- Known limitation: None.
- Related requirements: R-053, R-000

### D-053: Bank-card swipe is RTL — `reverse` removed from the pager (R-212b)

- Date: 2026-12-10
- Status: Active
- Decision: The bank-cards pager swipes RIGHT TO LEFT, the Persian RTL standard, and that wins over the minimal-card rule (R-175): the cards themselves stay minimal (bank/name/balance/last-update only), only the swipe direction changes. The fix is removing `reverse: isFaLocale(...)` from the PageView in `lib/pages/bank_accounts_page.dart` — Flutter's default under an RTL Directionality already is RTL-natural (first card on the right, next card to its left, drag-right advances). A scratch probe proved `reverse: true` did the opposite (next card on the right, drag-left advances — LTR behaviour inside a Persian page), which is the "reversed swipe" the owner reported. The photo pagers (`lib/pages/properties_page.dart` detail, `lib/pages/phase5_helpers.dart` viewer) never had `reverse`, so they already follow ambient RTL; a comment now records that on purpose. A widget test (`test/bank_cards_rtl_swipe_test.dart`, 3 tests) pumps the real page with three seeded accounts and proves the RTL order and both drag directions in a Persian (fa) environment.
- Reason: The owner decided RTL swipe wins over R-175.
- Alternatives considered: Keep `reverse: true` (rejected: measured LTR behaviour, not RTL); mirror the cards some other way (rejected: no other change is needed — the default is already RTL).
- Known limitation: Verified in widget tests only; the feel of the swipe on a real phone is the owner's check.
- Related requirements: R-212(b), R-175

### D-054: Manual coordinate fields removed; offline asks the owner to go online (R-085)

- Date: 2026-12-10
- Status: Active
- Decision: The manual latitude/longitude text inputs are REMOVED from the property form (`lib/pages/properties_page.dart`: the `_latitude`/`_longitude` controllers, the two fields, and the old hint text are gone). Coordinates come only from tapping the map picker (`lib/pages/map_picker_page.dart`); the picked point is kept as two plain doubles on the form state and stored on the model exactly as before (latitude/longitude fields on PropertyFile, validation, sync payloads and the detail page are untouched). Owner's rule applied: any part that cannot continue offline must ASK the user to go online — so when offline (map tiles need the internet) the form's location section shows a warning banner asking the owner to go online with a retry button, and the map picker shows an empty state asking the same with a retry button that re-checks connectivity. Both checks share one helper (`lib/sync/online_check.dart`, injectable for tests, fails open when connectivity cannot be determined) and use only design-system widgets. The map-picker hint text now says to go online and retry instead of entering coordinates in the form. Ardabil/Sarein defaults and the single address field are unchanged. Six new widget tests (`test/map_location_offline_test.dart`) prove there is no manual coordinate input and that the offline ask + retry works; grep over `lib/` confirms no manual-coordinate string remains.
- Reason: The owner decided the manual fields go, and that offline the app must ask him to go online rather than offer a manual workaround.
- Alternatives considered: Keep the manual fields as the offline fallback (rejected by the owner — this decision replaces D-024's fallback); disable the map button offline with no explanation (rejected: the owner's rule is to ASK, not to silently block).
- Known limitation: Real map tiles need real internet; the offline/online switch was verified only with faked connectivity in widget tests, not on a device with the network actually off/on.
- Related requirements: R-085, old R-041, D-024

### D-055: Assets top tabs, bank-card carousel, no letter badge (R-252, R-253, R-254)

- Date: 2026-12-10
- Status: Active
- Decision: The Assets page is two SEPARATE sections switched from the top with a premium segmented pill control (`ParadiseSegmentedTabs`, new component in `lib/ui/widgets/paradise_segmented_tabs.dart`): a soft track with a sliding primary pill, icons + labels, 48 dp targets, press feedback, RTL-correct (first tab on the right), reduced-motion respected. It is deliberately not the Obligations page's plain text TabBar (underlined labels, no track, no pill) — the owner said the tabs must be better than that. Only one section shows at a time (AnimatedSwitcher, one scroll controller per tab, FAB only on the personal tab). The bank tab is a swipeable carousel (PageView, viewportFraction 0.92, windowed dots + tappable "۱ از ۴" counter opening the full list), RTL swipe per D-053, and the transactions below belong to the shown card. The gold circular letter badge is gone from every bank card (and from the dashboard account rows): the bank NAME in text is the identifier; the card keeps its per-bank gradient, masked number, Toman balance and last-update line, with a larger name and eye/refresh buttons on soft white discs. The now-unused `bankAvatarInitial` helper is deleted.
- Reason: Owner correction on v1.2.0 — the stacked layout was one long scroll, not two sections; the cards must change by swiping, not stack; the gold letter badge is not needed.
- Alternatives considered: Keep the stacked layout and add a scroll-to-section jump (rejected: the owner explicitly wants two separate sections, not one scroll); reuse the Obligations TabBar as-is (rejected: the owner said to improve the UI, not copy it); keep a small logo mark on the card (rejected: the owner said no badge or logo mark at all).
- Known limitation: The carousel height is fixed (240 dp) rather than measured from the cards; verified only in widget tests and goldens, not on the owner's phone yet.
- Related requirements: R-252, R-253, R-254, R-247 (Superseded), R-212(b), D-053

### D-056: Notification shows the LIVE connection state, the count is pruned everywhere it is computed, no large icon (R-255, R-256, R-257)

- Date: 2026-12-10
- Status: Active
- Decision: (1) LIVE connection state (R-255): `SupabaseBootstrap` now listens to `SupabaseService.isConnected` and refreshes the persistent notification the moment it flips to connected — previously nothing listened to it, so the lock-screen text stayed "آفلاین" until the next page load, and the background SMS engine's refresh (which never initialised Supabase, so it always read offline) overwrote a good "متصل به سوپابیس" text with "آفلاین" whenever a bank SMS arrived while the app was closed. The engine now attempts a best-effort Supabase connect (5-second cap, never throws, never delays the SMS work) before refreshing, so a background refresh reports connected honestly when the network is up. The offline text is kept honest: nothing ever claims "connected" without a successful `Supabase.initialize()`. The server side was verified healthy (Paradise-Flutter ACTIVE_HEALTHY), so a stuck "آفلاین" on the owner's phone means the app's own connect is failing on his network (Iran + VPN, supabase.co slow/blocked) — the bootstrap retry backoff (5/15/30/60/120 s) keeps trying in the background. (2) Notification count (R-256): the historical-pending prune (`pruneHistoricalPendingReasons`) existed but only ran from the standalone BankAccountsPage; the Dashboard (first screen at every launch), the Assets page and the refresher's own count path all read the raw pending list, so the 81 historical entries from v1.1.0's auto-scan were re-counted on every launch. The prune now also runs inside `ServiceNotificationRefresher.refresh()` (no-count path), `DashboardPage._load` and `AssetsPage._loadBankData`, before any count — so the count is only post-install transactions still without a reason, wherever it is computed. (3) Icons (R-257): the white palm small icon is redrawn bigger and bolder — it used to cover only ~55-70% of the canvas (xxxhdpi bbox 54 px of 96), now ~83-88% (light thickening + scale to 85% of the canvas) at all five densities, verified by a pixel test (pure white, coverage >= 75% width). The large icon is removed entirely: both `setLargeIcon` calls and the `largeIcon()` helper are gone from `ParadiseForegroundService.kt`, the `ic_notification_large.png` resource is deleted, and no notification sets one. Emerald accent, BigTextStyle, real title and the "مشاهده" action are unchanged; still no amounts or account/card numbers in any notification.
- Reason: Owner report from his v1.2.0 lock-screen screenshot (2026-12-10, 19:43): notification said "آفلاین" and "۸۱ تراکنش جدید", small icon too small, large palm logo unwanted on the right.
- Alternatives considered: Keep the offline text until a page load refreshes it (rejected: the owner asked why it says offline when the server is up — the text must follow the live state); fake "connected" when init is merely attempted (rejected: dishonest, and the owner must be able to trust the status line); prune only in the refresher (rejected: the Dashboard and Assets page also mark/count "new" from the raw list, so they would still show 81); keep a smaller large icon (rejected: the owner said no large icon at all).
- Known limitation: The Kotlin notification change is uncompiled on this VM (no Android SDK — the Actions Android build is the compile check); the real lock-screen rendering (icon size, no large icon, live status text) can only be confirmed by the owner on his phone after the next release he approves. No release was built or tagged for this fix.
- Related requirements: R-255, R-256, R-257, R-250 (large-icon clause superseded), R-248, R-244, D-049

### D-057: PIN screen — LTR dialer keypad, auto-submit, fingerprint unlock (R-258)

- Date: 2026-12-10
- Status: Active
- Decision: (1) The keypad is a fixed left-to-right telephone dialer (1-2-3, 4-5-6, 7-8-9, 0), wrapped in an LTR Directionality so the RTL app never mirrors it; the old plain Row rendered 3-2-1, which is the "reversed" layout the owner reported from his screenshot. Keys are 76 dp circles with 28 dp Persian digits (ParadiseKeypad tokens). (2) No confirm button: the PIN auto-submits on the last digit. The PIN length is stored on the record (PinRecord.pinLength, set at setup, migrated on the next successful verify), and PinAuth.expectedPinLength tells the screen when the entry is complete. Records without a length fall back to submitting one second after the last keystroke. The setup screen auto-submits when the confirmation reaches the first entry's length. A wrong PIN still shows the field error, counts toward the 5-failure lockout, and clears the field. (3) Fingerprint unlock via local_auth 3.0.2 (new injectable seam lib/auth/biometric_auth.dart; MainActivity is now FlutterFragmentActivity; AndroidManifest gains USE_BIOMETRIC): a fingerprint button under the keypad when biometrics are enrolled; success unlocks exactly like a correct PIN, but only when a device sync key is already stored from an earlier PIN unlock — without one the owner must enter the PIN once first, so biometrics can never skip device registration. Failure falls back to the PIN keypad. No auto-prompt on screen entry: the button is the entry point, keeping the flow deterministic.
- Reason: Owner feedback from his real v1.2.0 PIN screenshot: digits reversed and too small, the bottom button is an extra tap, and fingerprint unlock is needed.
- Alternatives considered: Keep the confirm button and submit on tap (rejected: the owner explicitly asked for immediate unlock on the last digit); store the PIN length as a separate key (rejected: the versioned record JSON already carries it, one place); auto-prompt the biometric dialog on every lock-screen entry (rejected: less predictable, and the button alone satisfies the request); verify-by-debounce only, without storing the length (rejected: a slow typist pausing mid-PIN would burn a failure attempt every time).
- Known limitation: Real fingerprint hardware can only be confirmed by the owner on his phone after the next release; the Windows build of local_auth (Windows Hello) is compiled by CI, not on this VM.
- Related requirements: R-258, R-014, D-022, D-033

### D-058: Full data wipe (owner test/reset) — multi-step confirmation, server wipe first, PIN wiped too (R-259)

- Date: 2026-12-10
- Status: Active
- Decision: (1) The wipe button lives only in the More section, in a red danger zone at the bottom, separated from normal settings; it only opens the confirmation page and never deletes anything by itself, and no other flow can trigger a wipe. (2) Three confirmation steps in order — warning with exact counts, an explicit checkbox that enables the red delete button, then PIN entry verified against the stored salted PBKDF2-SHA256 hash (wrong PIN or lockout aborts with nothing deleted). (3) Order of operations: PIN verify, then online check, then the server wipe via the new `wipe-data` Edge Function (verify_jwt: true AND the D-033 device HMAC proof), and only after the server confirms, the local wipe. If offline, NOTHING is deleted locally — a silent local-only wipe is forbidden, because the owner would believe the server data is gone when it is not. (4) The PIN record itself is wiped, so the next launch is a fresh setup (PIN set again; OS-level permissions stay granted). The install moment is wiped too, so the next launch records a fresh one and old SMS is historical again. (5) User preferences are deliberately kept (theme_mode, autostart_confirmed, windows_autostart, photo_retention_days) — they are preferences, not business data. (6) The server function inlines the device-auth code verbatim: the Management API deploy endpoint stores function files flat, so the `../_shared/device_auth.ts` import does not resolve at deploy time (first deploy failed with "Module not found"); the inlined copy must be kept in sync if D-033 ever changes. (7) This is NOT R-117: R-117 is the customer-delivery handover wipe, which still needs a separate explicit owner order and is a different thing.
- Reason: The owner is testing and needs to wipe and re-enter data easily — right now accounts must be deleted so they are re-discovered and this time registered with his confirmation. A destructive action needs the strongest confirmation the app has (warning + explicit checkbox + PIN) and must never leave the device and the server out of sync.
- Alternatives considered: A local-only wipe with a separate server step (rejected: the owner asked for one button that deletes everything from both places, and a half-wipe would silently re-upload local data on the next sync); keep the PIN after the wipe (rejected: a wiped device that still opens with the old PIN is not a fresh setup, and the device sync key is derived from the PIN, so keeping it would leave a stale registered key); offer an explicit local-only wipe when offline (rejected for now: the offline path aborts with an honest message instead — simpler and impossible to misunderstand).
- Known limitation: A live successful wipe was NOT tested — no registered owner device key exists here (device_auth has 0 rows) and a real wipe would delete the owner's server data; the owner confirms it on his phone after the next release he approves. The 401 gates were verified live (unsigned, wrong proof, missing proof headers).
- Related requirements: R-259, R-117 (different wipe, still owner-order only), R-246 (confirm-first discovery), R-248 (install moment), D-033, D-012, D-010

### D-060: public.people dropped after a verified backup — the server side of the People removal (R-266)

- Date: 2026-12-11
- Status: Active
- Decision: (1) The obsolete `public.people` table (the server counterpart of the removed People section, R-260) is DROPPED on the owner's explicit chat approval, after a full backup was taken and verified. (2) Execution order: backup first (Management API `database/query` full dump — the table turned out to hold 0 rows; also verified 0 referencing foreign keys and 0 views, so `drop table ... cascade` could not break anything), then a repo commit with the migration `20261211000001_drop_people.sql` and the person branches removed from sync-ingest / sync-pull / wipe-data, then the three functions REDEPLOYED FIRST via the Supabase CLI (`npx supabase functions deploy <slug> --yes`, run from the repo ROOT — the CLI bundles the `../_shared/device_auth.ts` import properly, unlike the flat Management API multipart path that forced wipe-data's inline copy), and only then the migration applied — zero-gap: the new functions work fine while the old table still exists, but the old functions would 500 if the table were dropped first. (3) Contract notes: sync-ingest now rejects a 'person' entry with a clean 400 (an old app build with a pending person outbox entry fails its sync until the v1.3.0+11 build is installed); sync-pull's snapshot no longer carries the 'people' key; wipe-data's counts no longer carry it; the app's parsers treat both shapes as legacy-tolerant (covered by test/data_wipe_test.dart, which still feeds a legacy response with 'people': 1).
- Reason: The owner ordered "backup and clean the people table, until it is done" in chat — the exact pre-approved gate recorded in R-265. Keeping a dead table with its RLS state would invite accidental writes and confuse future audits; every consuming code path had already been removed app-side in R-260.
- Alternatives considered: Keep the table but deny access via RLS (rejected: dead schema is worse than no schema — migrations, wipe lists and function allowlists would carry a permanent lie); truncate instead of drop (rejected: the table is dead forever, People will not come back — deals and obligations carry names as plain text by design); drop the table before redeploying the functions (rejected: the gap would make sync-pull 500 for any sync in between).

### D-059: One row-opening motif — the ParadiseIconTile — and the sheet/dialog motion contract (R-263, R-264)

- Date: 2026-12-11
- Status: Active
- Decision: (1) Every tappable menu/list row in the app opens with a ParadiseIconTile: a soft-tinted rounded square (default 40 dp, corners = size/5 per the Trigen nested-corner harmony) holding the leading icon. The tone is semantic and palette-locked (primary/gold/success/warning/danger/info/neutral) — there is no arbitrary-colour constructor, so a row can never drift off-token. Scales: 32 dp compact rows, 44/56 dp headers, 72 dp for the property no-photo fallback (same silhouette as the photo thumbnail — the round CircleAvatar is gone app-wide). The tile is decorative and sits inside the card that owns the tap target; no chevron ever follows (R-249 stays). (2) The sheet and the dialog honour the app-wide reduced-motion contract explicitly: showParadiseSheet passes a sheetAnimationStyle (250 ms in/out, AnimationStyle.noAnimation when MediaQuery.disableAnimations) and showParadiseDialog builds an explicit DialogRoute (150 ms fade, instant when disabled) — because Material's showModalBottomSheet/showDialog never read disableAnimations themselves. Page transitions, staggered lists, press feedback, count-up money, skeletons and the bottom-nav animation were audited and already met the Trigen budget (150-500 ms, transform/opacity only).
- Reason: The owner asked for a refined, professional, smooth redesign of ALL pages per the UI-UX-Trigen guide. Trigen's visual-structure rule is that repeated rows share one opening motif so the eye scans by colour and shape before reading; every page had its own leading element (bare icons, circles, nothing), which read inconsistent. The circles also violated the nested-corner harmony. On motion, reduced-motion support was verified with widget tests because the framework defaults silently break the contract.
- Alternatives considered: Chevron affordances on rows (rejected: explicitly removed app-wide by R-249, enforced by test/chevron_removal_test.dart); per-page bespoke leading elements like the deals commission donut (kept where the element already carries data — the donut shows progress, not just decoration); larger animated entrance for tiles (rejected: the staggered entrance already covers list reveal, and nested animation would double the motion).
- Known limitation: No real device on the build VM — the owner confirms the visuals on his phone/PC after the v1.3.0+11 build he approves.
- Related requirements: R-263, R-264, R-262, R-249, R-254, D-041

### D-061: Wipe registers first, the offline notification is diagnosed honestly, legacy person outbox entries are dropped (R-267, R-268, R-269)

- Date: 2026-12-11
- Status: Active
- Decision: (1) Wipe (R-267): the wipe never attempts the server call with a proof known to fail. Before calling wipe-data, DataWipe derives the sync key from the PIN the owner just entered (which also repairs a key that was never stored or went stale) and confirms it with pin-register; registration failure aborts with the specific outcome notRegistered and deletes nothing. The invoker now throws EdgeFunctionException carrying the HTTP status, so a 401 from wipe-data is reported as "device not registered" and any other status keeps its number in the Persian error. The live cause was verified, not guessed: device_auth has 0 rows on the live project, so the owner's v1.3.1 wipe failed at the proof check with 401 — and registration only ever ran from the upload path, which never runs while the app cannot connect (item 6), so the two failures are one chain. (2) Offline notification (R-268): the connect itself was the broken part, not the R-255 listener. The old caps (8 s initialize, 10 s bootstrap attempt, 5 s background engine) were all too short for the owner's network path (Iran + VPN, supabase.co slow/blocked), and initialize() swallowed every failure, so the offline text was honest but undiagnosable. Now a lightweight reachability probe (plain GET of the Auth health endpoint, 10 s; any HTTP answer proves the path works) runs before the heavy GoTrue restore, the caps are 30 s / 60 s / 20 s, and every attempt records diagnostics (last attempt, last success, last error kind: timeout / unreachable / no_key / failed) shown live in a new Settings diagnostics view in the Sync section (status, last success in Jalali + time, last error in plain Persian, device registration, pending outbox count; no amounts or account numbers). "Connected" is still claimed only after a real successful initialize. Also fixed in passing: _setting() threw NotInitializedError when no .env was ever loaded (release builds carry none) instead of returning "no key" — now guarded, and the failure is recorded as the 'no_key' diagnostic. (3) Person outbox loop (R-269): the uploader drops legacy entries the server no longer accepts ('person', and 'delete' for the dropped 'people' table) instead of retrying them forever — the sweep runs at the top of uploadOutbox, before any network check, so legacy entries are cleaned even while offline; a legacy person trash_record still uploads (the server accepts any non-empty trash kind), and phase5_sync no longer queues a server-row delete for a person at all ('people' out of deletableSyncTables, 'person' out of trashKindToSyncTable).
- Reason: The owner tested v1.3.1 on his phone and reported the wipe failure and the still-offline notification with screenshots; the 7-transaction count was explicitly NOT treated as a bug (he thinks it is right). Each fix targets the verified mechanism — the 0-row device_auth table, the too-short timeouts on a slow path, the silent initialize, the 400-looping legacy entries — instead of re-trying the already-fixed listener or faking a connected state.
- Alternatives considered: Re-registering only from the upload path and telling the owner to sync first (rejected: the wipe is exactly the flow that needs registration, and the upload path is the one that never runs while offline); showing "connected" after a successful probe alone (rejected: the probe only proves the network path, not a Supabase session — the notification must keep meaning a real initialize); keeping the 8-second caps and relying on the retry backoff (rejected: every attempt was cut off at the same point, so retrying could never succeed); keeping legacy person entries queued until the owner installs a new build (rejected: they would keep firing the repeated-failure notification at 3 attempts on every run).
- Known limitation: No real device on the build VM — whether the notification flips to "متصل به سوپابیس" on the owner's network, and whether the real wipe succeeds on his phone, can only be confirmed by the owner after the next release he approves. No release was built or tagged in this session.
- Related requirements: R-267, R-268, R-269, R-255, R-259, R-266, R-260, R-019, R-020, D-033, D-056
