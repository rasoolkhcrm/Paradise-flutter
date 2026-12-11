// Android Auto Backup must stay off (F-08).
//
// With the default (allowBackup true) Android Auto Backup would
// export the SharedPreferences XML — the cleartext sync key and
// the PIN hash — to the user's Google Drive. allowBackup="false"
// means no backup happens at all, so no backup-rules file is
// needed either. This test reads the real release manifest, so
// the attribute can never silently disappear again.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Android Auto Backup off (F-08)', () {
    test('release manifest sets allowBackup="false"', () {
      final manifest =
          File('android/app/src/main/AndroidManifest.xml')
              .readAsStringSync();
      expect(manifest, contains('android:allowBackup="false"'));
    });

    test('release manifest needs no backup-rules file', () {
      // With allowBackup=false there is nothing to configure:
      // no fullBackupContent / dataExtractionRules attribute
      // may appear (a rules file would only make sense if a
      // backup happened).
      final manifest =
          File('android/app/src/main/AndroidManifest.xml')
              .readAsStringSync();
      expect(manifest, isNot(contains('fullBackupContent')));
      expect(manifest, isNot(contains('dataExtractionRules')));
    });
  });
}
