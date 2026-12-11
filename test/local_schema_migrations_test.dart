// Local schema migration tests (R-027, D-014).
//
// Pure-Dart tests (package:test): the migration module imports no
// Flutter code, so these run with the Dart SDK alone (`dart test`).

import 'package:paradise/storage/local_schema.dart';
import 'package:test/test.dart';

void main() {
  group('storedSchemaVersion', () {
    test('documents without a version key count as version 0', () {
      expect(storedSchemaVersion({'balance_rial': 1000}), 0);
    });

    test('reads the stored version key', () {
      expect(storedSchemaVersion({'schemaVersion': 1}), 1);
    });
  });

  group('migrateLocalData', () {
    test('unversioned data gains the current version and keeps every value',
        () {
      final migrated = migrateLocalData({
        'balance_rial': 20221016250,
        'bank_name': 'Mellat',
      });
      expect(migrated['schemaVersion'], currentLocalSchemaVersion);
      expect(migrated['balance_rial'], 20221016250);
      expect(migrated['bank_name'], 'Mellat');
    });

    test('data already at the current version is unchanged', () {
      final migrated = migrateLocalData({
        'schemaVersion': currentLocalSchemaVersion,
        'balance_rial': 500,
      });
      expect(migrated['schemaVersion'], currentLocalSchemaVersion);
      expect(migrated['balance_rial'], 500);
    });

    test('data from a newer app version is refused, never guessed at', () {
      expect(
        () =>
            migrateLocalData({'schemaVersion': currentLocalSchemaVersion + 1}),
        throwsStateError,
      );
    });

    test('migration does not change the input map', () {
      final input = {'balance_rial': 700};
      migrateLocalData(input);
      expect(input.containsKey('schemaVersion'), isFalse);
    });
  });
}
