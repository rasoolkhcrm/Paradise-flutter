// Persistent sync outbox — the on-disk sync queue (R-019, R-008,
// D-019).
//
// Choice: SharedPreferences, the store this project already uses for
// the ledger (JsonStore) and the auto-start confirmation. The whole
// queue is one JSON string under [storageKey]. Alternatives
// considered: a local JSON file via path_provider (more code for the
// same durability — the file would still live in the same app-data
// area SharedPreferences uses) and drift/sqflite (a database for a
// queue that only ever needs "oldest first, remove by id" — heavier
// than the problem). SharedPreferences is enough: the queue is small
// (one entry per account plus one per SMS transaction), every change
// rewrites one short string, and reads happen once at startup.
//
// Durability: SharedPreferences lives in the platform app-data area
// (Android app-private data, %APPDATA% on Windows), NOT inside the
// app folder, so entries survive an app restart and an in-place
// upgrade over the old version (R-027). Entries leave the queue only
// after the sync-ingest Edge Function confirms them (applied or
// skipped); failures stay queued with a growing attempt count.
//
// Recovery: the ledger is the source of truth, so a corrupt or
// future-version stored queue is dropped, never crash the app — the
// bank accounts page re-enqueues the whole ledger snapshot after
// every inbox re-scan, which rebuilds the queue from the ledger.
// One corrupt row is skipped and the rest are kept.
//
// Usage: call [PersistentOutbox.init] once in main() before runApp,
// then use [PersistentOutbox.instance] everywhere. Before init (and
// in widget tests, where init never runs) the instance is an
// in-memory queue: enqueueing works, nothing is persisted, and
// nothing throws.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/sync/sync_outbox.dart';

/// The durable sync outbox: the [SyncOutbox] queue plus a
/// SharedPreferences save after every change.
class PersistentOutbox extends SyncOutbox {
  /// Creates an outbox. When [prefs] is given, the stored queue is
  /// loaded from it at once; when it is null (before [init], or in
  /// tests) the queue starts empty and stays in memory.
  PersistentOutbox({SharedPreferences? prefs}) : _prefs = prefs {
    _load();
  }

  /// SharedPreferences key holding the whole queue as one JSON string.
  static const String storageKey = 'sync_outbox_v1';

  /// Version of the stored JSON shape. A stored version this build
  /// does not know is dropped (the ledger snapshot rebuilds it).
  static const int storageVersion = 1;

  static PersistentOutbox? _instance;

  /// The shared outbox. In-memory until [init] runs.
  static PersistentOutbox get instance => _instance ??= PersistentOutbox();

  /// Loads the saved queue from SharedPreferences. Call once in
  /// main() before runApp, so the app starts with the queue the
  /// previous launch left behind. Safe to call twice: the second call
  /// replaces the instance with a freshly loaded one.
  static Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _instance = PersistentOutbox(prefs: prefs);
  }

  /// Test-only: drops the shared instance, so the next [instance]
  /// access starts from an empty in-memory queue. The instance is a
  /// process-wide singleton, so entries enqueued by earlier tests in
  /// the same file would otherwise leak into later ones — the
  /// Settings diagnostics golden shows the pending count, and it
  /// read 9 in a full-suite run but 0 in isolation.
  @visibleForTesting
  static void resetForTest() {
    _instance = null;
  }

  final SharedPreferences? _prefs;

  /// Reads the stored queue. A missing key means an empty queue. A
  /// corrupt document or an unknown version means an empty queue too
  /// (the ledger snapshot rebuilds it); one corrupt row is skipped
  /// and the rest are kept. Never throws.
  void _load() {
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    try {
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return;
      }
      if (decoded['version'] != storageVersion) {
        return;
      }
      final entriesJson = decoded['entries'];
      if (entriesJson is! List) {
        return;
      }
      for (final item in entriesJson) {
        if (item is! Map<String, dynamic>) {
          continue;
        }
        try {
          super.enqueue(OutboxEntry.fromJson(item));
        } on FormatException {
          // One corrupt row: skip it, keep the rest.
          continue;
        }
      }
    } catch (_) {
      // A corrupt store must never stop the app from starting.
      return;
    }
  }

  /// Writes the whole queue to SharedPreferences. Best-effort: a
  /// storage failure is swallowed, so the queue keeps working in
  /// memory and the next change retries the save.
  void _save() {
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    try {
      final raw = jsonEncode({
        'version': storageVersion,
        'entries': entries.map((e) => e.toJson()).toList(),
      });
      unawaited(prefs.setString(storageKey, raw));
    } catch (_) {
      // In-memory queue keeps working; the next change retries.
    }
  }

  @override
  void enqueue(OutboxEntry entry) {
    final before = pendingCount;
    super.enqueue(entry);
    if (pendingCount != before) {
      _save();
    }
  }

  @override
  bool upsert(OutboxEntry entry) {
    final changed = super.upsert(entry);
    if (changed) {
      _save();
    }
    return changed;
  }

  @override
  void removeConfirmed(String id) {
    final before = pendingCount;
    super.removeConfirmed(id);
    if (pendingCount != before) {
      _save();
    }
  }

  @override
  void markFailed(String id, String error) {
    super.markFailed(id, error);
    _save();
  }
}
