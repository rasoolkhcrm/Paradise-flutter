/// Storage abstraction for the ledger.
///
/// SOURCE: Locket SMS Engine v0.15.0, `core/storage/local_store.dart`
/// (`LedgerBackend`, `JsonStore`, `CorruptStoreException`) is NOT part
/// of the engine bundle this port was made from, so the abstraction is
/// defined here from how `ledger_store.dart` uses it — same method
/// names, same signatures, same contract — rather than guessed from
/// Locket's implementation.
///
/// The contract, as used by [LedgerStore]:
/// - One key holds one JSON list. `loadList` returns the decoded list
///   of objects (empty when the key was never written); `saveList`
///   writes it and reports whether the write really reached storage.
/// - `loadStringList` / `saveStringList` are the same for lists of
///   plain strings (processed-SMS hashes, sender lists, pending ids).
/// - A save that reports `false` means the data may not have landed:
///   callers treat that as a failed write (the SMS pipeline refuses
///   to mark a message processed when the documents save fails).
/// - A stored row that cannot be decoded is corruption, not an empty
///   row: backends throw [CorruptStoreException] for it instead of
///   returning an empty list that a later save would persist over the
///   damaged data.
///
/// The ledger itself stays pure Dart and only ever talks to
/// [LedgerBackend]. The SharedPreferences-backed adapter
/// ([JsonStore] in `shared_preferences_store.dart`) is the replaceable
/// seam: Paradise's local store replaces it without touching the
/// ledger. [MemoryLedgerBackend] below is the in-memory implementation
/// for unit tests and smoke checks.
library;

/// Thrown when a stored list cannot be decoded, or when a decoded row
/// is structurally invalid (an empty id). Carries the storage key so
/// the caller can report which list is damaged.
class CorruptStoreException implements Exception {
  CorruptStoreException(this.key);

  final String key;

  @override
  String toString() => 'CorruptStoreException: stored list "$key" is corrupt';
}

/// The storage backend the ledger reads and writes through. Backends
/// are injected into [LedgerStore]; the ledger never touches
/// SharedPreferences (or any plugin) directly.
abstract class LedgerBackend {
  /// Loads the JSON list stored under [key], decoded as a list of
  /// objects. Returns `[]` when the key was never written. Throws
  /// [CorruptStoreException] when the stored value cannot be decoded
  /// as such a list.
  Future<List<Map<String, dynamic>>> loadList(String key);

  /// Persists [value] under [key]. Returns whether the write really
  /// reached storage.
  Future<bool> saveList(String key, List<Map<String, dynamic>> value);

  /// Loads the string list stored under [key]. Returns `[]` when the
  /// key was never written. Throws [CorruptStoreException] when the
  /// stored value cannot be decoded as a list of strings.
  Future<List<String>> loadStringList(String key);

  /// Persists [value] under [key]. Returns whether the write really
  /// reached storage.
  Future<bool> saveStringList(String key, List<String> value);
}

/// In-memory [LedgerBackend] for unit tests and smoke checks. Nothing
/// is persisted; a fresh instance starts empty.
class MemoryLedgerBackend implements LedgerBackend {
  final _lists = <String, List<Map<String, dynamic>>>{};
  final _stringLists = <String, List<String>>{};

  @override
  Future<List<Map<String, dynamic>>> loadList(String key) async {
    final stored = _lists[key];
    if (stored == null) {
      return [];
    }
    // Deep copy, so callers cannot mutate stored state by accident.
    return stored.map((row) => Map<String, dynamic>.of(row)).toList();
  }

  @override
  Future<bool> saveList(String key, List<Map<String, dynamic>> value) async {
    _lists[key] = value.map((row) => Map<String, dynamic>.of(row)).toList();
    return true;
  }

  @override
  Future<List<String>> loadStringList(String key) async {
    return List<String>.of(_stringLists[key] ?? const <String>[]);
  }

  @override
  Future<bool> saveStringList(String key, List<String> value) async {
    _stringLists[key] = List<String>.of(value);
    return true;
  }
}
