// Android release manifest must declare the INTERNET permission
// (R-285) and must forbid cleartext traffic (R-324, P-16).
//
// Root cause of "never connected": the release (main) manifest
// never declared android.permission.INTERNET, so Android refused
// every socket the app opened (Permission denied, errno 13)
// while the phone's own internet worked fine. The app reported
// "offline" from v0.1.0 through v1.4.0 although the server was
// healthy — and every timeout/probe/listener fix chased the
// symptom. The debug/profile manifests always declared it; only
// the release manifest was missing it. This test reads the real
// manifest files, so the permission can never silently disappear
// again.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _readManifest(String flavor) {
  final file = File('android/app/src/$flavor/AndroidManifest.xml');
  expect(
    file.existsSync(),
    isTrue,
    reason: 'missing AndroidManifest for $flavor',
  );
  return file.readAsStringSync();
}

void main() {
  group('Android INTERNET permission (R-285)', () {
    test('release manifest declares INTERNET', () {
      final manifest = _readManifest('main');
      expect(
        manifest,
        contains('android.permission.INTERNET'),
        reason: 'without INTERNET Android refuses every socket '
            '(Permission denied, errno 13) and the app can never '
            'reach Supabase',
      );
    });

    test('debug and profile manifests declare INTERNET', () {
      expect(_readManifest('debug'), contains('android.permission.INTERNET'));
      expect(
        _readManifest('profile'),
        contains('android.permission.INTERNET'),
      );
    });

    test('release manifest keeps the other required permissions', () {
      final manifest = _readManifest('main');
      for (final permission in <String>[
        'android.permission.READ_SMS',
        'android.permission.RECEIVE_SMS',
        'android.permission.POST_NOTIFICATIONS',
        'android.permission.FOREGROUND_SERVICE',
        'android.permission.ACCESS_NETWORK_STATE',
      ]) {
        expect(manifest, contains(permission));
      }
    });

    test('release manifest forbids cleartext traffic (R-324, P-16)', () {
      final manifest = _readManifest('main');
      expect(
        manifest,
        contains('android:usesCleartextTraffic="false"'),
        reason: 'the app talks to Supabase over HTTPS only; '
            'cleartext traffic must stay explicitly forbidden',
      );
    });
  });
}
