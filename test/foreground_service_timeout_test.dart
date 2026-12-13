// Android 15 foreground-service timeout guards (R-338).
//
// There is no Android SDK on the build VM, so the Kotlin cannot
// be compiled or device-tested here. These tests read the real
// manifest and Kotlin sources (the android_manifest_test.dart
// pattern) and pin the decisions that keep SMS monitoring from
// silently stopping:
//
// - the service type is specialUse, not dataSync (Android 15+
//   caps dataSync at 6 hours per 24 hours, then forces a stop
//   with no background restart until the owner foregrounds the
//   app, and forbids starting it from BOOT_COMPLETED);
// - the specialUse permission and subtype property are declared;
// - onTimeout is implemented and stops the service itself after
//   persisting a pending restart and scheduling the alarm retry;
// - the paused notification text is honest and carries no digits
//   (no amount or account number, R-020).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: 'missing $path');
  return file.readAsStringSync();
}

const _kotlinDir = 'android/app/src/main/kotlin/com/paradise/paradise';

void main() {
  group('foreground service type (R-338)', () {
    test('manifest declares specialUse, never dataSync', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      expect(
        manifest,
        contains('android:foregroundServiceType="specialUse"'),
      );
      expect(
        manifest,
        isNot(contains('android:foregroundServiceType="dataSync"')),
        reason: 'dataSync is capped at 6h/24h on Android 15+ and '
            'cannot start from BOOT_COMPLETED',
      );
      expect(
        manifest,
        contains('android.permission.FOREGROUND_SERVICE_SPECIAL_USE'),
      );
      expect(
        manifest,
        isNot(contains('FOREGROUND_SERVICE_DATA_SYNC')),
      );
      expect(
        manifest,
        contains('android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE'),
        reason: 'specialUse requires the subtype declaration',
      );
      expect(manifest, contains('.ParadiseServiceRestartReceiver'));
    });

    test('service implements onTimeout with a clean stop', () {
      final service = _read('$_kotlinDir/ParadiseForegroundService.kt');
      expect(service, contains('override fun onTimeout('));
      // Persist first, schedule the retry, then stopSelf before
      // the system kills the service.
      final onTimeout = service.substring(
        service.indexOf('override fun onTimeout('),
      );
      expect(onTimeout, contains('setRestartNeeded(this, true)'));
      expect(onTimeout, contains('scheduleRestart('));
      expect(onTimeout, contains('showPausedNotification(this)'));
      expect(onTimeout, contains('stopSelf()'));
      expect(
        onTimeout.indexOf('setRestartNeeded(this, true)'),
        lessThan(onTimeout.indexOf('stopSelf()')),
        reason: 'the pending restart must be persisted before '
            'the service stops',
      );
    });

    test('paused notification is honest and digit-free', () {
      final service = _read('$_kotlinDir/ParadiseForegroundService.kt');
      final title =
          RegExp(r'PAUSED_TITLE = "([^"]+)"').firstMatch(service)!.group(1)!;
      final body =
          RegExp(r'PAUSED_BODY = "([^"]+)"').firstMatch(service)!.group(1)!;
      expect(title, contains('متوقف'));
      expect(RegExp(r'[0-9۰-۹]').hasMatch('$title $body'), isFalse);
    });

    test('restart receiver keeps the F-03 gate', () {
      final receiver = _read('$_kotlinDir/ParadiseServiceRestartReceiver.kt');
      expect(receiver, contains('isBackgroundProcessingEnabled'));
      expect(receiver, contains('isRestartNeeded'));
      expect(receiver, contains('RESTART_RETRY_DELAY_MS'));
    });

    test('FLAG_SECURE native wiring reads the stored opt-in', () {
      final activity = _read('$_kotlinDir/MainActivity.kt');
      expect(activity, contains('flutter.screenshot_block_enabled'));
      expect(activity, contains('FLAG_SECURE'));
      final channel = _read('$_kotlinDir/ParadiseBackgroundChannel.kt');
      expect(channel, contains('"setFlagSecure"'));
      expect(channel, contains('clearFlags'));
    });
  });
}
