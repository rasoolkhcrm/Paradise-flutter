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
// The Supabase upload worker is NOT built yet — see
// docs/SYNC_AND_BACKGROUND.md. Do not add network calls to this file.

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
  });

  /// Unique id of the entry (for example a UUID or a local row id).
  final String id;

  /// What kind of record changed, for example 'transaction' or 'account'.
  final String entity;

  /// Id of the changed record.
  final String entityId;

  /// The change itself, as JSON. The worker sends this to Supabase.
  final String payloadJson;

  /// When the change was made, in milliseconds since the epoch (UTC).
  final int createdAtMillis;

  /// How many upload attempts have failed so far.
  final int attempts;

  /// The last upload error, if any.
  final String? lastError;

  OutboxEntry withFailedAttempt(String error) {
    return OutboxEntry(
      id: id,
      entity: entity,
      entityId: entityId,
      payloadJson: payloadJson,
      createdAtMillis: createdAtMillis,
      attempts: attempts + 1,
      lastError: error,
    );
  }
}

/// An in-memory first-in-first-out queue of [OutboxEntry] values.
//
// The in-memory queue is the skeleton only. The real outbox must be
// stored on disk (with the local store) so entries survive an app
// restart — a memory-only queue would lose unsynced changes. That
// persistent store is Planned, together with the upload worker.
class SyncOutbox {
  final List<OutboxEntry> _entries = [];

  /// Adds an entry to the end of the queue. Duplicate ids are ignored
  /// so the same change is never uploaded twice.
  void enqueue(OutboxEntry entry) {
    if (_entries.any((e) => e.id == entry.id)) {
      return;
    }
    _entries.add(entry);
  }

  /// The oldest entry that has not been uploaded yet, or null.
  OutboxEntry? get next => _entries.isEmpty ? null : _entries.first;

  /// Number of entries waiting to be uploaded.
  int get pendingCount => _entries.length;

  /// Removes an entry after Supabase confirmed it.
  void removeConfirmed(String id) {
    _entries.removeWhere((e) => e.id == id);
  }

  /// Marks an entry as failed. It stays in the queue for a later retry.
  void markFailed(String id, String error) {
    final index = _entries.indexWhere((e) => e.id == id);
    if (index == -1) {
      return;
    }
    _entries[index] = _entries[index].withFailedAttempt(error);
  }
}
