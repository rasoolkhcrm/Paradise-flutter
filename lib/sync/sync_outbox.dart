// Sync outbox — the queue of local changes that have not reached
// Supabase yet.
//
// Design (D-008, R-019, R-008): the app is local-first. Every local
// change is written to local storage first and also queued here. When
// the internet connects, a sync worker uploads the entries in order,
// oldest first, and removes an entry only after Supabase confirms it.
// There is no manual sync button.
//
// This file is the queue model only. It is pure Dart with no Flutter
// or Supabase imports, so it can be unit-tested with `dart test`.
// The durable store is [PersistentOutbox] in persistent_outbox.dart,
// which keeps this same queue in SharedPreferences so entries survive
// an app restart; the upload worker is
// [SupabaseService.uploadOutbox]. Do not add network calls to this file.

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

/// One local change waiting to be uploaded.
class OutboxEntry {
  const OutboxEntry({
    required this.id,
    required this.entity,
    required this.entityId,
    required this.payloadJson,
    required this.createdAtMillis,
    this.attempts = 0,
    this.lastError,
    this.quarantinedUntilMillis = 0,
    int? updatedAtMillis,
  }) : updatedAtMillis = updatedAtMillis ?? createdAtMillis;

  /// Entry-specific failures (a server validation rejection of
  /// THIS entry, not a network/auth/server outage) after which
  /// the entry is quarantined: skipped by the uploader for
  /// [quarantineDuration] so one permanently-failing entry can
  /// no longer block every later entry forever (audit Batch 1,
  /// item 6). The entry is never dropped by quarantine: it
  /// stays stored, still counts as pending, and is retried
  /// when the quarantine expires — or at once when its payload
  /// changes, because [SyncOutbox.upsert] replaces it with a
  /// fresh entry (attempts and quarantine reset).
  static const int quarantineThreshold = 5;

  /// How long a quarantined entry is skipped before one more
  /// retry. A day is long enough that a bad entry stops
  /// poisoning every sync run (each run otherwise re-sends the
  /// whole batch one by one to isolate it), and short enough
  /// that a server-side fix is picked up without an app update.
  static const Duration quarantineDuration = Duration(hours: 24);

  /// Unique id of the entry inside the local queue (for example
  /// 'sync-tx-doc-`<hash>`'). Never sent to Supabase.
  final String id;

  /// What kind of record changed: 'bank_account', 'transaction',
  /// one of the Phase 5 entities ('property', 'deal',
  /// 'obligation', 'personal_asset', 'journal_entry',
  /// 'trash_record'), or 'delete' (remove a server row).
  /// 'person' is legacy only (the People section is gone, R-260):
  /// a queued 'person' entry is dropped by the uploader, never
  /// sent (R-269).
  /// Must match the entity names the sync-ingest Edge Function
  /// accepts (see lib/sync/sync_payloads.dart and
  /// lib/sync/phase5_sync.dart).
  final String entity;

  /// Id of the changed record, as a UUID (see
  /// [syncUuidForLocalId] in sync_payloads.dart). The Edge Function
  /// requires entity_id to be a uuid.
  final String entityId;

  /// The change itself, as JSON. The worker sends this to Supabase.
  final String payloadJson;

  /// When the change was made, in milliseconds since the epoch (UTC).
  final int createdAtMillis;

  /// How many upload attempts have failed so far.
  final int attempts;

  /// The last upload error, if any.
  final String? lastError;

  /// Epoch millis until which the uploader skips this entry
  /// (see [quarantineThreshold]). 0 means not quarantined.
  /// Stored with the entry, so quarantine survives a restart.
  final int quarantinedUntilMillis;

  /// When this payload replaced any earlier payload for the same
  /// record (audit F-11/F-15). Cross-isolate queue merges compare
  /// it so a stale whole-queue snapshot cannot resurrect an older
  /// payload over a newer edit.
  final int updatedAtMillis;

  /// Content hash of the exact payload (audit F-11/F-16):
  /// confirmation, failure and already-uploaded checks apply to
  /// this exact payload, never merely to the entry id.
  String get payloadHash => sha256.convert(utf8.encode(payloadJson)).toString();

  /// Identity of the record this entry uploads/deletes.
  String get recordKey => '$entity|$entityId';

  /// True while this entry is quarantined at [nowMillis].
  bool isQuarantinedAt(int nowMillis) => quarantinedUntilMillis > nowMillis;

  /// This entry after one more failed attempt. Only an
  /// [entrySpecific] failure (the server rejected this entry's
  /// payload) can quarantine it, and only once the attempts
  /// reach [quarantineThreshold]: a network outage or an auth
  /// failure must never quarantine an innocent head entry. A
  /// retry after quarantine expiry that fails entry-specifically
  /// again re-quarantines for another [quarantineDuration].
  OutboxEntry withFailedAttempt(
    String error, {
    bool entrySpecific = false,
    int? nowMillis,
  }) {
    final nextAttempts = attempts + 1;
    final quarantine = entrySpecific && nextAttempts >= quarantineThreshold;
    return OutboxEntry(
      id: id,
      entity: entity,
      entityId: entityId,
      payloadJson: payloadJson,
      createdAtMillis: createdAtMillis,
      attempts: nextAttempts,
      lastError: error,
      quarantinedUntilMillis: quarantine
          ? (nowMillis ?? DateTime.now().millisecondsSinceEpoch) +
              quarantineDuration.inMilliseconds
          : quarantinedUntilMillis,
      updatedAtMillis: updatedAtMillis,
    );
  }

  /// Serialises the entry for the durable store. The stored JSON is
  /// the queue's on-disk form (see PersistentOutbox).
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'entity': entity,
      'entityId': entityId,
      'payloadJson': payloadJson,
      'createdAtMillis': createdAtMillis,
      'attempts': attempts,
      if (lastError != null) 'lastError': lastError,
      if (quarantinedUntilMillis != 0)
        'quarantinedUntilMillis': quarantinedUntilMillis,
      'updatedAtMillis': updatedAtMillis,
    };
  }

  /// Reads one entry back. Throws [FormatException] when a required
  /// field is missing or has the wrong type, so the durable store can
  /// skip that one corrupt row and keep the rest.
  factory OutboxEntry.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final entity = json['entity'];
    final entityId = json['entityId'];
    final payloadJson = json['payloadJson'];
    final createdAtMillis = json['createdAtMillis'];
    final attempts = json['attempts'];
    final lastError = json['lastError'];
    final quarantinedUntilMillis = json['quarantinedUntilMillis'];
    final updatedAtMillis = json['updatedAtMillis'];
    if (id is! String ||
        entity is! String ||
        entityId is! String ||
        payloadJson is! String ||
        createdAtMillis is! int ||
        (attempts != null && attempts is! int) ||
        (lastError != null && lastError is! String) ||
        (quarantinedUntilMillis != null && quarantinedUntilMillis is! int) ||
        (updatedAtMillis != null && updatedAtMillis is! int)) {
      throw const FormatException('Invalid outbox entry JSON');
    }
    return OutboxEntry(
      id: id,
      entity: entity,
      entityId: entityId,
      payloadJson: payloadJson,
      createdAtMillis: createdAtMillis,
      attempts: attempts ?? 0,
      lastError: lastError,
      quarantinedUntilMillis: quarantinedUntilMillis ?? 0,
      updatedAtMillis: updatedAtMillis,
    );
  }
}

/// A first-in-first-out queue of [OutboxEntry] values.
//
// The in-memory queue is the model. The durable store
// ([PersistentOutbox]) extends this class and saves every change to
// SharedPreferences, so entries survive an app restart and an
// in-place upgrade. The upload worker removes entries only after
// Supabase confirms them; failures stay queued.
class SyncOutbox {
  final List<OutboxEntry> _entries = [];

  /// Payload hashes the server has confirmed, by record key
  /// (audit F-13/F-16). Parity/full-rebuild enqueue skips a
  /// record whose current payload is exactly the confirmed one,
  /// so pulled records do not echo back as uploads and a
  /// watermark/clock problem can never suppress a genuinely
  /// changed payload: a changed payload hashes differently and
  /// is enqueued regardless of any watermark.
  final Map<String, String> _confirmedPayloadHashes = {};

  Map<String, String> get confirmedPayloadHashes =>
      Map.unmodifiable(_confirmedPayloadHashes);

  /// True when [entry]'s exact payload already reached the
  /// server (confirmed in this process or a previous one).
  bool isConfirmedPayload(OutboxEntry entry) =>
      _confirmedPayloadHashes[entry.recordKey] == entry.payloadHash;

  /// Records [entry]'s exact payload as server-confirmed
  /// without touching the queue (the pull uses this for rows it
  /// applied from the server, so they never echo back).
  void markPayloadConfirmed(OutboxEntry entry) {
    _confirmedPayloadHashes[entry.recordKey] = entry.payloadHash;
  }

  /// Bulk form for the pull (thousands of applied rows must
  /// persist confirmed hashes in ONE save, not one per row).
  void markPayloadsConfirmed(Iterable<OutboxEntry> entries) {
    for (final entry in entries) {
      _confirmedPayloadHashes[entry.recordKey] = entry.payloadHash;
    }
  }

  /// Restores persisted confirmed hashes (durable store load /
  /// cross-isolate merge). Existing in-memory values win unless
  /// [overwrite] — a merge passes stored values for records this
  /// isolate has not confirmed itself.
  void restoreConfirmedPayloadHashes(Map<String, String> hashes) {
    for (final e in hashes.entries) {
      _confirmedPayloadHashes.putIfAbsent(e.key, () => e.value);
    }
  }

  /// All queued entries, oldest first. Read-only view.
  List<OutboxEntry> get entries => List.unmodifiable(_entries);

  /// Adds an entry to the end of the queue. Duplicate ids are ignored
  /// so the same change is never uploaded twice.
  void enqueue(OutboxEntry entry) {
    if (_entries.any((e) => e.id == entry.id)) {
      return;
    }
    _supersedeOpposite(entry);
    _entries.add(entry);
  }

  /// Delete/restore ordering (audit F-12): an upsert for a record
  /// cancels any queued delete of that same record (a restore
  /// must not be deleted again by its own earlier queued
  /// delete, quarantined or not), and a delete cancels any
  /// queued upsert of that record (a re-delete after a restore
  /// must not be undone by the restore's queued upsert). The
  /// trash_record audit row is a different record (its own id),
  /// so deleting a record keeps its trash row queued, and
  /// restoring (which deletes the trash row) cancels a queued
  /// trash_record upsert for that trash id. A delete already in
  /// flight cannot be recalled, but the superseding entry stays
  /// queued behind it and uploads after it in the same run, so
  /// the final server state is the newest local state.
  void _supersedeOpposite(OutboxEntry entry) {
    if (entry.entity == 'delete') {
      _entries.removeWhere(
        (e) => e.entity != 'delete' && e.entityId == entry.entityId,
      );
    } else {
      _entries.removeWhere(
        (e) => e.entity == 'delete' && e.entityId == entry.entityId,
      );
    }
  }

  /// Cancels queued entries matching [test] (restore/delete
  /// paths that enqueue through a hook can also cancel
  /// explicitly). Returns how many were cancelled.
  int cancelWhere(bool Function(OutboxEntry entry) test) {
    final before = _entries.length;
    _entries.removeWhere(test);
    return before - _entries.length;
  }

  /// Adds [entry], or replaces the existing entry for the same record
  /// (same [OutboxEntry.entity] and [OutboxEntry.entityId]) when the
  /// payload changed. A bank account's balance changes with every SMS,
  /// but there must still be only one queued entry per account, always
  /// carrying the newest balance — otherwise the queue would grow one
  /// entry per SMS and upload stale balances first. A replace keeps the
  /// original queue position and creation time, but resets the attempt
  /// count and any quarantine: the new payload deserves a fresh
  /// retry, and the old failures belonged to the old payload.
  ///
  /// Returns true when the queue changed (a new entry, or a replaced
  /// payload). Returns false when an entry for the same record with
  /// the identical payload is already queued, so callers that
  /// re-enqueue a whole ledger snapshot on every re-scan do not
  /// rewrite the durable store for nothing.
  bool upsert(OutboxEntry entry) {
    final index = _entries.indexWhere(
      (e) => e.entity == entry.entity && e.entityId == entry.entityId,
    );
    if (index == -1) {
      _supersedeOpposite(entry);
      _entries.add(entry);
      return true;
    }
    if (_entries[index].payloadJson == entry.payloadJson) {
      // Even an identical re-upsert is the newest statement of
      // intent: it still cancels an opposite queued delete
      // (restore of an unchanged record, audit F-12).
      final before = _entries.length;
      _supersedeOpposite(entry);
      return _entries.length != before;
    }
    _supersedeOpposite(entry);
    final keptIndex = _entries.indexWhere(
      (e) => e.entity == entry.entity && e.entityId == entry.entityId,
    );
    _entries[keptIndex] = OutboxEntry(
      id: entry.id,
      entity: entry.entity,
      entityId: entry.entityId,
      payloadJson: entry.payloadJson,
      createdAtMillis: _entries[keptIndex].createdAtMillis,
      updatedAtMillis: entry.updatedAtMillis,
    );
    return true;
  }

  /// The oldest entry that has not been uploaded yet, or null.
  OutboxEntry? get next => _entries.isEmpty ? null : _entries.first;

  /// Number of entries waiting to be uploaded.
  int get pendingCount => _entries.length;

  /// Entries the uploader would actually attempt right now
  /// (not quarantined). The retry scheduler keys off this
  /// (R-365): one quarantined entry must not keep a full
  /// sync retrying every 30s-5min for its whole 24h
  /// quarantine; the quarantine wake timer re-runs sync when
  /// it expires.
  int actionablePendingCountAt(int nowMillis) =>
      _entries.where((e) => !e.isQuarantinedAt(nowMillis)).length;

  /// Removes an entry after Supabase confirmed it, recording
  /// its exact payload as confirmed. Prefer
  /// [removeConfirmedExact] from the uploader: an edit made
  /// while the entry was in flight replaced the payload under
  /// the same id, and removing by id alone would delete that
  /// newer edit before it ever uploaded (audit F-11).
  void removeConfirmed(String id) {
    for (final entry in _entries.where((e) => e.id == id)) {
      _confirmedPayloadHashes[entry.recordKey] = entry.payloadHash;
    }
    _entries.removeWhere((e) => e.id == id);
  }

  /// Removes [sent] only when the queued entry still carries
  /// the exact payload that was sent (audit F-11). Returns true
  /// when removed. When a newer edit replaced the payload
  /// during the flight, the entry stays queued with the new
  /// payload and uploads next; the sent payload is still
  /// recorded as confirmed for its own content.
  bool removeConfirmedExact(OutboxEntry sent) {
    _confirmedPayloadHashes[sent.recordKey] = sent.payloadHash;
    final index = _entries.indexWhere((e) => e.id == sent.id);
    if (index < 0) return false;
    if (_entries[index].payloadJson != sent.payloadJson) return false;
    _entries.removeAt(index);
    return true;
  }

  /// Drops every queued entry at once, in place. The full data
  /// wipe uses this on the shared instance: deleting only the
  /// persisted queue would leave the in-memory entries alive, and
  /// after re-registration the uploader would resurrect the wiped
  /// records on the server. In place (not a fresh instance)
  /// because long-lived holders — the sync coordinator — keep a
  /// reference to this exact queue.
  void clear() {
    _entries.clear();
    _confirmedPayloadHashes.clear();
  }

  /// How many entries are quarantined right now (see
  /// [OutboxEntry.quarantineThreshold]). They still count in
  /// [pendingCount]: quarantine skips an entry, it never hides
  /// or drops it.
  int quarantinedCountAt(int nowMillis) =>
      _entries.where((e) => e.isQuarantinedAt(nowMillis)).length;

  /// When the next quarantined entry is retried (epoch millis),
  /// or null when nothing is quarantined. Settings shows this
  /// so a quarantined entry never sits as a mysterious
  /// permanent pending count (owner report 2026-12-16).
  int? nextQuarantineRetryMillisAt(int nowMillis) {
    int? earliest;
    for (final entry in _entries) {
      if (!entry.isQuarantinedAt(nowMillis)) continue;
      if (earliest == null || entry.quarantinedUntilMillis < earliest) {
        earliest = entry.quarantinedUntilMillis;
      }
    }
    return earliest;
  }

  /// Marks an entry as failed. It stays in the queue for a later
  /// retry. Returns true when this failure quarantined the
  /// entry, so the uploader can log and surface it honestly
  /// instead of silently skipping it from then on.
  FutureOr<bool> markFailed(
    String id,
    String error, {
    bool entrySpecific = false,
    int? nowMillis,
    String? expectedPayloadJson,
  }) {
    final index = _entries.indexWhere((e) => e.id == id);
    if (index == -1) {
      return false;
    }
    // Audit F-11: a failure of the payload that was sent must
    // not burn attempts on (or quarantine) a newer edit that
    // replaced it during the flight.
    if (expectedPayloadJson != null &&
        _entries[index].payloadJson != expectedPayloadJson) {
      return false;
    }
    final before = _entries[index];
    final after = before.withFailedAttempt(
      error,
      entrySpecific: entrySpecific,
      nowMillis: nowMillis,
    );
    _entries[index] = after;
    final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    return after.isQuarantinedAt(now) && !before.isQuarantinedAt(now);
  }
}
