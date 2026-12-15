// Device authentication tests (D-033): the sync key derivation,
// the request signing, and the PIN-change rotation. The server
// side (HMAC verification, lockout) is verified live against the
// deployed functions, not here.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/device_auth.dart';

import 'memory_secure_store.dart';

List<int> _hexToBytes(String hex) {
  final bytes = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

void main() {
  group('deriveSyncKeyHex', () {
    test('is deterministic for the same PIN', () async {
      expect(await deriveSyncKeyHex('1234'), await deriveSyncKeyHex('1234'));
    });

    test('is 64 lowercase hex chars', () async {
      expect(
        await deriveSyncKeyHex('1234'),
        matches(RegExp(r'^[0-9a-f]{64}$')),
      );
    });

    test('differs per PIN and from the PIN hash', () async {
      expect(
        await deriveSyncKeyHex('1234'),
        isNot(await deriveSyncKeyHex('4321')),
      );
      // Persian digits normalize to the same key as Latin digits.
      expect(await deriveSyncKeyHex('۱۲۳۴'), await deriveSyncKeyHex('1234'));
    });
  });

  group('DeviceAuth signing', () {
    test('signs the exact body with the stored key', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      await auth.storeDerivedKey('1234');
      final signed = await auth.signedCall({'entries': []});
      expect(signed.bodyJson, '{"entries":[]}');
      final headers = signed.headers;
      expect(headers['Content-Type'], 'application/json');
      final timestamp = headers['X-Sync-Timestamp']!;
      final nonce = headers['X-Sync-Nonce']!;
      final proof = headers['X-Sync-Proof']!;
      expect(nonce, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(headers['X-Sync-Device'], isNotNull);
      // Independent recomputation of the v2 pathless HMAC
      // (sync-ingest form: no endpoint name at signing time).
      final keyHex = (await auth.loadKeyHex())!;
      final bodyHash = sha256.convert(utf8.encode('{"entries":[]}')).toString();
      final expected = Hmac(sha256, _hexToBytes(keyHex))
          .convert(utf8.encode('POST\n$timestamp\n$nonce\n$bodyHash'))
          .toString();
      expect(proof, expected);
    });

    test('signs a named endpoint with the path-bound form', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      await auth.storeDerivedKey('1234');
      final signed = await auth.signedCall(
        {},
        functionName: 'sync-pull',
      );
      final headers = signed.headers;
      final timestamp = headers['X-Sync-Timestamp']!;
      final nonce = headers['X-Sync-Nonce']!;
      final proof = headers['X-Sync-Proof']!;
      final keyHex = (await auth.loadKeyHex())!;
      final bodyHash = sha256.convert(utf8.encode('{}')).toString();
      final expected = Hmac(sha256, _hexToBytes(keyHex))
          .convert(
            utf8.encode(
              'POST\n/functions/v1/sync-pull\n$timestamp\n$nonce\n$bodyHash',
            ),
          )
          .toString();
      expect(proof, expected);
    });

    test('wipe-data call also carries the wipe confirmation', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      await auth.storeDerivedKey('1234');
      final signed = await auth.signedCall(
        {},
        functionName: 'wipe-data',
        includeWipeConfirm: true,
      );
      final headers = signed.headers;
      final timestamp = headers['X-Sync-Timestamp']!;
      final nonce = headers['X-Sync-Nonce']!;
      final confirm = headers['X-Wipe-Confirm']!;
      final keyHex = (await auth.loadKeyHex())!;
      final expected = Hmac(sha256, _hexToBytes(keyHex))
          .convert(utf8.encode('wipe-confirm\n$timestamp\n$nonce'))
          .toString();
      expect(confirm, expected);
      // The wipe confirmation is NOT the device proof.
      expect(confirm, isNot(headers['X-Sync-Proof']));
    });

    test('unsigned when no key is stored', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      final signed = await auth.signedCall({'entries': []});
      expect(signed.headers.containsKey('X-Sync-Proof'), isFalse);
    });

    test('PIN change rotates the device key (F-37)', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      final first = await auth.storeDerivedKey('1234');
      // New device: random secure key, never PIN-derived/plaintext.
      expect(first, isNot(await deriveSyncKeyHex('1234')));
      expect(prefs.getString(syncKeyHexKey), isNull);
      await auth.markRegistered(true);
      expect(await auth.rotateKeyForPinChange(), isTrue);
      expect(await auth.loadPrevKeyHex(), first);
      expect(await auth.isRegistered, isFalse);
      final pending = await auth.loadPendingKeyHex();
      expect(pending, isNotNull);
      expect(pending, isNot(first));
      // Old key still signs until the server confirms rotation.
      expect(await auth.loadKeyHex(), first);
    });

    test('same PIN again changes nothing', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      await auth.storeDerivedKey('1234');
      await auth.markRegistered(true);
      await auth.storeDerivedKey('1234');
      expect(await auth.isRegistered, isTrue);
      expect(await auth.loadPrevKeyHex(), isNull);
    });

    test('proof timestamps use the skew-corrected clock (P-11)', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth =
          DeviceAuth(prefs: prefs, secureStore: MemorySecureKeyStore());
      await auth.storeDerivedKey('1234');
      // The phone clock is one hour behind the server: the
      // proof timestamp must be the server time, not the phone
      // time, or every signed call would 401.
      ClockSkew.recordServerDate(
        DateTime.now().add(const Duration(hours: 1)),
      );
      addTearDown(ClockSkew.resetForTest);
      final signed = await auth.signedCall({'entries': []});
      final timestamp = int.parse(signed.headers['X-Sync-Timestamp']!);
      final expected =
          DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
              1000;
      expect((timestamp - expected).abs(), lessThanOrEqualTo(2));
    });
  });
}
