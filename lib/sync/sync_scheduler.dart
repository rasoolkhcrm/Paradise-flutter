// Automatic sync upload trigger (R-019, D-019).
//
// The app never has a manual sync button. Uploads happen:
// - right after the background Supabase connect succeeds
//   (SupabaseBootstrap calls the uploader directly), and
// - whenever connectivity returns, and
// - right after a local change lands while the device is online
//   (the bank accounts page calls [notifyLocalChange] after applying
//   an SMS).
//
// This scheduler owns the second and third triggers. It watches the
// connectivity stream (connectivity_plus): when the device moves from
// offline to online, it uploads. While offline it never attempts an
// upload, so failed attempts — and the repeated-failure notification
// — only ever mean "the server rejected it", not "there is no
// internet". When connectivity cannot be determined (the plugin
// throws on an unsupported platform), it fails open: uploads are
// attempted anyway, and a failure just stays queued.
//
// R-328, the VPN hole: on many Android devices with an active VPN
// tunnel (routine in Iran) connectivity_plus reports `none` while
// the internet works — and then nothing this scheduler watches ever
// flips back to online, so queued entries (the owner saw 15 waiting
// in the notification) never upload and the connectivity-regain
// event never fires. So every place that would act on "offline" now
// verifies with a real HTTP probe first ([verifyOnline], wired to
// probeRealInternet in main()): a probe that says online is treated
// exactly like connectivity reporting online. The verification is
// injectable and null by default, so the existing tests (which fake
// the plugin) keep the old behavior unless they inject a probe.
//
// Uploads run one at a time. A trigger that arrives while an upload
// is running is remembered and runs once right after, so no trigger
// is ever lost and uploads never overlap.
//
// Wiring: configure once in main() with the upload callback, then
// start from SupabaseBootstrap (which runs only after the permission
// gate passes, so no sync ever starts before all four permissions are
// granted, R-021). [notifyLocalChange] is safe to call before
// start or before configure: it does nothing until the scheduler is
// running. The scheduler lives for the whole app lifetime; it is
// never stopped.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

import 'package:paradise/sync/data_epoch.dart';

/// Watches connectivity and triggers outbox uploads at the right
/// moments. Testable: the connectivity stream and the initial check
/// are injectable, so tests can fake offline/online transitions
/// without a real network.
class SyncUploadScheduler {
  SyncUploadScheduler({
    required Future<int> Function() upload,
    Stream<List<ConnectivityResult>>? connectivityStream,
    Future<List<ConnectivityResult>> Function()? checkConnectivity,
    Future<bool> Function()? verifyOnline,
  })  : _upload = upload,
        _connectivityStream =
            connectivityStream ?? Connectivity().onConnectivityChanged,
        _checkConnectivity =
            checkConnectivity ?? Connectivity().checkConnectivity,
        _verifyOnline = verifyOnline;

  static SyncUploadScheduler? _instance;

  /// The shared scheduler, or null before [configure] runs. Use
  /// this from call sites that must be safe before main() runs
  /// (widget tests, the bank accounts page): a missing scheduler
  /// simply means no trigger fires, never a crash.
  static SyncUploadScheduler? get instanceOrNull => _instance;

  /// The shared scheduler. Throws [StateError] before [configure]
  /// runs — main() configures it before runApp, so production code
  /// never sees this. Tests build their own instance instead.
  static SyncUploadScheduler get instance {
    final scheduler = _instance;
    if (scheduler == null) {
      throw StateError(
        'SyncUploadScheduler is not configured yet. '
        'Call SyncUploadScheduler.configure() in main() first.',
      );
    }
    return scheduler;
  }

  /// Creates the shared scheduler. Call once in main() before runApp.
  static void configure({
    required Future<int> Function() upload,
    Future<bool> Function()? verifyOnline,
  }) {
    _instance = SyncUploadScheduler(
      upload: upload,
      verifyOnline: verifyOnline,
    );
  }

  /// True when [configure] (or a direct construction) has provided an
  /// upload callback and [start] has begun listening.
  bool get isRunning => _started;

  /// Last known connectivity: true when online, false when offline,
  /// null when it could not be determined (fail-open: uploads are
  /// attempted). Null before the first check.
  bool? get isOnline => _online;

  final Future<int> Function() _upload;
  final Stream<List<ConnectivityResult>> _connectivityStream;
  final Future<List<ConnectivityResult>> Function() _checkConnectivity;

  /// Real-internet verification for "offline" reports (R-328).
  /// Null (tests, and anything not wired in main) keeps the old
  /// behavior: what the plugin reports is believed as-is.
  final Future<bool> Function()? _verifyOnline;

  bool _started = false;
  bool? _online;
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  bool _uploading = false;
  bool _uploadPending = false;
  Completer<void>? _uploadDone;

  /// Waits until no triggered upload is in flight (audit
  /// F-14): the wipe quiesces first, then awaits this before
  /// the server wipe. False on [timeout] (hung network); the
  /// epoch checks and server guard still protect the wipe.
  Future<bool> waitForIdle({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final done = _uploadDone;
    if (!_uploading || done == null) return true;
    try {
      await done.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  /// Runs a trigger deferred by a wipe quiesce, if any. The
  /// wipe flow calls this after ending a quiesce that did not
  /// complete the wipe, so the trigger is not lost.
  void resumeDeferred() {
    if (_uploadPending && !_uploading && !DataEpoch.isQuiesced) {
      _uploadPending = false;
      unawaited(triggerUpload());
    }
  }

  /// Begins listening for connectivity changes. Idempotent. Does
  /// nothing when already started. The first check also triggers an
  /// upload when the device is already online, so entries queued
  /// while the app was closed upload at startup.
  Future<void> start() async {
    if (_started) {
      return;
    }
    _started = true;
    try {
      _online = _isOnlineResult(await _checkConnectivity());
    } catch (_) {
      // Connectivity cannot be determined: fail open, uploads are
      // attempted and failures stay queued.
      _online = null;
    }
    // The plugin says offline: a VPN tunnel can be hiding the active
    // network (R-328), so verify with a real probe before believing
    // it and suppressing the startup upload.
    if (_online == false) {
      _online = await _verifyOnlineSafe();
    }
    _subscription = _connectivityStream.listen(
      _onConnectivityChanged,
      onError: (_) {
        // A broken stream must not stop the scheduler; explicit
        // triggers (bootstrap, local changes) still work.
      },
    );
    if (_online ?? true) {
      unawaited(triggerUpload());
    }
  }

  /// Stops listening for connectivity changes. Only used by tests;
  /// the app never stops its scheduler — it lives for the whole app
  /// lifetime, so a stop here only exists to keep tests isolated.
  Future<void> stop() async {
    _started = false;
    await _subscription?.cancel();
    _subscription = null;
  }

  /// A local change just landed (an SMS was applied). Uploads now
  /// when the device is online; when the plugin reports offline, a
  /// real probe (R-328) gets the last word — a VPN-hidden network
  /// uploads right away, a genuinely offline device keeps the entry
  /// queued for the connectivity-regain event. Safe before [start]:
  /// does nothing until the scheduler is running.
  void notifyLocalChange() {
    if (!_started) {
      return;
    }
    if (_online == false) {
      final verify = _verifyOnline;
      if (verify == null) {
        return;
      }
      unawaited(
        _verifyOnlineSafe().then((reallyOnline) {
          if (reallyOnline) {
            _online = true;
            unawaited(triggerUpload());
          }
        }),
      );
      return;
    }
    unawaited(triggerUpload());
  }

  /// Runs one upload now, coalescing with a run already in progress.
  /// Never throws: an upload failure stays queued inside the outbox.
  Future<void> triggerUpload() async {
    if (DataEpoch.isQuiesced) {
      // F-14: a wipe owns the data set; defer, never start.
      _uploadPending = true;
      return;
    }
    if (_uploading) {
      _uploadPending = true;
      return;
    }
    _uploading = true;
    _uploadDone = Completer<void>();
    try {
      await _upload();
    } catch (_) {
      // The uploader keeps failures queued; the scheduler never
      // propagates an upload error to its caller.
    } finally {
      _uploading = false;
      final done = _uploadDone;
      _uploadDone = null;
      done?.complete();
      if (_uploadPending && !DataEpoch.isQuiesced) {
        _uploadPending = false;
        await triggerUpload();
      }
    }
  }

  /// Handles one connectivity event. A move from offline to online
  /// triggers an upload; any other change only updates the state. An
  /// event that says offline is verified with a real probe first
  /// (R-328): a VPN tunnel can make the plugin report `none` while
  /// the network works, and that wrong event must not suppress the
  /// uploads of everything queued after it.
  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final wasOnline = _online;
    final online = _isOnlineResult(results);
    if (online || _verifyOnline == null) {
      _online = online;
      if (wasOnline == false && online) {
        unawaited(triggerUpload());
      }
      return;
    }
    unawaited(
      _verifyOnlineSafe().then((reallyOnline) {
        _online = reallyOnline;
        if (reallyOnline) {
          // The plugin lied about offline (VPN, R-328): treat it
          // exactly like connectivity returning — an upload is due,
          // because everything queued since the plugin went
          // "offline" was never uploaded.
          unawaited(triggerUpload());
        }
      }),
    );
  }

  /// Runs the injected real-internet probe, failing open like every
  /// other connectivity answer in this file: a probe that throws
  /// says "undetermined", and undetermined never suppresses an
  /// upload. A null probe is never verified — callers check first.
  Future<bool> _verifyOnlineSafe() async {
    final verify = _verifyOnline;
    if (verify == null) {
      return false;
    }
    try {
      return await verify();
    } catch (_) {
      return true;
    }
  }

  static bool _isOnlineResult(List<ConnectivityResult> results) {
    return results.any((r) => r != ConnectivityResult.none);
  }
}
