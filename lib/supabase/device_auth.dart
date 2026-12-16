// Device authentication (D-033, replaces D-012; F-01/F-08;
// first registration is gated by the owner code word, R-369).
//
// The owner's app proves it knows the device sync key on every
// protected Edge Function call, with a replay-proof v2 protocol
// (F-01):
//
//   X-Sync-Device     the device id (client-generated UUID v4;
//                     NOT a secret — it names the device_auth row)
//   X-Sync-Timestamp  unix seconds
//   X-Sync-Nonce      32 lowercase hex chars, fresh per request
//   X-Sync-Proof      HMAC-SHA256 of
//                     `POST\n/functions/v1/<endpoint>\n<timestamp>\n`
//                     `<nonce>\n<sha256 hex of the raw body>`
//
// The proof binds to the endpoint, the moment, the nonce and the
// exact body — every endpoint, sync-ingest included (R-357
// transition: this client no longer sends the pathless form or
// the legacy no-nonce rotation proof; the server still accepts
// both from v1.9.11 clients in the field until the transition
// release is installed everywhere, then they are removed).
//
// The sync key is a RANDOM 32-byte key per device (F-08), stored
// in secure storage (flutter_secure_storage), never in
// SharedPreferences and never derived from the PIN anymore. The
// PIN only unlocks locally. One device_auth row exists per device
// (single-manager app, D-018 — one owner, several devices of
// their own).
//
// Migration (F-08): an install that still signs with the legacy
// PIN-derived key keeps working until the migration succeeds:
// on the next unlock/registration, a random key is staged as the
// pending key, rotated server-side with a proof keyed by the old
// key, and only then promoted to the active key and the legacy
// hex deleted from SharedPreferences. If the rotation fails
// (offline), the old key keeps signing — the owner is never
// locked out by a failed migration.
//
// First registration (R-369, D-121, superseding open
// registration D-106): a NEW device must present the owner's
// one code word to pin-register before the server inserts its
// row; the app asks for it on first install, before PIN setup.
// An already-registered device never sees that screen again
// (see [DeviceAuth.codeWordRequired]) and its rotation/sync
// proofs are unchanged. The code word itself is never stored
// on the device or baked into the app — it is typed once, sent
// once over HTTPS, and forgotten.
//
// This file holds only the pure pieces (derive, store, sign). The
// network registration (pin-register) lives in SupabaseService,
// which owns the client; PinLock ensures the key is stored at
// unlock time, before Supabase is even initialized.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/supabase/clock_skew.dart';

/// SharedPreferences key for the derived sync key (hex). Legacy:
/// only installs that never migrated still have this key.
const String syncKeyHexKey = 'sync_key_hex';

/// SharedPreferences key for the previous sync key (hex): kept
/// after a PIN change so the rotation can prove the old key.
const String syncKeyHexPrevKey = 'sync_key_hex_prev';

/// SharedPreferences key: true once pin-register confirmed this
/// key on the server.
const String syncKeyRegisteredKey = 'sync_key_registered';

/// SharedPreferences key: the device id (client-generated UUID
/// v4). Not a secret — it names the device_auth row.
const String deviceIdKey = 'device_id';

/// SharedPreferences key: true once a random key is active and
/// the legacy PIN-derived key is gone.
const String syncKeyMigratedKey = 'sync_key_migrated';

/// Secure-storage key for the active random sync key (hex).
const String secureActiveKeyKey = 'sync_key_active';

/// Secure-storage key for the pending random sync key (hex):
/// staged by the migration, never signed with until promoted.
const String securePendingKeyKey = 'sync_key_pending';

/// Secure-storage key for the previous random sync key (hex):
/// kept while a PIN-change / age rotation is staged, so the
/// rotation can prove the old key. Never in SharedPreferences.
const String securePrevKeyKey = 'sync_key_prev_secure';

/// SharedPreferences key: when the active key was created
/// (millis). Drives the 180-day auto-rotation (F-37); the
/// server stamps a 365-day expiry and an expired key may
/// still prove a rotation, so offline use never locks out.
const String syncKeyCreatedMillisKey = 'sync_key_created_millis';

/// Age after which the client rotates the device key when
/// online (F-37).
const Duration syncKeyRotationAge = Duration(days: 180);

/// Fixed salt for the LEGACY sync-key derivation. Public by
/// design: the secrecy is in the PIN, not the salt. New installs
/// never derive a key from the PIN.
const String syncKeySalt = 'paradise-sync-v1';

/// The signed message prefix for a key rotation (legacy form):
/// the proof is computed over this prefix plus the timestamp and
/// the SHA-256 hash of the exact request body, keyed by the OLD
/// key (P-02). The body hash binds the proof to the body: a
/// captured proof cannot be replayed with a different body.
const String rotationMessagePrefix = 'pin-register\n';

/// The signed message prefix for a wipe confirmation (F-01):
/// the X-Wipe-Confirm header is the HMAC of this prefix plus the
/// timestamp and nonce, keyed by the device key.
const String wipeConfirmMessagePrefix = 'wipe-confirm\n';

/// Derives the 32-byte sync key from a PIN and returns it as 64
/// lowercase hex chars. LEGACY (F-08): only the migration and
/// installs that never migrated use this. Pure: no storage, no
/// network. The iteration count stays 100,000: the server's
/// legacy rotation proof is keyed by this exact derivation, so
/// changing it would break rotation for unmigrated installs.
/// The hash runs on a worker isolate (P-09), never on the UI
/// isolate.
Future<String> deriveSyncKeyHex(String pin) async {
  final bytes = await pbkdf2Sha256Async(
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

String _randomHex(int byteCount) {
  final random = Random.secure();
  final bytes = List<int>.generate(byteCount, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

String _uuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int i) => bytes[i].toRadixString(16).padLeft(2, '0');
  return '${hex(0)}${hex(1)}${hex(2)}${hex(3)}-'
      '${hex(4)}${hex(5)}-${hex(6)}${hex(7)}-'
      '${hex(8)}${hex(9)}-${hex(10)}${hex(11)}${hex(12)}${hex(13)}${hex(14)}${hex(15)}';
}

String _sha256Hex(String message) {
  return sha256.convert(utf8.encode(message)).toString();
}

/// The secure key store (flutter_secure_storage). Abstracted so
/// tests can inject an in-memory fake: the real store has no
/// implementation under widget tests, and a call to it there
/// would never answer.
abstract class SecureKeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// The real secure store.
class FlutterSecureStorageKeyStore implements SecureKeyStore {
  FlutterSecureStorageKeyStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// The device sync key: derivation, storage and request signing.
class DeviceAuth {
  DeviceAuth({SharedPreferences? prefs, SecureKeyStore? secureStore})
      : _prefs = prefs,
        _secureStore = secureStore ?? FlutterSecureStorageKeyStore();

  final SharedPreferences? _prefs;
  final SecureKeyStore _secureStore;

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

  /// Reads one secure-storage value. A failure reads as "not
  /// stored": secure storage must never crash a sign or unlock.
  /// Deliberately NO timeout: a timeout leaves a pending Timer
  /// that fails widget-test teardown, and a hung secure store
  /// is only reachable on a broken device.
  Future<String?> _readSecure(String key) async {
    try {
      return await _secureStore.read(key);
    } catch (_) {
      return null;
    }
  }

  /// The device id, generated once (UUID v4) and kept in
  /// SharedPreferences. Not a secret: it names the device_auth
  /// row, and the proof still needs the key.
  Future<String> get deviceId async {
    final prefs = await _store;
    final existing = prefs.getString(deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = _uuidV4();
    await prefs.setString(deviceIdKey, id);
    return id;
  }

  /// Ensures a device sync key is stored and returns its hex.
  ///
  /// F-37: a NEW device (no legacy key) generates a secure
  /// random key FIRST and stores it in secure storage — a
  /// PIN-derived key is never written to SharedPreferences and
  /// never registered. If secure storage fails, this throws
  /// and NO key is registered: the failure must not leave a
  /// PIN-derived key live (4-digit PIN, known fixed salt).
  ///
  /// A legacy install (PIN-derived key already stored, server
  /// row may exist) keeps signing with it until the migration
  /// rotation succeeds; if the PIN changed, the old derived
  /// key becomes the previous key and a random pending key is
  /// staged instead of deriving a new PIN key.
  Future<String> storeDerivedKey(String pin) async {
    final prefs = await _store;
    if (prefs.getBool(syncKeyMigratedKey) == true) {
      final active = await _readSecure(secureActiveKeyKey);
      if (active != null) return active;
      // Flag set but no active key (broken secure storage):
      // fall through to the legacy/new handling below.
    }
    final current = prefs.getString(syncKeyHexKey);
    if (current == null) {
      // New device: secure random key first, never PIN-derived.
      final next = _randomHex(32);
      await _secureStore.write(secureActiveKeyKey, next);
      await prefs.setBool(syncKeyMigratedKey, true);
      await prefs.setBool(syncKeyRegisteredKey, false);
      await prefs.setInt(
        syncKeyCreatedMillisKey,
        DateTime.now().millisecondsSinceEpoch,
      );
      return next;
    }
    final derived = await deriveSyncKeyHex(pin);
    if (derived == current) return current;
    // PIN changed on a legacy install: stage a random rotation
    // (old derived key proves it), never store a new derived key.
    await prefs.setString(syncKeyHexPrevKey, current);
    await prefs.setBool(syncKeyRegisteredKey, false);
    await beginKeyMigration(force: true);
    return current;
  }

  /// Stages a device-key rotation for a PIN change (F-37):
  /// a fresh random pending key, the current key kept as the
  /// previous key for the rotation proof, registration flag
  /// cleared so the next online attempt rotates server-side
  /// and promotes. Offline, the old key keeps signing — the
  /// rotation completes on the next connection, never locking
  /// the owner out. Returns false when no key exists yet.
  Future<bool> rotateKeyForPinChange() async {
    final current = await loadKeyHex();
    if (current == null) return false;
    final prefs = await _store;
    if (prefs.getBool(syncKeyMigratedKey) == true) {
      try {
        await _secureStore.write(securePrevKeyKey, current);
      } catch (_) {
        return false;
      }
    } else {
      await prefs.setString(syncKeyHexPrevKey, current);
    }
    final pending = _randomHex(32);
    try {
      await _secureStore.write(securePendingKeyKey, pending);
    } catch (_) {
      return false;
    }
    await prefs.setBool(syncKeyRegisteredKey, false);
    return true;
  }

  /// True when the active key is older than
  /// [syncKeyRotationAge] (unknown age counts as due only for
  /// a migrated key with no stamp, so it gets one rotation).
  Future<bool> get keyRotationDue async {
    final prefs = await _store;
    if (await loadPendingKeyHex() != null) return true;
    final created = prefs.getInt(syncKeyCreatedMillisKey);
    if (created == null) return false;
    return DateTime.now().millisecondsSinceEpoch - created >
        syncKeyRotationAge.inMilliseconds;
  }

  /// The stored key hex, or null when no PIN has been entered yet.
  /// The active random key wins — but ONLY when the migrated flag
  /// is set. On a legacy install the secure store is never read
  /// here: it has no implementation under widget tests (the call
  /// would never answer and the biometric check at
  /// pin_lock.dart would stall), and the legacy key in
  /// SharedPreferences is the signing key until the migration
  /// promotes a random one. The pending key is NEVER returned:
  /// until the server confirms the rotation, the legacy key is
  /// the only one that verifies.
  Future<String?> loadKeyHex() async {
    final prefs = await _store;
    if (prefs.getBool(syncKeyMigratedKey) == true) {
      final active = await _readSecure(secureActiveKeyKey);
      if (active != null) return active;
    }
    return prefs.getString(syncKeyHexKey);
  }

  /// The previous key hex (for rotation proofs), or null.
  Future<String?> loadPrevKeyHex() async {
    final secure = await _readSecure(securePrevKeyKey);
    if (secure != null) return secure;
    final prefs = await _store;
    return prefs.getString(syncKeyHexPrevKey);
  }

  /// The pending (staged, not yet promoted) key hex, or null.
  /// Tests and the migration trigger only — never signed with.
  Future<String?> loadPendingKeyHex() => _readSecure(securePendingKeyKey);

  /// True once pin-register confirmed the stored key.
  Future<bool> get isRegistered async {
    final prefs = await _store;
    return prefs.getBool(syncKeyRegisteredKey) ?? false;
  }

  /// Ensures a device sync key exists WITHOUT a PIN (R-369):
  /// the code-word registration runs before PIN setup, so the
  /// key must be generated first and registered with the code
  /// word. An existing key (active random or legacy) is returned
  /// as-is; a fresh install gets a random key in secure storage,
  /// exactly like [storeDerivedKey]'s new-device branch. Throws
  /// when secure storage fails — no key, no registration.
  Future<String> ensureDeviceKey() async {
    final existing = await loadKeyHex();
    if (existing != null) return existing;
    final prefs = await _store;
    final next = _randomHex(32);
    await _secureStore.write(secureActiveKeyKey, next);
    await prefs.setBool(syncKeyMigratedKey, true);
    await prefs.setBool(syncKeyRegisteredKey, false);
    await prefs.setInt(
      syncKeyCreatedMillisKey,
      DateTime.now().millisecondsSinceEpoch,
    );
    return next;
  }

  /// True when this install must ask for the owner code word
  /// before it can register (R-369): it is not registered yet
  /// AND no rotation proof is staged. An already-registered
  /// device (the upgrade path) and a device mid-rotation (the
  /// server row exists, the old key proves it) never see the
  /// code-word screen. Pure predicate, split out for tests.
  static bool codeWordRequiredFor({
    required bool registered,
    required bool hasPrevKey,
  }) =>
      !registered && !hasPrevKey;

  /// [codeWordRequiredFor] read from this install's storage.
  /// Never throws. A storage failure answers "not required":
  /// wrongly asking a registered device for the code word would
  /// break the upgrade promise, while a fresh install whose
  /// storage read failed once is asked again on the next launch
  /// (the flag is still unset) and sync simply waits meanwhile.
  Future<bool> get codeWordRequired async {
    try {
      if (await isRegistered) return false;
      return codeWordRequiredFor(
        registered: false,
        hasPrevKey: await loadPrevKeyHex() != null,
      );
    } catch (_) {
      return false;
    }
  }

  /// Marks the stored key registered (or not) and, on success,
  /// drops the previous key (the rotation is done).
  Future<void> markRegistered(bool value) async {
    final prefs = await _store;
    await prefs.setBool(syncKeyRegisteredKey, value);
    if (value) {
      await prefs.remove(syncKeyHexPrevKey);
    }
  }

  /// True when this install still signs with a legacy PIN-derived
  /// key and has no random key yet. Reads the migrated flag only,
  /// never the secure store (see [loadKeyHex]).
  Future<bool> get needsKeyMigration async {
    if (await loadPendingKeyHex() != null) return true;
    final prefs = await _store;
    if (prefs.getBool(syncKeyMigratedKey) == true) return false;
    return prefs.getString(syncKeyHexKey) != null;
  }

  /// Stages the migration (F-08): generates a random 32-byte key
  /// and stores it as the PENDING key in secure storage. Returns
  /// the pending key hex, or null when this install needs no
  /// migration. Idempotent: a staged pending key is returned
  /// again instead of generating a new one. The pending key is
  /// never signed with until [completeKeyMigration] promotes it.
  Future<String?> beginKeyMigration({bool force = false}) async {
    final prefs = await _store;
    final pending = await _readSecure(securePendingKeyKey);
    if (pending != null && !force) return pending;
    if (prefs.getBool(syncKeyMigratedKey) == true && !force) return null;
    if (prefs.getString(syncKeyHexKey) == null) return null;
    final next = _randomHex(32);
    try {
      await _secureStore.write(securePendingKeyKey, next);
    } catch (_) {
      return null;
    }
    return next;
  }

  /// Promotes the staged pending key to the active key and
  /// deletes every trace of the legacy PIN-derived key. Returns
  /// false when no pending key is staged. The migrated flag is
  /// set BEFORE the legacy keys are removed: a crash between the
  /// flag and the removal still signs with the active key, and a
  /// crash before the flag leaves the legacy key in place so the
  /// migration can simply retry.
  Future<bool> completeKeyMigration() async {
    final pending = await _readSecure(securePendingKeyKey);
    if (pending == null) return false;
    try {
      await _secureStore.write(secureActiveKeyKey, pending);
    } catch (_) {
      return false;
    }
    final prefs = await _store;
    await prefs.setBool(syncKeyMigratedKey, true);
    try {
      await _secureStore.delete(securePendingKeyKey);
    } catch (_) {
      // The pending key lingers harmlessly; it is never signed
      // with and the next migration attempt drops it.
    }
    await prefs.remove(syncKeyHexKey);
    await prefs.remove(syncKeyHexPrevKey);
    try {
      await _secureStore.delete(securePrevKeyKey);
    } catch (_) {}
    await prefs.setInt(
      syncKeyCreatedMillisKey,
      DateTime.now().millisecondsSinceEpoch,
    );
    await prefs.setBool(syncKeyRegisteredKey, true);
    return true;
  }

  /// Deletes all key material (secure + legacy) after a wipe.
  /// The device id is KEPT: the wiped device re-registers under
  /// the same id, with the owner code word (R-369).
  ///
  /// Every delete is attempted even when an earlier one fails,
  /// and failures are AGGREGATED and thrown (R-357): a wipe
  /// that could not delete key material must report honestly
  /// instead of claiming success while a usable sync key
  /// survives on the device.
  Future<void> clearAllKeyMaterial() async {
    final failures = <String>[];
    Future<void> attempt(String what, Future<void> Function() delete) async {
      try {
        await delete();
      } catch (e) {
        failures.add('$what: $e');
      }
    }

    await attempt(
      'active key',
      () => _secureStore.delete(secureActiveKeyKey),
    );
    await attempt(
      'pending key',
      () => _secureStore.delete(securePendingKeyKey),
    );
    await attempt(
      'previous secure key',
      () => _secureStore.delete(securePrevKeyKey),
    );
    final prefs = await _store;
    await attempt('legacy key', () => prefs.remove(syncKeyHexKey));
    await attempt('previous key', () => prefs.remove(syncKeyHexPrevKey));
    await attempt(
      'registered flag',
      () => prefs.remove(syncKeyRegisteredKey),
    );
    await attempt('migrated flag', () => prefs.remove(syncKeyMigratedKey));
    await attempt(
      'key created stamp',
      () => prefs.remove(syncKeyCreatedMillisKey),
    );
    if (failures.isNotEmpty) {
      throw StateError(
        'could not delete all key material (${failures.join('; ')})',
      );
    }
  }

  String _hmacHex(String keyHex, String message) {
    final hmac = Hmac(sha256, _hexToBytes(keyHex));
    final digest = hmac.convert(utf8.encode(message));
    return digest.toString();
  }

  /// The proof headers for a request body, or null when no key is
  /// stored yet. The body must be the EXACT JSON string sent to
  /// the server, so the server's HMAC matches. With [functionName]
  /// the proof is bound to that endpoint
  /// (`POST\n/functions/v1/<name>\n<timestamp>\n<nonce>\n`
  /// `<sha256(body)>`); without it the pathless form is used
  /// (sync-ingest only). With [includeWipeConfirm] the same
  /// timestamp and nonce also produce the X-Wipe-Confirm header
  /// (wipe-data only). The device id travels in X-Sync-Device.
  Future<Map<String, String>?> signHeaders(
    String bodyJson, {
    String? functionName,
    bool includeWipeConfirm = false,
  }) async {
    final keyHex = await loadKeyHex();
    if (keyHex == null) {
      return null;
    }
    final timestamp = '${ClockSkew.nowSeconds()}';
    final nonce = _randomHex(16);
    final bodyHash = _sha256Hex(bodyJson);
    final message = functionName == null
        ? 'POST\n$timestamp\n$nonce\n$bodyHash'
        : 'POST\n/functions/v1/$functionName\n$timestamp\n$nonce\n$bodyHash';
    final headers = <String, String>{
      'X-Sync-Device': await deviceId,
      'X-Sync-Timestamp': timestamp,
      'X-Sync-Nonce': nonce,
      'X-Sync-Proof': _hmacHex(keyHex, message),
    };
    if (includeWipeConfirm) {
      headers['X-Wipe-Confirm'] = _hmacHex(
        keyHex,
        '$wipeConfirmMessagePrefix$timestamp\n$nonce',
      );
    }
    return headers;
  }

  /// The headers for the pin-register call. A rotation (the
  /// device already has a server row) needs the old-key proof
  /// over the v2 rotation message, keyed by the PREVIOUS key.
  /// A first registration needs no proof header: the owner code
  /// word travels in the body instead (R-369), and only the
  /// device id travels in headers, so the server can name the
  /// new device_auth row. [bodyJson] is the exact JSON body the
  /// caller is about to send: the legacy fallback (no current
  /// key) binds its proof to that body (P-02), and without it no
  /// legacy proof can be issued at all — an unbound proof is
  /// never sent.
  Future<Map<String, String>> rotationHeaders({String? bodyJson}) async {
    final prevHex = await loadPrevKeyHex();
    final id = await deviceId;
    if (prevHex == null) {
      // First registration: the code word in the body is the
      // gate (R-369); the device id names the new row.
      return {'X-Sync-Device': id};
    }
    final keyHex = await loadKeyHex();
    if (keyHex == null) {
      // No current key readable: the v2 rotation proof is keyed
      // by the PREVIOUS key over the exact body, so it needs no
      // current key (R-357 transition — the legacy no-nonce
      // form is no longer issued by this client; the server
      // still accepts it from v1.9.11 in the field). Without
      // the body there is nothing to bind, so no proof is
      // issued: the caller sends no proof and the server
      // refuses the rotation.
      if (bodyJson == null) {
        return {'X-Sync-Device': id};
      }
      return rotationHeadersForOldKey(prevHex, bodyJson);
    }
    return rotationHeadersForOldKey(
      prevHex,
      jsonEncode({'syncKeyHex': keyHex}),
    );
  }

  /// The v2 rotation headers keyed by an explicit old key over an
  /// explicit body: the migration trigger uses this to rotate from
  /// the legacy PIN-derived key to a staged random key.
  Future<Map<String, String>> rotationHeadersForOldKey(
    String oldKeyHex,
    String bodyJson,
  ) async {
    final timestamp = '${ClockSkew.nowSeconds()}';
    final nonce = _randomHex(16);
    final bodyHash = _sha256Hex(bodyJson);
    final proof = _hmacHex(
      oldKeyHex,
      '${rotationMessagePrefix}POST\n/functions/v1/pin-register\n'
      '$timestamp\n$nonce\n$bodyHash',
    );
    return {
      'X-Sync-Device': await deviceId,
      'X-Sync-Timestamp': timestamp,
      'X-Sync-Nonce': nonce,
      'X-Sync-Proof': proof,
    };
  }

  /// The exact body string plus headers for one Edge Function
  /// call: the JSON string is computed once here, so the signed
  /// bytes and the sent bytes are identical.
  Future<({String bodyJson, Map<String, String> headers})> signedCall(
    Map<String, dynamic> body, {
    String? functionName,
    bool includeWipeConfirm = false,
  }) async {
    final bodyJson = jsonEncode(body);
    final headers = <String, String>{
      'Content-Type': 'application/json',
    };
    final proof = await signHeaders(
      bodyJson,
      functionName: functionName,
      includeWipeConfirm: includeWipeConfirm,
    );
    if (proof != null) {
      headers.addAll(proof);
    }
    return (bodyJson: bodyJson, headers: headers);
  }
}
