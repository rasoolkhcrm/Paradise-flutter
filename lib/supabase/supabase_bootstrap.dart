// Supabase bootstrap — initializes Supabase AFTER the permission
// gate passes (R-021, D-009) and AFTER the owner unlocks with the
// PIN (R-014, D-022), in the background only.
//
// This widget is mounted only inside PinLock, itself the child of
// PermissionGate, so it never runs before all four permissions are
// granted and never before the PIN is entered.
//
// Offline-first (R-019, R-028, D-015): the app opens OFFLINE
// immediately. This widget shows its child on the very first frame
// with NO loading spinner and NO await before the first frame —
// Supabase is never waited for at startup, not even with a
// timeout. Supabase is initialized in the background
// (fire-and-forget) after the child is shown. If the first
// background attempt fails (no internet), it keeps retrying in
// the background with a growing backoff — 5s, 15s, 30s, 60s, then
// 120s — until it connects, and then the sync outbox is uploaded.
// The retry loop never blocks the UI, never shows a loading
// screen, and never retries in a tight loop that drains the
// battery. When init fails or there is no internet, nothing
// changes on screen: the app just keeps working offline.

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/supabase/supabase_service.dart';

/// Default retry delays between background connect attempts.
/// The first attempt runs immediately when the widget mounts.
const List<Duration> defaultConnectRetryDelays = [
  Duration(seconds: 5),
  Duration(seconds: 15),
  Duration(seconds: 30),
  Duration(seconds: 60),
  Duration(seconds: 120),
];

/// Shows [child] immediately and connects to Supabase in the
/// background, retrying until it succeeds.
class SupabaseBootstrap extends StatefulWidget {
  const SupabaseBootstrap({
    super.key,
    required this.child,
    this.initialize,
    this.outbox,
    this.uploadOutbox,
    this.onConnected,
    this.retryDelays = defaultConnectRetryDelays,
  });

  /// The screen shown immediately, online or offline.
  final Widget child;

  /// Runs one Supabase initialization attempt. Defaults to
  /// [SupabaseService.initialize]. Injectable so tests can prove
  /// the retry path with a fake that fails and then succeeds.
  final Future<bool> Function()? initialize;

  /// The sync outbox to upload once the connection succeeds. In the
  /// app this is the shared [PersistentOutbox], so entries queued
  /// while offline upload at the first opportunity. Null only in
  /// tests that do not care about the upload.
  final SyncOutbox? outbox;

  /// Uploads the outbox once the connection succeeds. Defaults to
  /// [SupabaseService.uploadOutbox]. Injectable so tests can prove
  /// the upload trigger fires with a fake that records the call,
  /// without a real Supabase connection.
  final Future<int> Function(SyncOutbox outbox)? uploadOutbox;

  /// Called once, the first time the background connection
  /// succeeds. Used by tests and by future wiring; may be null.
  final VoidCallback? onConnected;

  /// Delays between retry attempts after the first one.
  /// Injectable so tests can retry without waiting minutes.
  final List<Duration> retryDelays;

  @override
  State<SupabaseBootstrap> createState() => _SupabaseBootstrapState();
}

class _SupabaseBootstrapState extends State<SupabaseBootstrap> {
  bool _connected = false;

  /// True once dispose() has run. The background loop checks it
  /// so it stops instead of retrying after the widget is gone.
  bool _disposed = false;

  /// The pending retry delay, cancelled in dispose() so no timer
  /// outlives the widget.
  Timer? _retryTimer;
  Completer<void>? _delayCompleter;

  @override
  void initState() {
    super.initState();
    // LIVE connection state (R-255): the persistent notification
    // used to refresh only at discrete moments (the one-shot
    // onConnected below and page loads), and nothing ever listened
    // to SupabaseService.isConnected — so when the background
    // connect succeeded at any other moment, the lock-screen text
    // stayed "آفلاین" until the next page load. This listener
    // refreshes the notification the moment the state flips to
    // connected, whatever page is showing. Removed in dispose().
    SupabaseService.isConnected.addListener(_onConnectionChanged);
    // The automatic upload trigger (R-019): from here on, the
    // scheduler uploads the outbox whenever connectivity returns and
    // whenever a local change lands while online. It starts here
    // because this widget only ever mounts after the permission gate
    // passes, so no sync starts before all four permissions are
    // granted (R-021). No-op when main() never configured a
    // scheduler (widget tests): the retry loop below still uploads
    // after a successful connect.
    final scheduler = SyncUploadScheduler.instanceOrNull;
    if (scheduler != null) {
      unawaited(scheduler.start());
    }
    // Fire-and-forget on purpose: nothing here is awaited before
    // the first frame, so startup never waits for Supabase (R-028).
    unawaited(_connectInBackground());
  }

  @override
  void dispose() {
    _disposed = true;
    SupabaseService.isConnected.removeListener(_onConnectionChanged);
    _retryTimer?.cancel();
    // Unblock the loop if it is waiting out a retry delay, so it
    // can see _disposed and exit instead of awaiting forever.
    if (_delayCompleter != null && !_delayCompleter!.isCompleted) {
      _delayCompleter!.complete();
    }
    super.dispose();
  }

  /// Fires when SupabaseService.isConnected flips (R-255): the
  /// moment the app connects, the persistent notification must
  /// say so — it must not wait for the next page load. The
  /// refresher never throws; a failure here leaves the text as
  /// it was. No-op when the widget is already disposed.
  void _onConnectionChanged() {
    if (_disposed) return;
    // F-34: flips BOTH ways refresh the card — a drop must
    // stop claiming «متصل» at once, not at the next page load.
    unawaited(ServiceNotificationRefresher().refresh());
    if (!SupabaseService.isConnected.value && _connected) {
      // The latch is gone: run the reconnect loop again. It
      // rechecks with a real probe (initialize alone would
      // claim the old success forever).
      _connected = false;
      unawaited(_connectInBackground());
    }
  }

  /// Connects in the background, retrying with backoff until it
  /// succeeds. Each attempt is bounded by a 60-second timeout, so
  /// a hung attempt is abandoned and retried instead of blocking
  /// the loop forever; the timeout inside
  /// [SupabaseService.initialize] (30 seconds, after a 10-second
  /// reachability probe) is the first defence, and the 60-second
  /// outer cap only guards a probe that runs long (R-268: the
  /// old 10-second outer cap cut off a connect that needed more
  /// time on a slow network). Stops when the widget is disposed.
  Future<void> _connectInBackground() async {
    final initialize =
        widget.initialize ?? () => SupabaseService.instance.recheckConnection();
    var delayIndex = 0;
    while (!_disposed && !_connected) {
      bool ok = false;
      try {
        ok = await initialize().timeout(const Duration(seconds: 60));
      } on TimeoutException {
        ok = false;
      } catch (_) {
        ok = false;
      }
      if (_disposed) {
        return;
      }
      if (ok) {
        _connected = true;
        widget.onConnected?.call();
        final outbox = widget.outbox;
        if (outbox != null) {
          // Upload the queued changes now that we are online.
          // Failures stay queued; uploadOutbox never throws.
          try {
            final upload =
                widget.uploadOutbox ?? SupabaseService.instance.uploadOutbox;
            await upload(outbox);
          } catch (_) {
            // The queue keeps the entries for the next attempt.
          }
        }
        return;
      }
      // Not connected yet: wait with a growing backoff, then try
      // again. The delays grow so a phone with no internet does
      // not retry in a tight loop and drain the battery.
      final delays = widget.retryDelays;
      final delay = delays.isEmpty
          ? const Duration(seconds: 120)
          : delays[delayIndex < delays.length ? delayIndex : delays.length - 1];
      delayIndex++;
      // A cancellable delay (not Future.delayed): dispose() cancels
      // the timer, so no timer outlives the widget.
      _delayCompleter = Completer<void>();
      _retryTimer = Timer(delay, () {
        if (!_delayCompleter!.isCompleted) {
          _delayCompleter!.complete();
        }
      });
      await _delayCompleter!.future;
      _retryTimer = null;
      _delayCompleter = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    // The child is shown immediately, with no loading screen at
    // all. Online or offline, the child is the app: the app works
    // fully offline (R-019) and local changes queue in the sync
    // outbox for a later upload. Showing an offline banner is a
    // follow-up; it belongs in the page, not here, so this widget
    // never wraps the child in a second Scaffold.
    return widget.child;
  }
}
