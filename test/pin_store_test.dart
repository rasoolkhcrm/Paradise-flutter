// Secure PIN store tests (R-313).
//
// The PIN record lives in secure storage, not SharedPreferences.
// A legacy record still in SharedPreferences is moved once, on
// first read, and the legacy copy is deleted — the two copies
// never coexist. A broken secure store never locks the owner
// out while a legacy copy still exists, and never reports a
// stored-but-unreadable record as "no PIN set".

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'memory_secure_store.dart';

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  SecurePinStore store(MemorySecureKeyStore secure) => SecurePinStore(
        secure: secure,
        prefs: prefs,
      );

  group('SecurePinStore migration (R-313)', () {
    test('a fresh store reads null from empty secure storage', () async {
      final secure = MemorySecureKeyStore();
      expect(await store(secure).readRecord(), isNull);
    });

    test('moves a legacy prefs record to secure storage once', () async {
      await prefs.setString('pin_auth_v1', '{"version":1}');
      final secure = MemorySecureKeyStore();
      final pinStore = store(secure);

      expect(await pinStore.readRecord(), '{"version":1}');
      expect(secure.values['pin_auth_v1'], '{"version":1}');
      // The legacy copy is gone: the two copies never coexist.
      expect(prefs.getString('pin_auth_v1'), isNull);
      // The marker is set for the native gate.
      expect(prefs.getBool('pin_auth_set'), isTrue);
      // A second read does not move anything again.
      expect(await pinStore.readRecord(), '{"version":1}');
    });

    test('writes go to secure storage and set the marker', () async {
      final secure = MemorySecureKeyStore();
      final pinStore = store(secure);

      expect(await pinStore.writeRecord('{"version":1}'), isTrue);
      expect(secure.values['pin_auth_v1'], '{"version":1}');
      expect(prefs.getString('pin_auth_v1'), isNull);
      expect(prefs.getBool('pin_auth_set'), isTrue);
    });

    test('deletes from secure storage and clears the marker', () async {
      final secure = MemorySecureKeyStore();
      final pinStore = store(secure);
      await pinStore.writeRecord('{"version":1}');
      expect(await pinStore.deleteRecord(), isTrue);
      expect(secure.values.containsKey('pin_auth_v1'), isFalse);
      expect(prefs.getBool('pin_auth_set'), isNull);
      expect(await pinStore.readRecord(), isNull);
    });

    test('a secure record wins and a stale legacy copy is dropped',
        () async {
      final secure = MemorySecureKeyStore();
      secure.values['pin_auth_v1'] = '{"version":1,"n":2}';
      await prefs.setString('pin_auth_v1', '{"version":1,"n":1}');
      final pinStore = store(secure);

      expect(await pinStore.readRecord(), '{"version":1,"n":2}');
      expect(prefs.getString('pin_auth_v1'), isNull);
    });

    test('a failed migration leaves the legacy copy and reads it',
        () async {
      await prefs.setString('pin_auth_v1', '{"version":1}');
      final pinStore = SecurePinStore(
        secure: ThrowingSecureKeyStore(),
        prefs: prefs,
      );

      // The move fails, but the owner can still unlock: the
      // legacy copy answers the read.
      expect(await pinStore.readRecord(), '{"version":1}');
      expect(prefs.getString('pin_auth_v1'), '{"version":1}');
      // And a failed write is reported, not hidden.
      expect(await pinStore.writeRecord('{"version":1}'), isFalse);
    });

    test('a broken secure store with no legacy copy rethrows (fail closed)',
        () async {
      final pinStore = SecurePinStore(
        secure: ThrowingSecureKeyStore(),
        prefs: prefs,
      );

      // No record anywhere, and the store is broken: the caller
      // must see an error (PinStatus.corrupt), never "absent".
      await expectLater(pinStore.readRecord(), throwsException);
    });

    test('a failed delete reports false', () async {
      final pinStore = SecurePinStore(
        secure: ThrowingSecureKeyStore(),
        prefs: prefs,
      );

      expect(await pinStore.deleteRecord(), isFalse);
    });
  });
}
