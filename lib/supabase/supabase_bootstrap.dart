// Supabase bootstrap — initializes Supabase AFTER the permission
// gate passes (R-021, D-009), in the background only.
//
// This widget is mounted only as the child of PermissionGate, so it
// never runs before all four permissions are granted.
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

import '../sync/sync_outbox.dart';
import 'supabase_service.dart';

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
    this.onConnected,
    this.retryDelays = defaultConnectRetryDelays,
  });

  /// The screen shown immediately, online or offline.
  final Widget child;

  /// Runs one Supabase initialization attempt. Defaults to
  /// [SupabaseService.initialize]. Injectable so tests can prove
  /// the retry path with a fake that fails and then succeeds.
  final Future<bool> Function()? initialize;

  /// The sync outbox to upload once the connection succeeds.
  /// Null until the persistent on-disk outbox is wired in — the
  /// upload then happens through [SupabaseService.uploadOutbox].
  final SyncOutbox? outbox;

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
    // Fire-and-forget on purpose: nothing here is awaited before
    // the first frame, so startup never waits for Supabase (R-028).
    unawaited(_connectInBackground());
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    // Unblock the loop if it is waiting out a retry delay, so it
    // can see _disposed and exit instead of awaiting forever.
    if (_delayCompleter != null && !_delayCompleter!.isCompleted) {
      _delayCompleter!.complete();
    }
    super.dispose();
  }

  /// Connects in the background, retrying with backoff until it
  /// succeeds. Each attempt is bounded by a 10-second timeout, so
  /// a hung attempt is abandoned and retried instead of blocking
  /// the loop forever; the timeout inside
  /// [SupabaseService.initialize] (8 seconds) is the first
  /// defence. Stops when the widget is disposed.
  Future<void> _connectInBackground() async {
    final initialize =
        widget.initialize ?? SupabaseService.instance.initialize;
    var delayIndex = 0;
    while (!_disposed && !_connected) {
      bool ok = false;
      try {
        ok = await initialize().timeout(const Duration(seconds: 10));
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
            await SupabaseService.instance.uploadOutbox(outbox);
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
          : delays[delayIndex < delays.length
              ? delayIndex
              : delays.length - 1];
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
