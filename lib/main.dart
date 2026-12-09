// Paradise — Flutter app entry point.
//
// Persian-first, offline-first real-estate management and accounting.
// Money rule (binding): amounts are stored as integer Rial
// everywhere (1 Toman = 10 Rial) and displayed in Toman, truncated
// toward zero, never rounded — see lib/ui/paradise_format.dart.
// Bank detection works from the SMS body alone; the sender is never
// required — see lib/sms/bank_detector.dart.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/supabase/supabase_bootstrap.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/ui/paradise_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The durable sync outbox (R-019, D-019): load the queue the
  // previous launch left behind before the app starts, so nothing
  // queued offline is ever lost across a restart. A failed load
  // keeps the in-memory queue; the ledger snapshot rebuilds it.
  try {
    await PersistentOutbox.init();
  } catch (_) {
    // The app still opens offline with an empty in-memory queue.
  }
  // The durable photo upload queue (R-017, old R-040, D-030): photos
  // picked offline wait here until the device is online again.
  try {
    await PhotoUploadQueue.init();
  } catch (_) {
    // The app still opens; photos queue in memory for this launch.
  }
  // Due-alert notification record (old R-104, D-032): which dues
  // were already notified today, so the bell notifies once a day.
  try {
    await DueAlertService.init();
  } catch (_) {
    // The app still opens; dues notify in memory for this launch.
  }
  // The sync coordinator (R-017, D-029): one run uploads the
  // outbox, pulls the server snapshot, and drains the photo queue.
  // The automatic upload trigger (R-019, D-019) IS the coordinator:
  // the scheduler calls syncNow whenever connectivity returns and
  // whenever a local change lands while online. It only starts
  // listening inside SupabaseBootstrap — after the permission gate
  // passes — so no sync starts before all four permissions are
  // granted (R-021).
  SyncCoordinator.configure(outbox: PersistentOutbox.instance);
  SyncUploadScheduler.configure(
    upload: () => SyncCoordinator.instance.syncNow(),
  );
  // Repeated sync failure (R-020): when an entry reaches 3 failed
  // attempts, tell the owner. The entry stays queued; nothing is
  // lost. The hook never throws into the uploader.
  SupabaseService.instance.onRepeatedSyncFailure = (failedCount) {
    unawaited(
      ParadiseNotifications.instance.showSyncProblem(
        failedCount: failedCount,
      ),
    );
  };
  runApp(const ParadiseApp());
}

/// Root widget: Persian locale first, RTL layout, Paradise theme
/// (dark emerald + antique gold on warm stone neutrals, R-207).
class ParadiseApp extends StatelessWidget {
  const ParadiseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Paradise',
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      // MaterialApp sets the ambient Directionality from the locale,
      // so the whole app lays out right-to-left for Persian.
      theme: paradiseLightTheme(),
      // TODO: add a dark theme once the dark R-207 tokens in
      // lib/ui/paradise_theme.dart are verified against the web app's
      // `.dark` block (see the note at the top of that file).
      //
      // Permission gate (R-021, D-008): the app must NOT start working
      // until the owner has granted ALL permissions. BankAccountsPage
      // — and its SMS scanning — is only mounted after the gate passes.
      // PIN lock (R-014, D-022): after the gate, the owner sets or
      // enters the PIN before anything else mounts. Supabase is
      // initialized inside the gate (D-009), so no sync ever starts
      // before all permissions are granted — and no sync, SMS scan
      // or background service starts before the PIN is entered,
      // because SupabaseBootstrap and the service start live behind
      // the PIN lock. The shared persistent outbox is handed to the
      // bootstrap, so the queued changes upload at the first
      // opportunity after the background connect succeeds (R-019).
      // Phase 5 (R-015, R-016): the home shell holds the five
      // bottom-navigation tabs (Home / Assets / Files / Obligations
      // / More, old R-201); the bank accounts page stays reachable
      // from the Assets tab.
      // Not const: the shared outbox is read at build time, after
      // main() loaded it.
      home: PermissionGate(
        child: PinLock(
          child: SupabaseBootstrap(
            outbox: _sharedOutbox,
            // The post-connect upload IS the sync coordinator
            // (D-029): upload, then pull, then the photo drain —
            // so a fresh connect also brings the server state to
            // this device.
            uploadOutbox: (_) => SyncCoordinator.instance.syncNow(),
            child: const HomeShell(),
          ),
        ),
      ),
    );
  }
}

/// The shared durable outbox. [PersistentOutbox.init] in main() loads
/// the saved queue into this instance before runApp; reading
/// [PersistentOutbox.instance] here returns that same instance.
PersistentOutbox get _sharedOutbox => PersistentOutbox.instance;
