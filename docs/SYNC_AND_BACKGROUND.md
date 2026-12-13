# Offline-first sync, background service and permissions — design note

Status: Phase 3 built. The outbox model (`lib/sync/sync_outbox.dart`),
the persistent store (`lib/sync/persistent_outbox.dart`), the payload
builders (`lib/sync/sync_payloads.dart`), the upload trigger
(`lib/sync/sync_scheduler.dart`), the permission gate
(`lib/permissions/permission_gate.dart`), the background service
(`lib/background/background_service.dart` plus the Kotlin service,
channel and boot receiver) and the notifications
(`lib/notifications/paradise_notifications.dart`) exist as code.
The Supabase upload worker (`SupabaseService.uploadOutbox`) calls
the deployed `sync-ingest` Edge Function (D-012) and was verified
end to end, including with payloads built by the real Dart builders
on 2026-12-10 (applied 2, re-send skipped, invalid 400).

Related requirements: R-008, R-019, R-020, R-021. Decisions: D-008,
D-019, D-020, D-021.

## 1. Offline-first (R-019)

The app is local-first:

- Every change the user or an SMS makes is written to local storage first.
  The app works fully offline with no problem.
- Every local change also creates one entry in the sync outbox
  (`lib/sync/sync_outbox.dart`). The outbox is the single source of
  "what has not reached Supabase yet".
- The outbox is DURABLE (D-019): `PersistentOutbox` keeps the whole
  queue as one JSON string in SharedPreferences under the key
  `sync_outbox_v1` (the store this project already uses for the
  ledger and the gate). Entries survive an app restart and an
  in-place upgrade, because SharedPreferences lives in the app-data
  area, not the app folder. The bank accounts page enqueues the
  account and the transaction document after every applied SMS, and
  re-enqueues the whole ledger snapshot after every inbox re-scan —
  so entries applied by older versions are backfilled on the first
  launch of this version. Upsert keeps one entry per record (same
  entity + entityId): an account's entry is replaced with the newest
  balance, and an identical payload is a no-op. A corrupt stored
  queue is dropped, never crashes the app — the ledger snapshot
  rebuilds it.
- Local ledger ids are NOT uuids (`acc-<hash>`, `doc-<hash>`), and
  sync-ingest requires uuids, so `syncUuidForLocalId`
  (`lib/sync/sync_payloads.dart`) maps each local id to one stable
  uuid deterministically (first 16 bytes of its SHA-256, version
  nibble 5, RFC 4122 variant). The same local row always maps to the
  same uuid, so a re-sent account upserts and a re-sent transaction
  is skipped by its sms_hash (the document id). Only kind ==
  'transaction' documents sync: opening and adjustment documents
  only carry money the account upsert already sends. Amounts are
  signed Rial (positive in, negative out); the direction follows
  the sign.
- When the internet connects, the outbox uploads itself to Supabase
  automatically, oldest entry first. There is no manual sync button.
  Three triggers (D-019): right after the background Supabase
  connect succeeds (SupabaseBootstrap), whenever connectivity
  returns (`SyncUploadScheduler` watches connectivity_plus), and
  right after a local change lands while online (the page calls
  `notifyLocalChange`). While offline no upload is ever attempted,
  so a failed attempt always means the server rejected it. Uploads
  run one at a time; a trigger during an upload runs once right
  after.
- An entry leaves the outbox only after Supabase confirms it. A failed
  entry stays queued, its attempt count grows, and it is retried later.
  Nothing is ever deleted from the outbox just because it failed.
  When an entry reaches exactly 3 failed attempts, the owner is
  notified (see section 2).

## 2. Background service and notifications (R-020)

The app must always run in the background and send notifications to
the user (for example when a new bank transaction arrives).

Built 2026-12-10 (D-020, D-021):

- Android: a foreground service (`ParadiseForegroundService`) with a
  persistent ongoing notification ("Paradise is running"), type
  specialUse (R-338: dataSync is capped at 6 hours per 24 hours
  on Android 15+ and cannot start from BOOT_COMPLETED, so it
  cannot keep the monitor always on; onTimeout is implemented
  as defense in depth with a persisted restart, an honest
  paused notification and an alarm retry), START_STICKY, the
  `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_SPECIAL_USE`
  manifest permissions, the
  `POST_NOTIFICATIONS` runtime permission (step 1 of the gate), and
  `RECEIVE_BOOT_COMPLETED` so the service restarts after a reboot
  (`ParadiseBootReceiver`). Dart starts it through the
  `paradise/android/background` MethodChannel
  (`ParadiseBackgroundChannel`, `BackgroundService`), only after the
  permission gate passes — never before all four permissions are
  granted (R-021). Every Dart call is best-effort and never throws;
  on Windows starting the service is a no-op. The service respects
  the ignore-battery-optimisation and auto-start permissions the
  gate already required.
- Notifications (`ParadiseNotifications`) go through the same
  platform channel to the native NotificationManager — no new plugin.
  A new bank transaction notifies with the bank name and direction
  only (no amount ever appears in a notification title or body;
  there is no amount parameter at all in the notification code).
  Only live incoming SMS notify; re-scanned old messages never do.
  A sync problem notifies when one outbox entry reaches exactly 3
  failed attempts: the body says sync is failing and the data is
  still safely queued on the device.
- Honest limit (D-021): the service keeps the app process alive so
  the existing in-app SMS listener keeps running, but it does not
  host its own background Flutter engine. If Android kills the
  process anyway, or before the first launch after a reboot, SMS
  received in the meantime are NOT lost — the bank accounts page
  re-scans the whole inbox when it opens and applies every missed
  message, and the snapshot re-enqueues them for sync. A background
  engine that applies SMS while the UI is destroyed is a later step.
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
  `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_SPECIAL_USE` (API 34+)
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
- Deployed and verified: the function was deployed 2026-12-10 via
  the Management API (ACTIVE, version 2, verify_jwt true) and
  verified end to end (valid applied, re-send skipped, invalid 400,
  anon insert still rejected; test rows deleted, tables empty). On
  2026-12-10 the payloads built by the real Dart builders were
  verified live the same way (applied 2, re-send skipped 1,
  invalid 400, test rows deleted).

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

- A background Flutter engine that applies SMS while the UI is
  destroyed (D-021): the foreground service keeps the process alive,
  and the inbox re-scan covers everything else.
- Connectivity listening is built (`SyncUploadScheduler`); what is
  still missing is a periodic safety-net upload, deliberately left
  out — the three triggers (connect, connectivity regain, local
  change while online) cover every case without a battery-draining
  timer.
- Windows autostart.
