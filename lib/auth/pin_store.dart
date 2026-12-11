// PIN storage — the secure-storage-backed [PinStore] (R-014,
// D-022, R-313).
//
// One key holds the whole PIN record as a JSON string: the salted
// PBKDF2 hash plus the failure/lockout state. The PIN itself is
// never stored. The record lives in secure storage
// (flutter_secure_storage: Android Keystore / Windows Credential
// Vault), never in plaintext — the old SharedPreferences copy is
// moved here once, on first read, and then deleted, so the two
// copies never coexist (R-313).
//
// The one thing that stays in SharedPreferences is a single
// boolean marker, [pinSetMarkerKey]: "a PIN record exists". It
// carries no salt, no hash and no lockout state — it only lets
// the native Android receivers (ParadiseSmsReceiver, which cannot
// read secure storage) keep gating background SMS on "a PIN is
// set". The marker is set on every successful record write and
// cleared on every record delete, so it can never outlive the
// record it describes.

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the PIN record JSON. LEGACY: the
/// record used to live here. Kept only as the migration source:
/// [SecurePinStore] moves it to secure storage once and deletes
/// this key. New installs never write it.
const String pinRecordKey = 'pin_auth_v1';

/// Secure-storage key for the PIN record JSON.
const String securePinRecordKey = 'pin_auth_v1';

/// SharedPreferences key for the "a PIN is set" marker (a plain
/// boolean, no secret): the native Android receivers read this
/// as `flutter.pin_auth_set` to gate background SMS. Set on
/// every successful record write, cleared on every delete.
const String pinSetMarkerKey = 'pin_auth_set';

/// Production [PinStore]: the PIN record in SharedPreferences.
/// LEGACY: kept only so [SecurePinStore] can migrate the record
/// away from it. New code must use [SecurePinStore].
class SharedPreferencesPinStore implements PinStore {
  SharedPreferencesPinStore({SharedPreferences? prefs}) : _prefs = prefs;

  /// When null, the instance is lazily obtained on first use, so a
  /// store can be constructed before the plugin is ready.
  final SharedPreferences? _prefs;

  SharedPreferences? _cached;

  Future<SharedPreferences> _store() async {
    return _cached ??= _prefs ?? await SharedPreferences.getInstance();
  }

  @override
  Future<String?> readRecord() async {
    final store = await _store();
    return store.getString(pinRecordKey);
  }

  @override
  Future<bool> writeRecord(String json) async {
    try {
      final store = await _store();
      return await store.setString(pinRecordKey, json);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> deleteRecord() async {
    try {
      final store = await _store();
      return await store.remove(pinRecordKey);
    } catch (_) {
      return false;
    }
  }
}

/// Production [PinStore]: the PIN record in secure storage
/// (R-313), with a one-time migration from the legacy
/// SharedPreferences record.
///
/// Migration (runs once, on the first read or write): when
/// secure storage holds no record but SharedPreferences still
/// has the legacy `pin_auth_v1` record, the record is copied to
/// secure storage and the legacy copy is deleted. A failed
/// migration leaves the legacy copy untouched and retries on
/// the next read — the owner is never locked out by a failed
/// move. After a successful migration the two copies never
/// coexist: every later read and write touches secure storage
/// only.
///
/// Fail-closed (F-02): a secure-storage read error is rethrown,
/// never reported as "no record" — [PinAuth.status] turns it
/// into [PinStatus.corrupt]. The one exception is a read error
/// while a legacy record still exists (migration never ran or
/// failed): the legacy record is returned instead, so a broken
/// secure store cannot lock the owner out of their own phone.
class SecurePinStore implements PinStore {
  SecurePinStore({
    SecureKeyStore? secure,
    PinStore? legacy,
    SharedPreferences? prefs,
  })  : _secure = secure ?? FlutterSecureStorageKeyStore(),
        _legacy = legacy,
        _prefs = prefs;

  final SecureKeyStore _secure;

  /// The legacy store. Defaults to the SharedPreferences record,
  /// sharing the injected prefs instance when one was given.
  final PinStore? _legacy;

  /// When null, the instance is lazily obtained on first use, so
  /// a store can be constructed before the plugin is ready. Used
  /// only for the [pinSetMarkerKey] marker, never for the record.
  final SharedPreferences? _prefs;

  SharedPreferences? _cachedPrefs;

  PinStore get _legacyStore =>
      _legacy ?? SharedPreferencesPinStore(prefs: _prefs);

  Future<SharedPreferences> _markerStore() async {
    return _cachedPrefs ??=
        _prefs ?? await SharedPreferences.getInstance();
  }

  /// True once the one-time migration has run (successfully or
  /// with nothing to move). False while it still needs a retry.
  bool _migrated = false;

  /// Moves the legacy record to secure storage, once. Never
  /// throws: a failure leaves everything untouched and the next
  /// read retries. When secure storage already holds a record,
  /// any stale legacy copy is deleted so the two never coexist.
  Future<void> _migrateOnce() async {
    if (_migrated) {
      return;
    }
    try {
      final existing = await _secure.read(securePinRecordKey);
      if (existing != null) {
        await _deleteLegacyQuietly();
        await _setMarkerQuietly(true);
        _migrated = true;
        return;
      }
      final legacyRecord = await _legacyStore.readRecord();
      if (legacyRecord == null) {
        _migrated = true;
        return;
      }
      await _secure.write(securePinRecordKey, legacyRecord);
      await _deleteLegacyQuietly();
      await _setMarkerQuietly(true);
      _migrated = true;
    } catch (_) {
      // Migration failed (secure storage unavailable, or the
      // legacy read failed): leave both copies as they are and
      // retry on the next read. Never throw out of a migration.
      _migrated = false;
    }
  }

  Future<void> _deleteLegacyQuietly() async {
    try {
      await _legacyStore.deleteRecord();
    } catch (_) {
      // A stale legacy copy lingers until the next migration
      // attempt; the secure copy is authoritative.
    }
  }

  Future<void> _setMarkerQuietly(bool value) async {
    try {
      final store = await _markerStore();
      if (value) {
        await store.setBool(pinSetMarkerKey, true);
      } else {
        await store.remove(pinSetMarkerKey);
      }
    } catch (_) {
      // The marker is best-effort: the record itself is safe in
      // secure storage, and the next successful write retries it.
    }
  }

  @override
  Future<String?> readRecord() async {
    await _migrateOnce();
    try {
      return await _secure.read(securePinRecordKey);
    } catch (_) {
      // Secure storage unreadable: fall back to the legacy
      // record when one still exists (migration never ran or
      // failed), so a broken secure store cannot lock the owner
      // out. With no legacy record either, the error stands —
      // fail closed, never "absent".
      try {
        final legacyRecord = await _legacyStore.readRecord();
        if (legacyRecord != null) {
          return legacyRecord;
        }
      } catch (_) {
        // The legacy read failed too: fall through to rethrow.
      }
      rethrow;
    }
  }

  @override
  Future<bool> writeRecord(String json) async {
    await _migrateOnce();
    try {
      await _secure.write(securePinRecordKey, json);
    } catch (_) {
      return false;
    }
    await _setMarkerQuietly(true);
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    var secureOk = true;
    try {
      await _secure.delete(securePinRecordKey);
    } catch (_) {
      secureOk = false;
    }
    await _deleteLegacyQuietly();
    await _setMarkerQuietly(false);
    return secureOk;
  }
}
