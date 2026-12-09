# Offline-first sync, background service and permissions — design note

Status: design plus the Edge Function write path. The outbox model
(`lib/sync/sync_outbox.dart`) and the permission gate
(`lib/permissions/permission_gate.dart`) exist as code. The
background service (`lib/background/background_service.dart`) is a
stub marked Planned. The Supabase upload worker
(`SupabaseService.uploadOutbox`) now calls the `sync-ingest` Edge
Function instead of writing to the tables directly (D-012) — but the
function itself is not deployed yet: this VM has no Supabase CLI, so
deploy it with
`supabase functions deploy sync-ingest --project-ref rswkfachflzbpzzhhesg`
from a machine with the CLI, then verify the write path end to end.

Related requirements: R-008, R-019, R-020, R-021. Decision: D-008.

## 1. Offline-first (R-019)

The app is local-first:

- Every change the user or an SMS makes is written to local storage first.
  The app works fully offline with no problem.
- Every local change also creates one entry in the sync outbox
  (`lib/sync/sync_outbox.dart`). The outbox is the single source of
  "what has not reached Supabase yet".
- When the internet connects, the outbox uploads itself to Supabase
  automatically, oldest entry first. There is no manual sync button.
- An entry leaves the outbox only after Supabase confirms it. A failed
  entry stays queued, its attempt count grows, and it is retried later.
  Nothing is ever deleted from the outbox just because it failed.

## 2. Background service and notifications (R-020)

The app must always run in the background and send notifications to
the user (for example when a new bank transaction arrives).

Planned, not built yet. The platform work needed is:

- Android: a foreground service (Android 14 needs the
  `FOREGROUND_SERVICE` manifest permission), the `POST_NOTIFICATIONS`
  runtime permission, `RECEIVE_BOOT_COMPLETED` so the service restarts
  after a reboot, and wiring in `MainActivity` / the Android manifest.
  The old Paradise Kotlin app already did this with a foreground
  service; the Flutter version must match that behaviour, not copy
  its code blindly.
- Windows: the app must start with Windows (autostart) or the user
  must open it; there is no Android-style background service on
  Windows. This is still an open design point — do not claim Windows
  runs in the background until it is built and tested.

## 3. Permission gate (R-021)

The app must NOT start working until the owner has granted ALL
permissions, because it is very important that the app is always
active. The required permissions, in the exact order the owner set,
are:

1. Notifications
2. SMS (`READ_SMS` + `RECEIVE_SMS`)
3. Ignore battery optimization (`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`,
   so the background service is not killed)
4. Auto start (manufacturer auto-start / allow background start, for
   example Xiaomi, Oppo, Vivo, Huawei)

- The gate lives at the app entry point (`lib/main.dart`): the home
  screen is `PermissionGate`, and `BankAccountsPage` is only mounted
  after the gate passes. The gate checks all four and requests them
  one by one in that order, and keeps the app on the permission
  screen until all are granted.
- Steps 1-3 are real runtime permissions, checked and requested with
  `permission_handler`. The Android manifest declares them in
  `android/AndroidManifest-sms-snippet.xml`, together with
  `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_DATA_SYNC` (API 34+)
  for the background service.
- Step 4 (auto-start) is different and must not be misrepresented:
  auto-start has NO runtime permission dialog on Android. It is a
  manufacturer setting the owner must enable manually in the system
  settings. The in-app guide says: open the phone settings, go to
  Apps, open Paradise, and turn on auto-start; the exact path varies
  by manufacturer. The gate counts auto-start only when the owner
  confirms they enabled it, and it cannot verify it by code.
- On Windows, SMS and the Android-only steps do not apply, so the
  gate only checks the permissions that exist on the current
  platform. It never blocks Windows forever waiting for an
  Android-only permission.
- If a permission is denied, the gate shows a screen that explains why
  it is needed and offers two actions: ask again, or open the system
  settings. No SMS scanning, no sync and no background work starts
  from the gate screen.
- The gate checks the permissions again every time the app comes back
  to the foreground, because the owner can revoke a permission in the
  system settings at any time.

## 4. The sync write path (D-012)

- The app never writes to the tables directly. RLS is enabled on
  `bank_accounts`, `transactions` and `sync_outbox` with deliberately
  NO permissive policies, so the anon key cannot read or write them.
- The only write path is the `sync-ingest` Edge Function
  (`supabase/functions/sync-ingest/`). `SupabaseService.uploadOutbox`
  in lib/supabase/supabase_service.dart calls it with
  `client.functions.invoke('sync-ingest', body: {'entries': [...]})`,
  one entry per call, oldest first. Each local `OutboxEntry` is sent
  as `{entity, entity_id, payload}`; `entity` must be
  `bank_account` or `transaction`.
- The function validates every entry strictly before writing
  anything: a bank account needs a uuid id, a non-empty bank name, a
  null or exactly-4-digit last4, and a balance `>= 0`; a transaction
  needs uuid ids, a non-zero amount, a balance `>= 0` or null,
  direction `in`/`out`, an optional sms hash, and an optional ISO
  timestamp. Any invalid entry rejects the whole request with 400
  and nothing is applied.
- Valid bank accounts are upserted by id; valid transactions are
  inserted with `onConflict: 'sms_hash'` ignore, so a re-sent SMS is
  skipped, never duplicated. The function answers
  `{applied, skipped, errors}`.
- An entry leaves the local outbox only after the function confirms
  it (applied, or skipped because it was already stored). On any
  failure the entry stays queued, its attempt count grows, and it is
  retried later. Nothing is ever deleted from the outbox just
  because it failed.
- The function writes with the service_role key, which Supabase
  injects into the Edge Function runtime (`SUPABASE_SERVICE_ROLE_KEY`)
  and which bypasses RLS. The key never appears in the app, the
  repo, or logs, and it must not be set as a custom project secret
  (the `SUPABASE_` prefix is reserved). Owner PIN / authenticated
  access is still a later phase.
- Not deployed yet: this VM has no Supabase CLI, and the Management
  API cannot deploy function code. Deploy with
  `supabase functions deploy sync-ingest --project-ref rswkfachflzbpzzhhesg`,
  then verify end to end with one valid and one invalid call. Until
  then, a direct anon-key insert is still rejected by RLS — that is
  the secure default, not a bug.

## 5. Background connect with retry (R-028, D-015)

The app opens offline immediately and never waits for Supabase at
startup — not even with a timeout. `SupabaseBootstrap`
(`lib/supabase/supabase_bootstrap.dart`) shows its child on the
very first frame, with no loading screen at all, and starts the
connection in the background (fire-and-forget) after the child is
shown. `SupabaseService.initialize()` keeps its own 8-second
timeouts as a first defence, and each background attempt is
bounded by a 10-second timeout so a hung attempt is abandoned
and retried.

If the first background attempt fails (no internet), the
bootstrap keeps retrying in the background with a growing
backoff — 5s, 15s, 30s, 60s, then 120s — until it connects at
the first opportunity. The delays grow so a phone with no
internet does not retry in a tight loop and drain the battery.
When the connection succeeds, the sync outbox is uploaded
through `SupabaseService.uploadOutbox`. The retry loop never
blocks the UI and never shows a loading screen; when init fails
or there is no internet, nothing changes on screen and the app
just keeps working offline.

This is the fix for the bug the owner reported on v0.1.0
(2026-12-10): after confirming auto-start, the app showed only
a bare loading spinner forever because the old bootstrap
awaited `Supabase.initialize()` with no timeout and it hung on
a slow or blocked network.

## 6. What is NOT built yet

- The `sync-ingest` Edge Function is written but not deployed (see
  section 4 for the deploy command).
- The Android foreground service and the notification sender.
- Connectivity listening (detecting when the internet returns).
- Windows autostart.
