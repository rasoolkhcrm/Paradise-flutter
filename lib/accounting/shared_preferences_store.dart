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

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/storage.dart';
import 'package:paradise/storage/local_schema.dart';

/// The production [LedgerBackend]: every ledger list lives under its
/// key in SharedPreferences as one JSON string.
class JsonStore implements LedgerBackend {
  JsonStore({SharedPreferences? prefs}) : _prefs = prefs;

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
    await store.reload();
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
    await store.reload();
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
