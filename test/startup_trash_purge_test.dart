// Startup trash-purge tests (old R-047).
//
// The 30-day trash purge used to run only when the owner opened
// the trash page, so expired trash lingered forever when the page
// was never opened. main() now purges at every launch through
// [purgeExpiredTrashAtStartup], best-effort: a failing purge
// returns 0 instead of blocking startup.
//
// These tests call that same function with an in-memory store, so
// no real storage or app launch is involved.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/main.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';

/// A backend whose reads always fail, like corrupt storage.
class _ThrowingBackend implements LedgerBackend {
  @override
  Future<List<Map<String, dynamic>>> loadList(String key) async {
    throw CorruptStoreException(key);
  }

  @override
  Future<bool> saveList(String key, List<Map<String, dynamic>> value) async {
    return false;
  }

  @override
  Future<List<String>> loadStringList(String key) async {
    throw CorruptStoreException(key);
  }

  @override
  Future<bool> saveStringList(String key, List<String> value) async {
    return false;
  }
}

void main() {
  group('purgeExpiredTrashAtStartup (R-047)', () {
    test('purges expired trash and keeps fresh trash', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final now = DateTime.now().millisecondsSinceEpoch;
      const day = 24 * 60 * 60 * 1000;
      await store.saveTrash([
        TrashRecord(
          id: 'old',
          kind: 'property',
          entityId: 'p1',
          data: const {},
          deletedAtMillis: now - 40 * day,
        ),
        TrashRecord(
          id: 'fresh',
          kind: 'property',
          entityId: 'p2',
          data: const {},
          deletedAtMillis: now - 2 * day,
        ),
      ]);

      expect(await purgeExpiredTrashAtStartup(store), 1);

      final remaining = await store.loadTrash();
      expect(remaining.map((t) => t.id), ['fresh']);
    });

    test('a failing purge returns 0 instead of throwing', () async {
      final store = Phase5Store(_ThrowingBackend());
      expect(await purgeExpiredTrashAtStartup(store), 0);
    });
  });
}
