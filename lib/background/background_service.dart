// Background service — Dart side (R-020, D-021).
//
// The app must always run in the background and send notifications.
// On Android this is a foreground service: a persistent notification
// ("Paradise is running") keeps Android from killing the app, so the
// SMS listener keeps working while the app is in the background.
// The native side is `ParadiseForegroundService` (the service) plus
// `ParadiseBackgroundChannel` (this MethodChannel) plus
// `ParadiseBootReceiver` (restarts the service after a reboot), all
// under android/app/src/main/kotlin/com/paradise/paradise/.
//
// Every call here is best-effort and never throws: on a platform
// without the channel (Windows, tests) the call is a silent no-op,
// so starting the service or showing a notification can never crash
// the app. The service is started only after the permission gate
// passes AND the owner unlocks with the PIN (R-014, D-022) —
// PinLock starts it after the first unlock of the launch, never
// the permission gate, because no background work starts before
// the PIN is entered. It respects the
// ignore-battery-optimisation and auto-start permissions the owner
// already granted: with those, Android leaves the foreground service
// alone; without them the service can still be stopped by the
// system, which is why the gate requires them first.
//
// What this service does NOT do (honest limit, D-021): it keeps the
// app process alive so the existing in-app SMS listener keeps
// running, but it does not host its own background Flutter engine.
// If Android kills the process anyway, or before the first launch
// after a reboot, SMS received in the meantime are NOT lost — the
// bank accounts page re-scans the whole inbox when it opens and
// applies every missed message. A background engine that applies SMS
// while the UI is destroyed is a later step, not this one.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Entry point for the background service.
class BackgroundService {
  /// True: a real background service is implemented (Android
  /// foreground service). On Windows there is no Android-style
  /// service, so [start] is a no-op there.
  static bool get isImplemented => true;

  /// Test-only override for the platform check: widget tests run on
  /// the host OS, where the channel does not exist. Set to true in
  /// tests to exercise the channel calls, false to force the no-op
  /// path. Null (the default) uses the real platform.
  @visibleForTesting
  static bool? androidOverride;

  static bool get _isAndroid => androidOverride ?? Platform.isAndroid;

  static const MethodChannel _channel = MethodChannel(
    'paradise/android/background',
  );

  /// Starts the foreground service (Android only). Never throws:
  /// without the native channel the call is a silent no-op.
  /// Callers must still call this only after the permission gate
  /// passes (R-021) AND the owner unlocks with the PIN (R-014):
  /// only PinLock calls it, after the first unlock of the launch.
  static Future<void> start() async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('startForegroundService');
    } catch (_) {
      // No channel (tests, broken build): the app keeps working in
      // the foreground; the service simply is not running.
    }
  }

  /// Stops the foreground service (Android only). Never throws.
  static Future<void> stop() async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopForegroundService');
    } catch (_) {
      // Already stopped, or no channel: nothing to do.
    }
  }

  /// True when the foreground service is running right now (Android
  /// only). False everywhere else, and false when the channel is
  /// missing — never throws.
  static Future<bool> isRunning() async {
    if (!_isAndroid) {
      return false;
    }
    try {
      final running = await _channel.invokeMethod<bool>(
        'isServiceRunning',
      );
      return running ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Shows a local notification through the native side (Android
  /// only). [kind] picks the notification channel and id:
  /// 'transaction' for a new bank transaction, 'sync' for a sync
  /// problem. The native side only ever shows the [title] and [body]
  /// it is given — the no-amounts rule (R-020, D-020) is enforced by
  /// the caller (see lib/notifications/paradise_notifications.dart),
  /// which never puts an amount in either field. Never throws.
  static Future<void> showNotification({
    required String title,
    required String body,
    required String kind,
  }) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('showNotification', {
        'title': title,
        'body': body,
        'kind': kind,
      });
    } catch (_) {
      // No channel: the notification is lost, the app keeps working.
    }
  }
}
