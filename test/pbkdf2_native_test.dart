// Native PBKDF2 tests (R-343).
//
// The PIN unlock derives its hash with the Android platform
// crypto instead of pure Dart (600,000 iterations: ~2 seconds
// pure Dart on the owner's phone, a few hundred milliseconds
// native). PBKDF2-HMAC-SHA256 output is deterministic, so the
// two implementations must agree byte for byte and every stored
// record must verify through either path. These tests prove:
//
// - the pure-Dart reference matches the RFC 7914 known-answer
//   vectors (so stored hashes are standard PBKDF2, and any
//   correct native implementation derives the same bytes);
// - the channel glue passes password/salt/iterations/keyLength
//   through unchanged and returns the native bytes unchanged
//   (the mock handler stands in for javax.crypto; it computes
//   with the reference implementation);
// - a record written through one path verifies through the
//   other, in both directions, including the legacy
//   rehash-on-login upgrade through the native path;
// - any native failure (exception, missing channel, wrong
//   result length) falls back to pure Dart and the unlock
//   still succeeds — the channel can never lock the owner out.
//
// The Kotlin side itself cannot run on this machine (no Android
// SDK); its correctness rests on the standard algorithm name,
// the ASCII-digit password (char widening is 1:1), and the
// fallback above. It is verified on the owner's phone with the
// next release he orders.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/auth/pbkdf2_native.dart';
import 'package:paradise/auth/pin_auth.dart';

/// In-memory [PinStore] so the tests never touch the device.
class MemoryPinStore implements PinStore {
  String? record;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    record = null;
    return true;
  }
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('paradise/android/crypto');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  // Small iteration counts keep the suite fast; the construction
  // is identical at any count, and the known-answer vectors pin
  // the algorithm itself.
  const testIterations = 5000;

  PinAuth auth(MemoryPinStore store, {int iterations = testIterations}) =>
      PinAuth(store: store, iterations: iterations);

  /// Installs a mock native side that derives with the pure-Dart
  /// reference, exactly as a correct javax.crypto would.
  void mockNativeWithReference() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pbkdf2Sha256');
      final args = call.arguments as Map<dynamic, dynamic>;
      return Uint8List.fromList(
        pbkdf2Sha256(
          password: (args['password'] as Uint8List).toList(),
          salt: (args['salt'] as Uint8List).toList(),
          iterations: args['iterations'] as int,
          keyLength: args['keyLength'] as int,
        ),
      );
    });
    pbkdf2NativeDerive = pbkdf2NativeChannel;
  }

  tearDown(() {
    pbkdf2NativeDerive = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('known-answer vectors (RFC 7914)', () {
    // password "password", salt "salt", 32-byte key. The same
    // vectors a native implementation must produce.
    final vectors = <int, String>{
      1: '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      2: 'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
      4096: 'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
    };
    for (final entry in vectors.entries) {
      test('pure Dart matches at ${entry.key} iterations', () {
        final derived = pbkdf2Sha256(
          password: utf8.encode('password'),
          salt: utf8.encode('salt'),
          iterations: entry.key,
          keyLength: 32,
        );
        expect(_hex(derived), entry.value);
      });
    }
  });

  group('channel glue', () {
    test('arguments and result pass through unchanged', () async {
      Map<dynamic, dynamic>? seenArgs;
      messenger.setMockMethodCallHandler(channel, (call) async {
        seenArgs = call.arguments as Map<dynamic, dynamic>;
        // The RFC 7914 vector for password/salt/4096, as the
        // native side would return it.
        return Uint8List.fromList(
          pbkdf2Sha256(
            password: utf8.encode('password'),
            salt: utf8.encode('salt'),
            iterations: 4096,
            keyLength: 32,
          ),
        );
      });
      final derived = await pbkdf2NativeChannel(
        password: utf8.encode('password'),
        salt: utf8.encode('salt'),
        iterations: 4096,
        keyLength: 32,
      );
      expect(
        _hex(derived),
        'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a',
      );
      expect(seenArgs?['password'], utf8.encode('password'));
      expect(seenArgs?['salt'], utf8.encode('salt'));
      expect(seenArgs?['iterations'], 4096);
      expect(seenArgs?['keyLength'], 32);
    });

    test('native and pure Dart derive identical bytes', () async {
      mockNativeWithReference();
      final password = utf8.encode('1234');
      final salt = List<int>.generate(16, (i) => i * 7 % 256);
      final viaNative = await pbkdf2Sha256Async(
        password: password,
        salt: salt,
        iterations: testIterations,
        keyLength: pinKeyBytes,
      );
      final viaDart = pbkdf2Sha256(
        password: password,
        salt: salt,
        iterations: testIterations,
        keyLength: pinKeyBytes,
      );
      expect(viaNative, viaDart);
    });
  });

  group('record compatibility across paths', () {
    test('record written by pure Dart verifies natively', () async {
      final store = MemoryPinStore();
      expect(await auth(store).setPin('1234', '1234'), PinSetupResult.ok);

      mockNativeWithReference();
      final check = await auth(store).verify('1234');
      expect(check.result, PinVerifyResult.ok);
    });

    test('record written natively verifies by pure Dart', () async {
      final store = MemoryPinStore();
      mockNativeWithReference();
      expect(await auth(store).setPin('1234', '1234'), PinSetupResult.ok);

      pbkdf2NativeDerive = null;
      final check = await auth(store).verify('1234');
      expect(check.result, PinVerifyResult.ok);
    });

    test('wrong PIN is still wrong through the native path', () async {
      final store = MemoryPinStore();
      expect(await auth(store).setPin('1234', '1234'), PinSetupResult.ok);

      mockNativeWithReference();
      final check = await auth(store).verify('9999');
      expect(check.result, PinVerifyResult.wrong);
    });

    test('legacy record rehashes through the native path', () async {
      final store = MemoryPinStore();
      // A record below the current target, as a pre-R-314 legacy
      // record (100,000) is below today's 600,000.
      expect(
        await auth(store, iterations: 1000).setPin('1234', '1234'),
        PinSetupResult.ok,
      );

      mockNativeWithReference();
      final check = await auth(store).verify('1234');
      expect(check.result, PinVerifyResult.ok);
      final upgraded = PinRecord.fromJson(
        jsonDecode(store.record!) as Map<String, dynamic>,
        minIterations: testIterations,
      );
      expect(upgraded.iterations, testIterations);

      // And the rehashed record verifies by pure Dart too.
      pbkdf2NativeDerive = null;
      final again = await auth(store).verify('1234');
      expect(again.result, PinVerifyResult.ok);
    });
  });

  group('fallback: native failure never locks the owner out', () {
    test('throwing native implementation falls back', () async {
      final store = MemoryPinStore();
      expect(await auth(store).setPin('1234', '1234'), PinSetupResult.ok);

      pbkdf2NativeDerive = ({
        required password,
        required salt,
        required iterations,
        required keyLength,
      }) async =>
          throw StateError('native crypto unavailable');
      final check = await auth(store).verify('1234');
      expect(check.result, PinVerifyResult.ok);
    });

    test('missing channel falls back', () async {
      final store = MemoryPinStore();
      expect(await auth(store).setPin('1234', '1234'), PinSetupResult.ok);

      // No mock handler registered: the invoke throws
      // MissingPluginException, as on a platform without the
      // channel.
      pbkdf2NativeDerive = pbkdf2NativeChannel;
      final check = await auth(store).verify('1234');
      expect(check.result, PinVerifyResult.ok);
    });

    test('wrong-length native result falls back', () async {
      final store = MemoryPinStore();
      expect(await auth(store).setPin('1234', '1234'), PinSetupResult.ok);

      pbkdf2NativeDerive = ({
        required password,
        required salt,
        required iterations,
        required keyLength,
      }) async =>
          List<int>.filled(keyLength - 1, 0);
      final check = await auth(store).verify('1234');
      expect(check.result, PinVerifyResult.ok);
    });
  });
}
