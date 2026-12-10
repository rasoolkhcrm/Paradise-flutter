// Device authentication (D-033, replaces D-012).
//
// The owner's app proves it knows the device sync key on every
// protected Edge Function call: headers X-Sync-Timestamp (unix
// seconds) and X-Sync-Proof (HMAC-SHA256 of
// `timestamp + "\n" + raw request body`, keyed by the sync key).
// The anon-key JWT alone is no longer enough.
//
// The sync key is derived on the device from the owner's PIN with
// the same PBKDF2-SHA256 the PIN store uses (100k iterations, 32
// bytes), salted with the fixed string "paradise-sync-v1" — so the
// same PIN on both devices derives the same key, and a PIN change
// rotates it. The key hex lives in SharedPreferences; the PIN
// itself is never stored here and never leaves the device.
//
// This file holds only the pure pieces (derive, store, sign). The
// network registration (pin-register) lives in SupabaseService,
// which owns the client; PinLock stores the derived key at unlock
// time, before Supabase is even initialized.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/pin_auth.dart';

/// SharedPreferences key for the derived sync key (hex).
const String syncKeyHexKey = 'sync_key_hex';

/// SharedPreferences key for the previous sync key (hex): kept
/// after a PIN change so the rotation can prove the old key.
const String syncKeyHexPrevKey = 'sync_key_hex_prev';

/// SharedPreferences key: true once pin-register confirmed this
/// key on the server.
const String syncKeyRegisteredKey = 'sync_key_registered';

/// Fixed salt for the sync-key derivation. Public by design: the
/// secrecy is in the PIN, not the salt.
const String syncKeySalt = 'paradise-sync-v1';

/// The signed message for a key rotation: the proof is computed
/// over this prefix plus the timestamp, keyed by the OLD key.
const String rotationMessagePrefix = 'pin-register\n';

/// Derives the 32-byte sync key from a PIN and returns it as 64
/// lowercase hex chars. Pure: no storage, no network.
String deriveSyncKeyHex(String pin) {
  final bytes = pbkdf2Sha256(
    password: utf8.encode(normalizePinDigits(pin)),
    salt: utf8.encode(syncKeySalt),
    iterations: 100000,
    keyLength: 32,
  );
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

List<int> _hexToBytes(String hex) {
  final bytes = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

/// The device sync key: derivation, storage and request signing.
class DeviceAuth {
  DeviceAuth({SharedPreferences? prefs}) : _prefs = prefs;

  final SharedPreferences? _prefs;

  /// The preferences store. A hung plugin call can never block a
  /// caller forever: after 5 seconds the call fails instead, and
  /// the caller treats it as "no key stored yet" (the next unlock
  /// or upload attempt retries).
  Future<SharedPreferences> get _store async {
    final prefs = _prefs;
    if (prefs != null) {
      return prefs;
    }
    return SharedPreferences.getInstance().timeout(
      const Duration(seconds: 5),
    );
  }

  /// Stores the key derived from [pin]. When the stored key
  /// changes (PIN changed), the old key is kept as the previous
  /// key so the rotation can prove it, and the registered flag is
  /// cleared. When the key is unchanged nothing is reset. Returns
  /// the stored key hex.
  Future<String> storeDerivedKey(String pin) async {
    final prefs = await _store;
    final next = deriveSyncKeyHex(pin);
    final current = prefs.getString(syncKeyHexKey);
    if (current != null && current != next) {
      await prefs.setString(syncKeyHexPrevKey, current);
      await prefs.setBool(syncKeyRegisteredKey, false);
    }
    await prefs.setString(syncKeyHexKey, next);
    return next;
  }

  /// The stored key hex, or null when no PIN has been entered yet.
  Future<String?> loadKeyHex() async {
    final prefs = await _store;
    return prefs.getString(syncKeyHexKey);
  }

  /// The previous key hex (for rotation proofs), or null.
  Future<String?> loadPrevKeyHex() async {
    final prefs = await _store;
    return prefs.getString(syncKeyHexPrevKey);
  }

  /// True once pin-register confirmed the stored key.
  Future<bool> get isRegistered async {
    final prefs = await _store;
    return prefs.getBool(syncKeyRegisteredKey) ?? false;
  }

  /// Marks the stored key registered (or not) and, on success,
  /// drops the previous key: the rotation is done.
  Future<void> markRegistered(bool value) async {
    final prefs = await _store;
    await prefs.setBool(syncKeyRegisteredKey, value);
    if (value) {
      await prefs.remove(syncKeyHexPrevKey);
    }
  }

  /// The proof headers for a request body, or null when no key is
  /// stored yet. The body must be the EXACT JSON string sent to
  /// the server, so the server's HMAC matches.
  Future<Map<String, String>?> signHeaders(String bodyJson) async {
    final keyHex = await loadKeyHex();
    if (keyHex == null) {
      return null;
    }
    final timestamp = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final proof = _hmacHex(keyHex, '$timestamp\n$bodyJson');
    return {
      'X-Sync-Timestamp': timestamp,
      'X-Sync-Proof': proof,
    };
  }

  /// The proof headers for a key rotation, keyed by the PREVIOUS
  /// key over the fixed rotation message. Null when there is no
  /// previous key (first registration needs no proof).
  Future<Map<String, String>?> rotationHeaders() async {
    final prevHex = await loadPrevKeyHex();
    if (prevHex == null) {
      return null;
    }
    final timestamp = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final proof = _hmacHex(prevHex, '$rotationMessagePrefix$timestamp');
    return {
      'X-Sync-Timestamp': timestamp,
      'X-Sync-Proof': proof,
    };
  }

  /// The exact body string plus headers for one Edge Function
  /// call: the JSON string is computed once here, so the signed
  /// bytes and the sent bytes are identical.
  Future<({String bodyJson, Map<String, String> headers})> signedCall(
    Map<String, dynamic> body,
  ) async {
    final bodyJson = jsonEncode(body);
    final headers = <String, String>{
      'Content-Type': 'application/json',
    };
    final proof = await signHeaders(bodyJson);
    if (proof != null) {
      headers.addAll(proof);
    }
    return (bodyJson: bodyJson, headers: headers);
  }

  String _hmacHex(String keyHex, String message) {
    final hmac = Hmac(sha256, _hexToBytes(keyHex));
    final digest = hmac.convert(utf8.encode(message));
    return digest.toString();
  }
}
