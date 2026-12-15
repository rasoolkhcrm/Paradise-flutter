// Paradise — Flutter app entry point.
//
// Persian-first, offline-first real-estate management and accounting.
// Money rule (binding): amounts are stored as integer Rial
// everywhere (1 Toman = 10 Rial) and displayed in Toman, truncated
// toward zero, never rounded — see lib/ui/paradise_format.dart.
// Bank detection works from the SMS body alone; the sender is never
// required — see lib/sms/bank_detector.dart.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pbkdf2_native.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/background/background_sms.dart';
import 'package:paradise/background/windows_autostart.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/storage/local_schema.dart';
import 'package:paradise/storage/photo_migration.dart';
import 'package:paradise/supabase/supabase_bootstrap.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/online_check.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/screen_security_store.dart';
import 'package:paradise/ui/theme_mode_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Background SMS entry point (old R-020, D-021): the Android
/// foreground service runs this Dart entry point in a background
/// Flutter engine when an SMS arrives while the app process is
/// dead, so the message is applied without opening the app. See
/// lib/background/background_sms.dart.
///
/// When the work is done, Dart tells the native side through the
/// `paradise/android/background` channel (`backgroundSmsDone`) so
/// the service can destroy the engine; if that call fails, the
/// native watchdog destroys it anyway.
@pragma('vm:entry-point')
Future<void> smsBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await backgroundSmsMain();
  try {
    await const MethodChannel(
      'paradise/android/background',
    ).invokeMethod('backgroundSmsDone');
  } catch (_) {
    // The native watchdog destroys the engine when Dart never
    // reports done; a missed notification is not an error.
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Native PBKDF2 for the PIN unlock (R-343): on Android the
  // 600,000-iteration hash is computed by the platform crypto
  // (a few hundred milliseconds) instead of pure Dart (~2
  // seconds on the owner's phone). Same algorithm, same
  // iterations, identical output; every other platform and any
  // native failure falls back to pure Dart. Installed before
  // the lock screen can appear.
  installNativePbkdf2();
  // Local schema version (F-43): stamp/migrate at startup; a
  // stamp from a newer build (downgrade) leaves data untouched
  // and JsonStore refuses to overwrite it.
  try {
    final prefs = await SharedPreferences.getInstance();
    stampLocalSchemaVersion(
      prefs.getInt(localSchemaVersionKey),
      (version) => prefs.setInt(localSchemaVersionKey, version),
    );
  } catch (_) {
    // The app still opens; the stamp retries next launch.
  }
  // The theme mode (old R-053, R-207): system / light / dark,
  // stored on the device; the app root listens to the controller.
  try {
    await ThemeModeController.instance.load();
  } catch (_) {
    // System mode stays; the app still opens.
  }
  // Screenshot blocking (R-339): the owner's opt-in choice
  // (default off) is loaded and applied to the window before
  // the first frame. MainActivity already applied the same
  // stored value natively in onCreate; this keeps the Dart
  // controller (and the settings switch) in sync with it.
  try {
    await ScreenSecurityController.instance.load();
  } catch (_) {
    // Screenshots stay allowed; the app still opens.
  }
  // Windows autostart (Phase 7): re-apply the stored choice at
  // every launch, so an in-place upgrade (new app path) keeps the
  // registry entry pointing at the current install. Best-effort
  // and Windows-only; the app opens whatever happens.
  if (Platform.isWindows) {
    try {
      await WindowsAutostart().applyOnStart();
    } catch (_) {
      // The app still opens; the owner can re-enable it in Settings.
    }
  }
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
  // F-14: a wipe left partial by a previous launch keeps sync
  // quiesced until the owner resumes/re-runs it, so the local
  // data awaiting deletion cannot re-upload over the server
  // wipe. Restored before the coordinator exists.
  try {
    await DataEpoch.restoreQuiesceFromPrefs(
      await SharedPreferences.getInstance(),
    );
  } catch (_) {
    // Startup continues; the wipe page remains reachable.
  }
  SyncCoordinator.configure(outbox: PersistentOutbox.instance);
  SyncUploadScheduler.configure(
    upload: () => SyncCoordinator.instance.syncNow(),
    // F-32 retry/quarantine wiring: work still queued after a
    // run retries with backoff; a quarantined entry wakes the
    // scheduler when its quarantine expires.
    pendingWork: () =>
        PersistentOutbox.instance.actionablePendingCountAt(
              DateTime.now().millisecondsSinceEpoch,
            ) >
            0 ||
        PhotoUploadQueue.instance.pendingCount > 0,
    nextQuarantineExpiry: () {
      int? earliest;
      for (final entry in PersistentOutbox.instance.entries) {
        final until = entry.quarantinedUntilMillis;
        if (until > 0 && (earliest == null || until < earliest)) {
          earliest = until;
        }
      }
      return earliest == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(earliest);
    },
    // R-328: a real HTTP probe verifies "offline" reports from
    // connectivity_plus — on the owner's phone a VPN tunnel makes
    // the plugin report `none` while the internet works, and the
    // outbox (and the connectivity-regain upload) must not stay
    // stuck on that wrong answer.
    verifyOnline: probeRealInternet,
  );
  // Reason/link metadata edits trigger an upload run right away
  // (the coordinator's parity enqueue carries the bumped
  // document); without this a typed reason on an online device
  // waited for the next connectivity event to reach Windows.
  LedgerStore.onMetadataChanged =
      () => SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
  // F-33: the legacy photo migration and the expired-trash
  // purge (which enqueues sync deletes) used to run here,
  // before the permission gate and PIN — contradicting "must
  // not start working until all four permissions are
  // granted". They now run once after gate+PIN, from
  // ParadiseApp's onUnlocked (see _runPostUnlockWorkOnce).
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
/// The theme follows the owner's stored choice (system / light /
/// dark, old R-053) and rebuilds when the settings page changes it.
///
/// Stateful only to carry the notification deep-link target
/// (R-244, R-345): when the owner tapped the persistent
/// notification («مشاهده», the card body or «ثبت دلیل») or a
/// transaction alert, the app opens the matching page instead
/// of the home tab — after the permission gate and PIN unlock,
/// which mount before the shell.
class ParadiseApp extends StatefulWidget {
  const ParadiseApp({super.key});

  @override
  State<ParadiseApp> createState() => _ParadiseAppState();
}

class _ParadiseAppState extends State<ParadiseApp> {
  /// Deep-link target from a notification tap (R-244, R-345):
  /// 'bank_sms' («مشاهده») or 'add_reason' (notification body /
  /// «ثبت دلیل»). The nonce increments per tap so a repeated tap
  /// on the same target still navigates. The shell only mounts
  /// after the permission gate and the PIN unlock, so the target
  /// is honoured after unlock, never instead of it.
  String? _launchTarget;
  int _launchNonce = 0;
  bool _postUnlockWorkDone = false;

  /// Work that must wait for gate+PIN (audit F-33), once per
  /// process: legacy photo migration (repointing queue /
  /// registry / trash), expired-trash purge with its sync
  /// enqueue, and the background due-alert schedule (F-35).
  void _runPostUnlockWorkOnce() {
    DueAlertScheduler.instance.start();
    if (_postUnlockWorkDone) return;
    _postUnlockWorkDone = true;
    unawaited(
      migrateLegacyPhotosAtStartup(Phase5Store(JsonStore())),
    );
    unawaited(
      purgeExpiredTrashAtStartup(
        Phase5Store(
          JsonStore(),
          onSyncEnqueue: (entry) {
            PersistentOutbox.instance.upsert(entry);
            SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
          },
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    // Warm taps (app already running) arrive through the
    // channel; the cold-launch target is read once below.
    BackgroundService.installLaunchTargetHandler();
    BackgroundService.onLaunchTarget = _handleLaunchTarget;
    // Read once: the native side clears the target when it is
    // read, so a later launch never re-opens the same page.
    // Fire-and-forget: a normal launch just stays null.
    unawaited(_readLaunchTarget());
  }

  @override
  void dispose() {
    if (BackgroundService.onLaunchTarget == _handleLaunchTarget) {
      BackgroundService.onLaunchTarget = null;
    }
    super.dispose();
  }

  void _handleLaunchTarget(String target) {
    if (!mounted) return;
    setState(() {
      _launchTarget = target;
      _launchNonce++;
    });
  }

  Future<void> _readLaunchTarget() async {
    final target = await BackgroundService.getLaunchTarget();
    if (target != null && mounted) {
      _handleLaunchTarget(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeModeController.instance.mode,
      builder: (context, themeMode, _) => MaterialApp(
        title: 'Paradise',
        locale: const Locale('fa'),
        supportedLocales: const [Locale('fa')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        // MaterialApp sets the ambient Directionality from the locale,
        // so the whole app lays out right-to-left for Persian.
        theme: paradiseLightTheme(),
        darkTheme: paradiseDarkTheme(),
        themeMode: themeMode,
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
            onUnlocked: _runPostUnlockWorkOnce,
            child: SupabaseBootstrap(
              outbox: _sharedOutbox,
              // The post-connect upload IS the sync coordinator
              // (D-029): upload, then pull, then the photo drain —
              // so a fresh connect also brings the server state to
              // this device.
              uploadOutbox: (_) => SyncCoordinator.instance.syncNow(),
              // The persistent notification can now honestly say
              // "connected" (R-244): refresh its text the first
              // time the background connect succeeds.
              onConnected: () {
                unawaited(ServiceNotificationRefresher().refresh());
              },
              child: HomeShell(
                openTarget: _launchTarget,
                openTargetNonce: _launchNonce,
                // F-35: cleared after use, not reopened on
                // every later unlock.
                onTargetConsumed: () {
                  if (mounted && _launchTarget != null) {
                    setState(() => _launchTarget = null);
                  }
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Purges trash older than one month at startup (old R-047).
/// Returns how many records were purged, or 0 when the purge
/// fails, so a storage problem can never block startup. Kept as a
/// named top-level function so tests can call it directly — widget
/// tests cannot run main().
@visibleForTesting
Future<int> purgeExpiredTrashAtStartup(Phase5Store store) async {
  try {
    return await store.purgeExpired();
  } catch (_) {
    return 0;
  }
}

/// The shared durable outbox. [PersistentOutbox.init] in main() loads
/// the saved queue into this instance before runApp; reading
/// [PersistentOutbox.instance] here returns that same instance.
PersistentOutbox get _sharedOutbox => PersistentOutbox.instance;
