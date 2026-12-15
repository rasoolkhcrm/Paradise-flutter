// Local data schema versions and migrations (R-027, D-014).
//
// Rule: a newer app version migrates the local data forward and NEVER
// drops tables or deletes stored data on upgrade. Every stored local
// document carries a `schemaVersion` number. On startup the app reads
// the stored version and runs each migration step in order until the
// data is at [currentLocalSchemaVersion]. Data written by a NEWER app
// version than this build understands is refused (not guessed at),
// because opening it with an older build could corrupt it.
//
// This file is pure Dart (no Flutter imports) so it can be unit-tested
// with `dart test` — see test/local_schema_migrations_test.dart.
//
// How to add a migration (for a future version):
// 1. Bump [currentLocalSchemaVersion] by 1.
// 2. Add a `_migrateToN` step below that only adds/renames fields —
//    never removes a field or a table.
// 3. Add a test that feeds old-version data in and expects the new
//    shape out, with every old value still present.

/// The local schema version this build understands and writes.
const int currentLocalSchemaVersion = 2;

/// SharedPreferences key carrying the stored schema version
/// (F-43: actually stored, actually read at startup). A stamp
/// newer than [currentLocalSchemaVersion] means a newer build
/// wrote this data: this build must not overwrite it (the
/// downgrade guard in JsonStore.saveList).
const String localSchemaVersionKey = 'local_schema_version';

/// Startup caller (F-43): migrates the stamp document forward
/// and re-stamps it. Returns false when the stored stamp is
/// from a newer build (downgrade: leave data untouched).
bool stampLocalSchemaVersion(
  int? storedVersion,
  void Function(int version) write,
) {
  final from = storedVersion ?? 0;
  if (from > currentLocalSchemaVersion) return false;
  final migrated = migrateLocalData({'schemaVersion': from});
  write(migrated['schemaVersion'] as int);
  return true;
}

/// Reads the stored schema version from a stored document. Documents
/// written before versioning existed have no version key and count
/// as version 0.
int storedSchemaVersion(Map<String, dynamic> stored) {
  final value = stored['schemaVersion'];
  if (value is int) return value;
  return 0;
}

/// Migrates a stored local document forward to
/// [currentLocalSchemaVersion] and returns the migrated copy (the
/// input is not changed). Throws [StateError] when the stored data
/// comes from a newer app version than this build understands.
Map<String, dynamic> migrateLocalData(Map<String, dynamic> stored) {
  final from = storedSchemaVersion(stored);
  if (from > currentLocalSchemaVersion) {
    throw StateError(
      'Local data is schema version $from, newer than this build '
      '(version $currentLocalSchemaVersion). Refusing to open it.',
    );
  }
  var data = Map<String, dynamic>.from(stored);
  var version = from;
  while (version < currentLocalSchemaVersion) {
    version += 1;
    data = _migrateTo(data, version);
  }
  data['schemaVersion'] = currentLocalSchemaVersion;
  return data;
}

/// One migration step: brings data from version [to - 1] to [to].
/// Steps only add or rename fields; they never delete data.
Map<String, dynamic> _migrateTo(Map<String, dynamic> data, int to) {
  switch (to) {
    case 1:
      // Version 1 is the baseline: documents written before versioning
      // existed only gain the version stamp. Nothing is changed.
      return Map<String, dynamic>.from(data);
    case 2:
      // Version 2 (Phase 5, R-015/R-016): the Phase 5 records
      // (properties, people, deals, obligations, assets, journal,
      // trash, reminders) live in their own SharedPreferences keys
      // and need no change to the old documents. Only the version
      // stamp advances; nothing is removed.
      return Map<String, dynamic>.from(data);
    default:
      throw StateError('No migration step for local schema version $to.');
  }
}
