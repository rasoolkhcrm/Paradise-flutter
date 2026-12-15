/// SharedPreferences-backed [LedgerBackend] adapter.
///
/// REPLACEABLE SEAM: this is the only file in `lib/accounting/` that
/// touches a Flutter plugin. The ledger itself (`ledger_store.dart`)
/// only ever talks to the [LedgerBackend] interface in `storage.dart`,
/// so Paradise's local store can replace this adapter without touching
/// any ledger logic. Do not import this file from `ledger_store.dart`
/// or from any pure-Dart test — inject the backend through the
/// [LedgerStore] constructor instead.
///
/// SOURCE: Locket SMS Engine v0.15.0 `core/storage/local_store.dart`
/// (`JsonStore`) is NOT in the source bundle, so this adapter is
/// written from the contract `ledger_store.dart` requires: one key
/// holds one JSON-encoded list; saves report whether the write really
/// reached storage; unreadable stored data is corruption
/// ([CorruptStoreException]), never silently an empty list.
///
/// Encoding: each key stores a single JSON string — a JSON array of
/// objects for [loadList]/[saveList], a JSON array of strings for
/// [loadStringList]/[saveStringList]. A key that was never written
/// reads as an empty list.
library;

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/storage.dart';
import 'package:paradise/storage/local_schema.dart';

/// The production [LedgerBackend]: every ledger list lives under its
/// key in SharedPreferences as one JSON string.
class JsonStore implements LedgerBackend {
  JsonStore({SharedPreferences? prefs}) : _prefs = prefs;

  /// Cross-isolate freshness without the v1.9.13 jank (R-365):
  /// reload() re-fetches the WHOLE preferences map over the
  /// platform channel, and the audit fix called it before every
  /// single key read — one dashboard load paid 13-14 full
  /// reloads. Reloads are now coalesced process-wide: at most
  /// one real reload per [reloadWindow], concurrent callers
  /// share the in-flight one. A background-isolate write is
  /// still picked up by the first read after the window (and
  /// every page load / resume / SMS apply happens well after
  /// it), while a burst of reads in one load sequence pays
  /// exactly one reload.
  static const Duration reloadWindow = Duration(milliseconds: 250);
  static DateTime? _lastReloadAt;
  static Future<void>? _reloadInFlight;

  /// Coalesced reload shared by every prefs reader in the app.
  static Future<void> reloadCoalesced(SharedPreferences store) {
    final inFlight = _reloadInFlight;
    if (inFlight != null) return inFlight;
    final last = _lastReloadAt;
    if (last != null && DateTime.now().difference(last) < reloadWindow) {
      return Future<void>.value();
    }
    final future = () async {
      try {
        await store.reload();
      } finally {
        _lastReloadAt = DateTime.now();
        _reloadInFlight = null;
      }
    }();
    _reloadInFlight = future;
    return future;
  }

  /// Test hook: forget the coalescing window.
  static void resetReloadCoalescingForTest() {
    _lastReloadAt = null;
    _reloadInFlight = null;
  }

  /// When null, the instance is lazily obtained on first use, so a
  /// [JsonStore] can be constructed before the plugin is ready.
  final SharedPreferences? _prefs;

  SharedPreferences? _cached;

  Future<SharedPreferences> _store() async {
    return _cached ??= _prefs ?? await SharedPreferences.getInstance();
  }

  @override
  Future<List<Map<String, dynamic>>> loadList(String key) async {
    final store = await _store();
    // Cross-isolate freshness (audit F-15): the background SMS
    // engine is a separate isolate with its own
    // SharedPreferences cache; without reload() this isolate
    // reads (and then whole-list-saves over) a stale snapshot.
    await reloadCoalesced(store);
    final raw = store.getString(key);
    if (raw == null) {
      return [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw CorruptStoreException(key);
      }
      // F-43: one non-object row is quarantined, not fatal to
      // the whole list; it is re-appended verbatim on save.
      final rows = <Map<String, dynamic>>[];
      for (final entry in decoded) {
        if (entry is Map<String, dynamic>) {
          rows.add(entry);
        } else if (entry is Map) {
          rows.add(Map<String, dynamic>.from(entry));
        } else {
          RowQuarantine.record(key, {'__quarantined_raw': entry});
        }
      }
      return rows;
    } on CorruptStoreException {
      rethrow;
    } catch (_) {
      throw CorruptStoreException(key);
    }
  }

  @override
  Future<bool> saveList(String key, List<Map<String, dynamic>> value) async {
    final store = await _store();
    // Downgrade guard (F-43): data stamped by a newer schema
    // than this build understands is never overwritten.
    final stamped = store.getInt(localSchemaVersionKey);
    if (stamped != null && stamped > currentLocalSchemaVersion) {
      return false;
    }
    try {
      var stored = const <Map<String, dynamic>>[];
      try {
        stored = await loadList(key);
      } catch (_) {
        stored = const [];
      }
      final merged = preserveUnknownFields(key, stored, value)
          .map((row) => row.containsKey('__quarantined_raw')
              ? row['__quarantined_raw']
              : row)
          .toList();
      return await store.setString(key, jsonEncode(merged));
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<String>> loadStringList(String key) async {
    final store = await _store();
    await reloadCoalesced(store);
    final raw = store.getString(key);
    if (raw == null) {
      return [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw CorruptStoreException(key);
      }
      return decoded.map<String>((entry) {
        if (entry is String) {
          return entry;
        }
        throw CorruptStoreException(key);
      }).toList();
    } on CorruptStoreException {
      rethrow;
    } catch (_) {
      throw CorruptStoreException(key);
    }
  }

  @override
  Future<bool> saveStringList(String key, List<String> value) async {
    final store = await _store();
    try {
      return await store.setString(key, jsonEncode(value));
    } catch (_) {
      return false;
    }
  }
}
