// PIN storage — the SharedPreferences-backed [PinStore] (R-014,
// D-022).
//
// One key holds the whole PIN record as a JSON string: the salted
// PBKDF2 hash plus the failure/lockout state. The PIN itself is
// never stored, and the record lives in the platform app-data area
// (SharedPreferences), so it survives an in-place upgrade (R-027)
// and is never inside the app folder or a committed file.

import 'package:paradise/auth/pin_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the PIN record JSON.
const String pinRecordKey = 'pin_auth_v1';

/// Production [PinStore]: the PIN record in SharedPreferences.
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
