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
- Status: Active
- Decision: The `sync-ingest` Edge Function (`supabase/functions/sync-ingest/index.ts`) is the ONLY write path into the financial tables (`bank_accounts`, `transactions`). The Flutter app calls it with the anon key via `client.functions.invoke('sync-ingest', ...)`; the function validates every entry strictly (whole request rejected with 400 on any invalid entry, nothing partially applied), upserts `bank_accounts` by id, and inserts `transactions` with `onConflict: 'sms_hash'` ignore so a re-sent SMS is skipped, never duplicated. RLS stays enabled on all three tables with deliberately NO permissive policies, so the anon key can neither read nor write them directly. The service_role key is read only from the Edge Function runtime environment (`SUPABASE_SERVICE_ROLE_KEY`, injected automatically by Supabase); it is never hard-coded, never committed, and never appears in the app. Migration `20261210000002_rls_and_sync.sql` adds the `balance_rial >= 0` and `amount_rial <> 0` check constraints and documents the closed-RLS rule. PIN / authenticated access is still missing and remains a later phase.
- Reason: Direct client writes were rejected by RLS by design (D-010); the app needs a write path that does not open the tables to anyone holding the anon key. A validating Edge Function with the service_role key keeps the tables closed while letting the app sync.
- Alternatives considered: Permissive "allow all" policies so the client could write directly (rejected: it would expose financial data to anyone with the anon key); setting `SUPABASE_SERVICE_ROLE_KEY` as a custom project secret (rejected by the platform: the `SUPABASE_` prefix is reserved and the Management API returns 400 — Supabase injects the key into Edge Functions automatically, so no custom secret is needed).
- Related requirements: R-006, R-008, R-013, R-019, R-023

### D-013: Release workflow passes Supabase values and builds on Flutter 3.50.2
- Date: 2026-12-10
- Status: Active
- Decision: The release workflow (`.github/workflows/release.yml`) passes `--dart-define=SUPABASE_URL=${{ secrets.SUPABASE_URL }} --dart-define=SUPABASE_ANON_KEY=${{ secrets.SUPABASE_ANON_KEY }}` to both the Windows and Android builds, using the GitHub Actions secrets SUPABASE_URL and SUPABASE_ANON_KEY (set 2026-12-10, names verified, values never printed or committed). Both jobs use Flutter 3.50.2 (stable), the version verified locally on this VM (`flutter analyze` 0 errors, `flutter test` 104/104 at the time), instead of the 3.27.0 from the first workflow version. The Android and Windows platform runners (`android/`, `windows/`) were generated with `flutter create` on 2026-12-10 — the repo previously had only SMS snippets and no runnable app, so the workflow could never have built. The SMS channel file was moved into the Android source set (`android/app/src/main/kotlin/com/paradise/paradise/ParadiseSmsChannel.kt`) and wired into MainActivity; the SMS permissions were merged into the real `AndroidManifest.xml`.
- Reason: Release builds need the Supabase URL and anon key to connect; without the dart-define values they would run offline-only. Flutter 3.50.2 matches the locally verified SDK, so CI builds the same code that passed here. The runners were missing entirely, which would have failed both build jobs.
- Alternatives considered: Keep Flutter 3.27.0 in CI (rejected: the generated Android project targets newer Gradle/Kotlin versions from Flutter 3.50); hard-code the Supabase values in the workflow (rejected: the repo is public).
- 2026-12-10 fix: the first v0.1.0 run failed in the Windows job at "Set up Flutter" because flutter-action's setup script calls `unzip`, which is not on PATH in the Git Bash of windows-latest runners (`setup.sh: line 54: unzip: command not found`, exit 127). The Android job succeeded in the same run, proving the keystore restore, versionCode check and APK build work. Fixed by adding Git for Windows' usr/bin folder (which ships unzip.exe) to PATH in a step before "Set up Flutter".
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
- Related requirements: R-014, R-021, R-020, old R-211

### D-021: Android foreground service keeps the process alive; no background Flutter engine yet
- Date: 2026-12-10
- Status: Active
- Decision: The background service is a native Android foreground service (`ParadiseForegroundService`, `ParadiseBackgroundChannel`, `ParadiseBootReceiver`, under `android/app/src/main/kotlin/com/paradise/paradise/`), started from Dart (`BackgroundService.start()`) only after the permission gate passes, with a persistent ongoing notification ("Paradise is running — bank SMS are monitored"), START_STICKY so Android recreates it if killed, type dataSync (declared in the manifest, with the FOREGROUND_SERVICE_DATA_SYNC permission), and a BOOT_COMPLETED receiver (RECEIVE_BOOT_COMPLETED permission) that restarts it after a reboot. It respects the ignore-battery-optimisation and auto-start permissions the gate already required: with those granted, Android leaves the service alone. Every Dart call is best-effort and never throws; on Windows start is a no-op. Honest limit: the service keeps the app process alive so the existing in-app SMS listener keeps running, but it does NOT host its own background Flutter engine. If Android kills the process anyway, or before the first launch after a reboot, SMS received in the meantime are NOT lost — the bank accounts page re-scans the whole inbox when it opens and applies every missed message, and the snapshot re-enqueues them for sync. A background engine that applies SMS while the UI is destroyed is a later step, not this one.
- Reason: A foreground service is the Android-sanctioned way to stay alive; the owner needs the app always active so no bank SMS is missed. Building a background Flutter engine (a second engine, plugin registration, background isolate lifecycle) is a bigger step with its own failure modes, and the inbox re-scan already guarantees no SMS is ever lost — so the service ships now with the limit stated, instead of the app having no background presence at all.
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
