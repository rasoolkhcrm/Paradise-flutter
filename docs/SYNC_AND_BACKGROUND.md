# Offline-first sync, background service and permissions — design note

Status: design only. The outbox model (`lib/sync/sync_outbox.dart`) and the
permission gate (`lib/permissions/permission_gate.dart`) exist as code.
The background service (`lib/background/background_service.dart`) is a
stub marked Planned. The Supabase upload worker is not built yet.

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

## 4. What is NOT built yet

- The Supabase upload worker exists as a minimal version:
  `SupabaseService.uploadOutbox` in lib/supabase/supabase_service.dart
  uploads queued entries to the `sync_outbox` table and removes an
  entry only after Supabase confirms it. It is currently blocked by
  design: RLS is enabled on the new project's tables with no
  permissive policies yet, so anon-key uploads are rejected and the
  entries stay queued. Authenticated policies (or an Edge Function
  write path) are a later phase — do NOT "fix" this with a public
  policy (see D-010).
- The Android foreground service and the notification sender.
- Connectivity listening (detecting when the internet returns).
- Windows autostart.
