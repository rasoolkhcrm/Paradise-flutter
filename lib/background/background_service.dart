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
// PinLock starts it after every unlock (R-338), never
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

import 'package:paradise/notifications/service_notification.dart';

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
  /// only PinLock calls it, after an unlock (R-338: every
  /// unlock, so a system timeout stop is restarted).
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

  /// Updates the persistent foreground-service notification
  /// (Android only, R-244, card R-345): the service keeps
  /// showing [content] — headline, live status, warning row and
  /// rate chips — until the next update. The content comes from
  /// buildServiceNotificationContent, so it is the real
  /// connection state plus the new-transaction count — never an
  /// amount, and never the technical service name. The native
  /// side renders the custom card and re-applies the tap targets
  /// (body/«ثبت دلیل» to the add-reason flow, «مشاهده» to the
  /// transactions view) when it rebuilds the notification.
  /// Never throws.
  /// Returns true only when the native side actually posted
  /// the card through the running service (audit F-35): with
  /// no service running the content is stored for the next
  /// start and Dart is told the truth (false), never a fake
  /// success for a card nobody sees.
  static Future<bool> updateServiceNotification(
    ServiceNotificationContent content,
  ) async {
    if (!_isAndroid) {
      return false;
    }
    try {
      final posted = await _channel.invokeMethod<bool>(
        'updateServiceNotification',
        {
          'title': content.title,
          'body': content.body,
          'status': content.statusLine,
          'warning': content.warningLine,
          'dollar': content.dollarChip,
          'gold': content.goldChip,
          'connected': content.connected,
          'pending': content.pendingCount,
        },
      );
      return posted ?? false;
    } catch (_) {
      // No channel: the notification keeps its previous content.
      return false;
    }
  }

  /// The deep-link target the app was launched from, if any
  /// (Android only, R-244, R-345): 'bank_sms' when the owner
  /// tapped «مشاهده» (or an alert), 'add_reason' when he tapped
  /// the notification body or «ثبت دلیل». Returns the target
  /// once and clears it, so a later launch does not re-open the
  /// same page. Null when the app was launched normally. Never
  /// throws. A tap while the app is already running arrives
  /// through [onLaunchTarget] instead.
  /// The only navigation targets our own notifications mint
  /// (audit Low, batch 11): anything else arriving over the
  /// channel or a launch intent is ignored, in Dart as well
  /// as natively.
  static const Set<String> knownLaunchTargets = {
    'bank_sms',
    'add_reason',
    'obligations',
    'sync',
  };

  static Future<String?> getLaunchTarget() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      final target = await _channel.invokeMethod<String>('getLaunchTarget');
      return knownLaunchTargets.contains(target) ? target : null;
    } catch (_) {
      return null;
    }
  }

  /// Warm-start deep links (R-345): when the owner taps the
  /// notification while the app process is already running, the
  /// native side pushes the target here instead of through the
  /// launch intent. The app root registers one listener; the
  /// PIN gate still runs first because the shell only mounts
  /// after unlock, so a locked app lands on the target page
  /// only after the owner unlocks.
  static void Function(String target)? _onLaunchTarget;

  /// A warm tap that arrived while no handler was registered
  /// (audit F-35): buffered, never consumed-and-lost, and
  /// delivered the moment a handler registers.
  static String? _bufferedLaunchTarget;

  static void Function(String target)? get onLaunchTarget => _onLaunchTarget;

  static set onLaunchTarget(void Function(String target)? handler) {
    _onLaunchTarget = handler;
    final buffered = _bufferedLaunchTarget;
    if (handler != null && buffered != null) {
      _bufferedLaunchTarget = null;
      handler(buffered);
    }
  }

  /// Test-only view/reset of the warm-tap buffer.
  @visibleForTesting
  static String? get bufferedLaunchTargetForTest => _bufferedLaunchTarget;

  /// Test-only: feeds a warm tap through the same path the
  /// native channel handler uses.
  @visibleForTesting
  static void simulateWarmLaunchTargetForTest(String target) {
    final handler = _onLaunchTarget;
    if (handler != null) {
      handler(target);
    } else {
      _bufferedLaunchTarget = target;
    }
  }

  @visibleForTesting
  static void resetLaunchTargetForTest() {
    _bufferedLaunchTarget = null;
    _onLaunchTarget = null;
  }

  static bool _launchTargetHandlerInstalled = false;

  /// Installs the native-to-Dart launch-target handler once.
  /// Called by the app root before it can receive a warm tap.
  static void installLaunchTargetHandler() {
    if (_launchTargetHandlerInstalled) return;
    _launchTargetHandlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'launchTarget') {
        final target = call.arguments;
        if (target is String && knownLaunchTargets.contains(target)) {
          simulateWarmLaunchTargetForTest(target);
        }
      }
      return null;
    });
  }

  /// Applies or clears FLAG_SECURE on the app window (Android
  /// only, R-339): when [enabled], Android blocks screenshots
  /// and screen recording and blanks the Recents card. This is
  /// the owner's opt-in setting (default off — see
  /// lib/ui/screen_security_store.dart); the native side sets
  /// or clears the window flag immediately. Never throws: on
  /// Windows and in tests it is a silent no-op.
  static Future<void> setScreenshotBlock(bool enabled) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setFlagSecure', {
        'enabled': enabled,
      });
    } catch (_) {
      // No channel: screenshots stay as they were; the stored
      // choice still applies on the next real launch, where
      // MainActivity reads it natively before Dart runs.
    }
  }

  /// Shows a local notification through the native side (Android
  /// only). [kind] picks the notification channel and id:
  /// 'transaction' for a new bank transaction, 'sync' for a sync
  /// problem, 'due' for a due obligation. The native side only
  /// ever shows the [title] and [body] it is given — the
  /// no-amounts rule (R-020, D-020) is enforced by the caller
  /// (see lib/notifications/paradise_notifications.dart), which
  /// never puts an amount in either field. The native side
  /// renders every kind with the premium layout (R-250, R-257):
  /// white palm small icon, brand emerald accent, BigTextStyle
  /// and a "مشاهده" action. No large icon is set (R-257).
  /// Never throws.
  /// Cancels every posted alert and clears the native stored
  /// persistent-notification card (audit F-31): a wipe/reset
  /// must not leave pre-wipe alerts in the shade, and the next
  /// service start must not restore the pre-wipe count,
  /// warning or rates from native storage. Android only;
  /// never throws.
  static Future<void> clearNotificationsForWipe() async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('clearNotificationsForWipe');
    } catch (_) {
      // No channel: nothing posted can be cancelled from here.
    }
  }

  static Future<void> showNotification({
    required String title,
    required String body,
    required String kind,
    String? itemKey,
  }) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('showNotification', {
        'title': title,
        'body': body,
        'kind': kind,
        // Distinct id per item (F-35) + deep-link by kind are
        // decided natively from kind + itemKey.
        'itemKey': itemKey,
      });
    } catch (_) {
      // No channel: the notification is lost, the app keeps working.
    }
  }
}
