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
// Serial awaited writes (F-09): every mutation snapshots the whole
// queue and passes it through [SerialPrefsWriter] — one writer per
// queue, at most one setString in flight, and the Future a mutation
// returns completes only after its snapshot is durably written.
// Callers that must not lose the write (the background SMS engine,
// the photo drain) await that Future (or [PersistentOutbox.flush]).
// A failed write is logged and recorded in [SerialPrefsWriter.lastError],
// never swallowed — the in-memory queue keeps working and the next
// mutation retries the save. The SQLite/Drift migration is a
// planned phase, not done here: SharedPreferences still holds one
// JSON string per queue (see DECISIONS.md).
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

/// Serial, awaited SharedPreferences writer (F-09), shared by the
/// sync outbox and the photo upload queue.
///
/// One writer per queue. Every mutation snapshots its JSON and
/// passes it through [save]: at most one setString is in flight,
/// a newer snapshot replaces a queued one that has not started yet
/// (only the latest state matters — a later snapshot always
/// contains the earlier mutations), and the Future [save] returns
/// completes only after that snapshot is durably written. When
/// [prefs] is null (in-memory mode, before init or in tests) the
/// Future completes at once and nothing is persisted.
///
/// The write starts synchronously when the writer is idle: the
/// setString call is made in the same call stack as the mutation,
/// so a restart in that same stack still sees the new value (the
/// SharedPreferences plugin applies the write to its in-memory
/// cache synchronously; on a real device the platform write is
/// already handed over). A queued write starts only after the one
/// in flight completes, so two mutations can never interleave
/// their writes and the stored JSON is always a whole snapshot.
///
/// Failures are never swallowed: a setString that returns false
/// or throws is logged with debugPrint and recorded in
/// [lastError] (cleared by the next successful save), and the
/// returned Future still completes normally — a failed save must
/// never crash a caller that awaited it. The in-memory queue keeps
/// working and the next mutation retries the save.
class SerialPrefsWriter {
  SerialPrefsWriter({required SharedPreferences? prefs, required String key})
      : _prefs = prefs,
        _key = key;

  final SharedPreferences? _prefs;
  final String _key;

  /// The last save failure, if any. Null when no save has failed,
  /// or after a later save succeeded. Diagnostics (and tests) read
  /// this instead of guessing whether the durable queue is intact.
  String? get lastError => _lastError;
  String? _lastError;

  /// The write currently in flight, if any.
  Future<void>? _inFlight;

  /// The newest snapshot waiting behind the in-flight write, if any.
  String? _queued;

  /// Callers waiting on a queued snapshot.
  final List<Completer<void>> _queuedWaiters = [];

  /// Writes [raw] durably, serialized behind any write already in
  /// flight. The returned Future completes when this snapshot has
  /// been written (or at once when there is no store).
  Future<void> save(String raw) {
    if (_prefs == null) {
      return Future.value();
    }
    if (_inFlight == null) {
      return _start(raw, null);
    }
    _queued = raw;
    final waiter = Completer<void>();
    _queuedWaiters.add(waiter);
    return waiter.future;
  }

  /// Drops the queued (not yet started) snapshot, if any, and
  /// completes its waiters. The full data wipe calls this before
  /// removing the stored key: a queued stale snapshot must never
  /// land after the removal and resurrect the wiped queue. A
  /// write already in flight cannot be cancelled — the caller
  /// awaits [flush] and only then removes the key, so the stale
  /// write lands first and the removal still wins.
  void discardQueued() {
    _queued = null;
    final waiters = List<Completer<void>>.of(_queuedWaiters);
    _queuedWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  /// Completes when every write started so far — and any snapshot
  /// queued behind it — is done. A durability barrier for callers
  /// that enqueued through a path they cannot await directly (the
  /// background SMS engine after applying the inbox).
  Future<void> flush() async {
    while (true) {
      final current = _inFlight;
      if (current == null) {
        return;
      }
      await current;
    }
  }

  Future<void> _start(String raw, List<Completer<void>>? waiters) {
    final write = _write(raw);
    _inFlight = write;
    unawaited(
      write.then((_) {
        _inFlight = null;
        if (waiters != null) {
          for (final waiter in waiters) {
            if (!waiter.isCompleted) {
              waiter.complete();
            }
          }
        }
        _pump();
      }),
    );
    return write;
  }

  void _pump() {
    if (_inFlight != null) {
      return;
    }
    final raw = _queued;
    if (raw == null) {
      return;
    }
    _queued = null;
    final waiters = List<Completer<void>>.of(_queuedWaiters);
    _queuedWaiters.clear();
    _start(raw, waiters);
  }

  Future<void> _write(String raw) async {
    final prefs = _prefs;
    if (prefs == null) {
      return;
    }
    try {
      final ok = await prefs.setString(_key, raw);
      if (ok) {
        _lastError = null;
      } else {
        _lastError = 'SharedPreferences.setString returned false for $_key';
        if (kDebugMode) debugPrint('SerialPrefsWriter: $_lastError');
      }
    } catch (e) {
      _lastError = 'SerialPrefsWriter: save failed for $_key: $e';
      if (kDebugMode) debugPrint(_lastError);
    }
  }
}

/// The durable sync outbox: the [SyncOutbox] queue plus a
/// SharedPreferences save after every change.
class PersistentOutbox extends SyncOutbox {
  /// Creates an outbox. When [prefs] is given, the stored queue is
  /// loaded from it at once; when it is null (before [init], or in
  /// tests) the queue starts empty and stays in memory.
  PersistentOutbox({SharedPreferences? prefs})
      : _prefs = prefs,
        _writer = SerialPrefsWriter(prefs: prefs, key: storageKey) {
    _load();
  }

  bool _recoveredFromCorruption = false;

  /// True when a stored queue document existed but could not be
  /// read (corrupt JSON, wrong shape, unknown version), so queued
  /// uploads were lost. The sync coordinator answers by rebuilding
  /// the queue from the local stores in full (audit L4) instead of
  /// trusting the parity watermark.
  bool get recoveredFromCorruption => _recoveredFromCorruption;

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

  /// Empties the shared outbox for the full data wipe (and the
  /// corrupt-PIN reset): every in-memory entry is dropped in
  /// place — long-lived holders such as the sync coordinator keep
  /// this exact instance, so replacing it would leave their copy
  /// full — any queued-but-unwritten snapshot is discarded, and
  /// the returned Future completes once a write already in flight
  /// has landed. The caller removes [storageKey] from
  /// SharedPreferences AFTER awaiting this, so no stale snapshot
  /// can rewrite the queue behind the wipe. Without this, wiped
  /// entries survived in memory and re-uploaded after the device
  /// re-registered, resurrecting deleted records.
  static Future<void> clearInstanceForWipe() async {
    final instance = _instance;
    if (instance == null) {
      return;
    }
    await instance.clearForWipe();
  }

  /// Instance form of [clearInstanceForWipe].
  Future<void> clearForWipe() async {
    super.clear();
    _writer.discardQueued();
    await _writer.flush();
  }

  final SharedPreferences? _prefs;

  /// The serial writer for this queue (F-09).
  final SerialPrefsWriter _writer;

  /// The last save failure, if any (see [SerialPrefsWriter]).
  String? get lastSaveError => _writer.lastError;

  /// Completes when every write started so far is durable.
  Future<void> flush() => _writer.flush();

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
        _recoveredFromCorruption = true;
        return;
      }
      if (decoded['version'] != storageVersion) {
        _recoveredFromCorruption = true;
        return;
      }
      final entriesJson = decoded['entries'];
      if (entriesJson is! List) {
        _recoveredFromCorruption = true;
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
      _recoveredFromCorruption = true;
      return;
    }
  }

  /// Encodes the whole queue as one JSON string (F-09): the
  /// snapshot the serial writer persists. Taken synchronously at
  /// mutation time, so a later mutation can never change what an
  /// in-flight write stores.
  String _encode() {
    return jsonEncode({
      'version': storageVersion,
      'entries': entries.map((e) => e.toJson()).toList(),
    });
  }

  /// Persists the current queue through the serial writer (F-09).
  /// The returned Future completes only after the snapshot is
  /// durably written; a failure is logged and recorded in
  /// [lastSaveError], never swallowed and never thrown.
  Future<void> _save() => _writer.save(_encode());

  @override
  Future<void> enqueue(OutboxEntry entry) {
    final before = pendingCount;
    super.enqueue(entry);
    if (pendingCount != before) {
      return _save();
    }
    return Future.value();
  }

  @override
  bool upsert(OutboxEntry entry) {
    final changed = super.upsert(entry);
    if (changed) {
      // The base signature returns bool, so this stays synchronous
      // (a Future<bool> is not a valid override of bool). The save
      // itself still goes through the serial writer, and callers
      // that must not lose the write await flush() afterwards —
      // the background SMS engine does exactly that after
      // applying the inbox. A failure is recorded in
      // lastSaveError, never swallowed.
      unawaited(_save());
    }
    return changed;
  }

  @override
  Future<void> removeConfirmed(String id) {
    final before = pendingCount;
    super.removeConfirmed(id);
    if (pendingCount != before) {
      return _save();
    }
    return Future.value();
  }

  @override
  Future<bool> markFailed(
    String id,
    String error, {
    bool entrySpecific = false,
    int? nowMillis,
  }) async {
    final quarantined = super.markFailed(
      id,
      error,
      entrySpecific: entrySpecific,
      nowMillis: nowMillis,
    );
    await _save();
    return quarantined;
  }

  /// Drops every entry and any queued snapshot. Synchronous
  /// form for callers that cannot await; the wipe uses
  /// [clearForWipe], which also waits out an in-flight write.
  @override
  void clear() {
    super.clear();
    _writer.discardQueued();
  }
}
