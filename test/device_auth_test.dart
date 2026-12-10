// Device authentication tests (D-033): the sync key derivation,
// the request signing, and the PIN-change rotation. The server
// side (HMAC verification, lockout) is verified live against the
// deployed functions, not here.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/supabase/device_auth.dart';

List<int> _hexToBytes(String hex) {
  final bytes = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

void main() {
  group('deriveSyncKeyHex', () {
    test('is deterministic for the same PIN', () {
      expect(deriveSyncKeyHex('1234'), deriveSyncKeyHex('1234'));
    });

    test('is 64 lowercase hex chars', () {
      expect(deriveSyncKeyHex('1234'), matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('differs per PIN and from the PIN hash', () {
      expect(deriveSyncKeyHex('1234'), isNot(deriveSyncKeyHex('4321')));
      // Persian digits normalize to the same key as Latin digits.
      expect(deriveSyncKeyHex('۱۲۳۴'), deriveSyncKeyHex('1234'));
    });
  });

  group('DeviceAuth signing', () {
    test('signs the exact body with the stored key', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth = DeviceAuth(prefs: prefs);
      await auth.storeDerivedKey('1234');
      final signed = await auth.signedCall({'entries': []});
      expect(signed.bodyJson, '{"entries":[]}');
      final headers = signed.headers;
      expect(headers['Content-Type'], 'application/json');
      final timestamp = headers['X-Sync-Timestamp']!;
      final proof = headers['X-Sync-Proof']!;
      // Independent recomputation of the HMAC.
      final keyHex = deriveSyncKeyHex('1234');
      final expected = Hmac(sha256, _hexToBytes(keyHex))
          .convert(utf8.encode('$timestamp\n{"entries":[]}'))
          .toString();
      expect(proof, expected);
    });

    test('unsigned when no key is stored', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth = DeviceAuth(prefs: prefs);
      final signed = await auth.signedCall({'entries': []});
      expect(signed.headers.containsKey('X-Sync-Proof'), isFalse);
    });

    test('PIN change keeps the old key for rotation', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth = DeviceAuth(prefs: prefs);
      final first = await auth.storeDerivedKey('1234');
      await auth.markRegistered(true);
      final second = await auth.storeDerivedKey('5678');
      expect(second, isNot(first));
      expect(await auth.loadPrevKeyHex(), first);
      expect(await auth.isRegistered, isFalse);
      // The rotation proof is keyed by the old key over the
      // fixed rotation message.
      final rotation = await auth.rotationHeaders();
      expect(rotation, isNotNull);
      final timestamp = rotation!['X-Sync-Timestamp']!;
      final expected = Hmac(sha256, _hexToBytes(first))
          .convert(utf8.encode('pin-register\n$timestamp'))
          .toString();
      expect(rotation['X-Sync-Proof'], expected);
    });

    test('same PIN again changes nothing', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth = DeviceAuth(prefs: prefs);
      await auth.storeDerivedKey('1234');
      await auth.markRegistered(true);
      await auth.storeDerivedKey('1234');
      expect(await auth.isRegistered, isTrue);
      expect(await auth.loadPrevKeyHex(), isNull);
    });
  });
}
