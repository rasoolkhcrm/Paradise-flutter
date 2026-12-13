// Native PBKDF2-HMAC-SHA256 for the PIN unlock (R-343).
//
// Verifying the PIN costs 600,000 PBKDF2 iterations on purpose
// (OWASP target, R-314 — the iteration count is the defence for
// a 4-8 digit PIN, so it does not change). Pure Dart needed ~2
// seconds for that on the owner's phone; the platform crypto
// does the identical computation in a few hundred milliseconds.
//
// On Android this talks to javax.crypto (SecretKeyFactory
// "PBKDF2WithHmacSHA256", API 26+) through the
// `paradise/android/crypto` method channel
// (ParadiseCryptoChannel.kt). PBKDF2 output is deterministic, so
// the derived bytes are identical to the pure-Dart reference in
// pin_auth.dart and every stored record — current 600,000-
// iteration and legacy 100,000-iteration alike — verifies
// unchanged. The password bytes are always ASCII digits (the
// normalized PIN), so the char-to-byte conversion inside
// PBEKeySpec cannot differ from the Dart UTF-8 encoding.
//
// Everywhere else (Windows, tests, the background SMS engine)
// nothing is installed and pin_auth.dart keeps using its
// pure-Dart worker isolate at the old speed. Any channel failure
// on Android also falls back to pure Dart inside
// pbkdf2Sha256Async, so unlocking never depends on this channel.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:paradise/auth/pin_auth.dart';

/// The Android crypto channel (ParadiseCryptoChannel.kt). The
/// name must stay in sync with CHANNEL_NAME on the Kotlin side.
const MethodChannel _cryptoChannel = MethodChannel(
  'paradise/android/crypto',
);

/// Installs the native PBKDF2 implementation on Android. Call
/// once at startup (lib/main.dart) before the lock screen can
/// appear. A no-op on every other platform.
void installNativePbkdf2() {
  if (!Platform.isAndroid) {
    return;
  }
  pbkdf2NativeDerive = pbkdf2NativeChannel;
}

/// One PBKDF2-HMAC-SHA256 derivation through the Android
/// platform crypto. Throws on any channel or platform failure;
/// the caller (pbkdf2Sha256Async) falls back to pure Dart.
Future<List<int>> pbkdf2NativeChannel({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int keyLength,
}) async {
  final derived = await _cryptoChannel.invokeMethod<Uint8List>(
    'pbkdf2Sha256',
    <String, Object>{
      'password': Uint8List.fromList(password),
      'salt': Uint8List.fromList(salt),
      'iterations': iterations,
      'keyLength': keyLength,
    },
  );
  if (derived == null) {
    throw StateError('native PBKDF2 returned no result');
  }
  return derived;
}
