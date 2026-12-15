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
// Timer triggers (audit F-32): a periodic sync every
// [SyncUploadScheduler.periodicInterval] (so idle Windows
// pulls phone changes), a backoff retry while work stays
// pending online, and a wake at quarantine expiry. Still no
// manual sync button — every trigger is automatic.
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
    bool Function()? pendingWork,
    DateTime? Function()? nextQuarantineExpiry,
    this.periodicInterval = const Duration(minutes: 5),
    this.retryBaseDelay = const Duration(seconds: 30),
  })  : _upload = upload,
        _connectivityStream =
            connectivityStream ?? Connectivity().onConnectivityChanged,
        _checkConnectivity =
            checkConnectivity ?? Connectivity().checkConnectivity,
        _verifyOnline = verifyOnline,
        _pendingWork = pendingWork,
        _nextQuarantineExpiry = nextQuarantineExpiry;

  /// Periodic sync interval (audit F-32): a timer pull so an
  /// idle Windows window sees phone changes without any local
  /// trigger. Zero disables (tests that drive triggers only).
  final Duration periodicInterval;

  /// First retry delay after a run that leaves work pending
  /// while online (F-32); doubles to a 5-minute cap.
  final Duration retryBaseDelay;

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
    bool Function()? pendingWork,
    DateTime? Function()? nextQuarantineExpiry,
  }) {
    _instance = SyncUploadScheduler(
      upload: upload,
      verifyOnline: verifyOnline,
      pendingWork: pendingWork,
      nextQuarantineExpiry: nextQuarantineExpiry,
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

  /// True when work remains queued after a run (outbox or
  /// photo queue): drives the retry backoff (F-32). Null =
  /// no retry scheduling (older wiring/tests).
  final bool Function()? _pendingWork;

  /// When the next quarantined outbox entry becomes
  /// retryable (F-32): a timer fires then, instead of the
  /// entry waiting for an unrelated trigger.
  final DateTime? Function()? _nextQuarantineExpiry;

  Timer? _periodicTimer;
  Timer? _retryTimer;
  Timer? _quarantineTimer;
  Duration? _nextRetryDelay;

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
    _startTimers();
  }

  /// Periodic pull + quarantine wake (F-32). The periodic
  /// tick syncs even with nothing pending — the pull half is
  /// the point (Windows idle). Offline ticks are skipped;
  /// connectivity regain already triggers its own run.
  void _startTimers() {
    _periodicTimer?.cancel();
    if (periodicInterval > Duration.zero) {
      _periodicTimer = Timer.periodic(periodicInterval, (_) {
        if (!_started || _online == false) return;
        unawaited(triggerUpload());
      });
    }
    _scheduleQuarantineWake();
  }

  void _scheduleQuarantineWake() {
    _quarantineTimer?.cancel();
    _quarantineTimer = null;
    if (!_started) return;
    DateTime? expiry;
    try {
      expiry = _nextQuarantineExpiry?.call();
    } catch (_) {
      expiry = null;
    }
    if (expiry == null) return;
    var delay = expiry.difference(DateTime.now());
    if (delay.isNegative) delay = Duration.zero;
    // Cap the wait: the periodic tick re-checks anyway, and a
    // far-future expiry (clock skew) must not park a timer
    // for days.
    if (delay > const Duration(hours: 25)) {
      delay = const Duration(hours: 25);
    }
    _quarantineTimer = Timer(delay, () {
      if (!_started || _online == false) return;
      unawaited(triggerUpload());
    });
  }

  /// After a run: work still pending while online retries
  /// with backoff (F-32) instead of waiting for an unrelated
  /// trigger; a clean run resets the backoff.
  void _scheduleRetryIfPending() {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!_started || _online == false) return;
    bool pending;
    try {
      pending = _pendingWork?.call() ?? false;
    } catch (_) {
      pending = false;
    }
    if (!pending) {
      _nextRetryDelay = null;
      _scheduleQuarantineWake();
      return;
    }
    final delay = _nextRetryDelay ?? retryBaseDelay;
    _nextRetryDelay = delay * 2 > const Duration(minutes: 5)
        ? const Duration(minutes: 5)
        : delay * 2;
    _retryTimer = Timer(delay, () {
      if (!_started || _online == false) return;
      unawaited(triggerUpload());
    });
    _scheduleQuarantineWake();
  }

  /// Stops listening and cancels every timer. Used by tests
  /// and by the permission gate on revocation (audit F-33:
  /// sync must actually stop when a permission is revoked,
  /// not merely unmount). A later [start] resumes cleanly.
  Future<void> stop() async {
    _started = false;
    _periodicTimer?.cancel();
    _retryTimer?.cancel();
    _quarantineTimer?.cancel();
    _periodicTimer = null;
    _retryTimer = null;
    _quarantineTimer = null;
    _nextRetryDelay = null;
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
      } else {
        _scheduleRetryIfPending();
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
