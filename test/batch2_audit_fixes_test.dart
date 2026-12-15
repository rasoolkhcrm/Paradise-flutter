// Batch 2 audit-fix regression tests (R-357): server reference
// time in the pull merge, share-link default expiry,
// cross-entity link clearing on delete with settlement
// recompute, DeviceAuth key-material error honesty, and the
// legacy photo folder migration.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/storage/photo_migration.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/sync/share_links.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:shared_preferences/shared_preferences.dart';

PropertyFile _file(String id, {List<String> photoPaths = const []}) {
  return PropertyFile(
    id: id,
    code: 'P-$id',
    type: 'apartment',
    purpose: 'sale',
    title: 'File $id',
    photoPaths: photoPaths,
    createdAtMillis: 1000,
    updatedAtMillis: 1000,
  );
}

Deal _deal(String id, {String propertyId = ''}) {
  return Deal(
    id: id,
    propertyId: propertyId,
    propertyCode: propertyId.isEmpty ? '' : 'P-$propertyId',
    kind: 'sell',
    finalPriceRial: 1000000,
    totalCommissionRial: 100000,
    createdAtMillis: 1000,
    updatedAtMillis: 1000,
  );
}

Obligation _obligation(String id, {String dealId = ''}) {
  return Obligation(
    id: id,
    kind: 'installment',
    title: 'Due $id',
    amountRial: 100000,
    paidRial: 40000,
    dueDateMillis: 2000,
    dealId: dealId,
    status: 'partial',
    settlements: [
      SettlementRecord(amountRial: 40000, dateMillis: 1500),
    ],
    createdAtMillis: 1000,
    updatedAtMillis: 1000,
  );
}

class _FailingSecureStore implements SecureKeyStore {
  final values = <String, String>{};
  final deleted = <String>[];

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deleted.add(key);
    if (key.contains('active')) {
      throw StateError('secure storage unavailable');
    }
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('server reference time in the pull merge (R-357)', () {
    test('a newer server stamp wins over a skewed local clock', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      // Local copy stamped by a device clock set far ahead.
      await store.saveProperties([
        _file('prop-1').copyWith(
          title: 'stale local',
          updatedAtMillis: DateTime.utc(2999).millisecondsSinceEpoch,
        ),
      ]);
      final pull = SyncPullService(phase5Store: store);
      final result = await pull.applySnapshot({
        'properties': [
          {
            'id': 'prop-1',
            'code': 'P-prop-1',
            'type': 'apartment',
            'purpose': 'sale',
            'title': 'newer server edit',
            'status': 'available',
            'photo_urls': <String>[],
            'created_at': '2026-12-01T00:00:00.000Z',
            // The device-claimed updated_at is older than the
            // skewed local stamp, but the server stamp is the
            // merge clock now.
            'updated_at': '2026-12-10T00:00:00.000Z',
            'server_updated_at': '2999-06-01T00:00:00.000Z',
          },
        ],
      });
      expect(result.updated, 1);
      final properties = await store.loadProperties();
      expect(properties.single.title, 'newer server edit');
    });

    test('without a server stamp the updated_at merge still works', () {
      final row = <String, dynamic>{
        'id': 'prop-1',
        'code': 'P-1',
        'type': 'apartment',
        'purpose': 'sale',
        'title': 'old server',
        'status': 'available',
        'photo_urls': <String>[],
        'created_at': '2026-12-01T00:00:00.000Z',
        'updated_at': '2026-12-10T00:00:00.000Z',
      };
      expect(
        propertyFromServerRow(row).updatedAtMillis,
        DateTime.utc(2026, 12, 10).millisecondsSinceEpoch,
      );
      row['server_updated_at'] = '2026-12-12T00:00:00.000Z';
      // The stored local clock stays the client updated_at so
      // the payload round-trips and never echoes (audit
      // F-16); the pull merge compares on the server stamp.
      expect(
        propertyFromServerRow(row).updatedAtMillis,
        DateTime.utc(2026, 12, 10).millisecondsSinceEpoch,
      );
    });

    test('fetchAllPages anchors the clock to server_time', () async {
      ClockSkew.resetForTest();
      addTearDown(ClockSkew.resetForTest);
      final serverNow = DateTime.now().toUtc().add(
            const Duration(hours: 2),
          );
      final pull = SyncPullService(
        invoke: (name, body) async => {
          'server_time': serverNow.toIso8601String(),
          for (final table in SyncPullService.pageTables)
            table: {
              'rows': <dynamic>[],
              'has_more': false,
              'next_cursor': null,
            },
        },
      );
      await pull.fetchAllPages();
      expect(
        ClockSkew.offset.inMinutes,
        closeTo(120, 2),
        reason: 'skew measured from the pull server_time',
      );
    });
  });

  group('share-link default expiry (R-357)', () {
    Future<Map<String, dynamic>> createBody({
      int? expiresInDays,
      bool omit = false,
    }) async {
      late Map<String, dynamic> sent;
      final service = ShareLinkService(
        invoke: (name, body) async {
          sent = body;
          return {
            'link': {
              'id': 'l1',
              'property_id': 'p1',
              'token': 'tokentokentokentokentokentoken12',
              'url': 'https://example.test/share',
              'enabled': true,
              'expires_at': body['expires_at'],
              'allow_location': false,
              'photo_paths': <String>[],
              'created_at': '2026-12-15T00:00:00.000Z',
            },
          };
        },
      );
      if (omit) {
        await service.createLink(
          propertyId: 'prop-1',
          allowLocation: false,
          photoRefs: const [],
        );
      } else {
        await service.createLink(
          propertyId: 'prop-1',
          expiresInDays: expiresInDays,
          allowLocation: false,
          photoRefs: const [],
        );
      }
      return sent;
    }

    test('omitted expiry defaults to 7 days', () async {
      final before = DateTime.now().toUtc();
      final body = await createBody(omit: true);
      final expires = DateTime.parse(body['expires_at'] as String);
      expect(
        expires.difference(before).inDays,
        7,
        reason: 'links expire by default, never never-expiring',
      );
    });

    test('explicit null stays never-expiring (owner choice)', () async {
      final body = await createBody(expiresInDays: null);
      expect(body['expires_at'], isNull);
    });

    test('explicit 30 days is honoured', () async {
      final before = DateTime.now().toUtc();
      final body = await createBody(expiresInDays: 30);
      final expires = DateTime.parse(body['expires_at'] as String);
      expect(expires.difference(before).inDays, 30);
    });
  });

  group('cross-entity link clearing on delete (R-357)', () {
    test('deleting a file clears deal references and syncs them', () async {
      final enqueued = <OutboxEntry>[];
      final store = Phase5Store(
        MemoryLedgerBackend(),
        onSyncEnqueue: enqueued.add,
      );
      await store.saveProperties([_file('prop-1')]);
      await store.saveDeals([
        _deal('deal-1', propertyId: 'prop-1'),
        _deal('deal-2', propertyId: 'prop-other'),
      ]);
      final ok = await store.deleteProperty(_file('prop-1'), 'test');
      expect(ok, isTrue);
      final deals = await store.loadDeals();
      final cleared = deals.firstWhere((d) => d.id == 'deal-1');
      expect(cleared.propertyId, isEmpty);
      expect(cleared.propertyCode, isEmpty);
      expect(cleared.updatedAtMillis, greaterThan(1000));
      final untouched = deals.firstWhere((d) => d.id == 'deal-2');
      expect(untouched.propertyId, 'prop-other');
      expect(
        enqueued.any((e) => e.entity == 'deal'),
        isTrue,
        reason: 'the cleared deal syncs to the other device',
      );
    });

    test(
      'deleting a deal clears obligation/journal refs, recomputes',
      () async {
        final enqueued = <OutboxEntry>[];
        final store = Phase5Store(
          MemoryLedgerBackend(),
          onSyncEnqueue: enqueued.add,
        );
        await store.saveDeals([_deal('deal-1')]);
        // Stale cached settlement state: paid says 90000 but the
        // records only prove 40000 — recompute keeps the legacy
        // base (90000) and derives status from it.
        await store.saveObligations([
          _obligation('due-1', dealId: 'deal-1').copyWith(
            paidRial: 90000,
            status: 'pending',
          ),
          _obligation('due-2', dealId: 'deal-other'),
        ]);
        await store.saveJournal([
          JournalEntry.income(
            id: 'j-1',
            dateMillis: 1000,
            description: 'commission',
            amountRial: 5000,
            toAccount: 'cash',
            incomeAccount: 'commission',
            dealId: 'deal-1',
          ),
        ]);
        final ok = await store.deleteDeal(_deal('deal-1'), 'test');
        expect(ok, isTrue);
        final obligations = await store.loadObligations();
        final cleared = obligations.firstWhere((o) => o.id == 'due-1');
        expect(cleared.dealId, isEmpty);
        expect(cleared.paidRial, 90000, reason: 'legacy base preserved');
        expect(cleared.status, 'partial', reason: 'status recomputed');
        expect(
          obligations.firstWhere((o) => o.id == 'due-2').dealId,
          'deal-other',
        );
        final journal = await store.loadJournal();
        expect(journal.single.dealId, isEmpty);
        expect(enqueued.any((e) => e.entity == 'obligation'), isTrue);
        expect(enqueued.any((e) => e.entity == 'journal_entry'), isTrue);
      },
    );

    test('settlement recompute derives paid/status from records', () {
      final drifted = _obligation('due-1').copyWith(
        paidRial: 10000,
        status: 'pending',
      );
      final recomputed = recomputeObligationSettlement(drifted);
      expect(recomputed.paidRial, 40000);
      expect(recomputed.status, 'partial');
      final settled = recomputeObligationSettlement(
        _obligation('due-1').copyWith(
          settlements: [
            SettlementRecord(amountRial: 100000, dateMillis: 1500),
          ],
        ),
      );
      expect(settled.paidRial, 100000);
      expect(settled.status, 'settled');
    });
  });

  group('DeviceAuth.clearAllKeyMaterial honesty (R-357)', () {
    test('a failing delete is aggregated and thrown, rest attempted', () async {
      SharedPreferences.setMockInitialValues({
        syncKeyHexKey: 'aa',
        syncKeyRegisteredKey: true,
      });
      final prefs = await SharedPreferences.getInstance();
      final store = _FailingSecureStore();
      final auth = DeviceAuth(prefs: prefs, secureStore: store);
      await expectLater(
        auth.clearAllKeyMaterial(),
        throwsA(isA<StateError>()),
      );
      // Both secure deletes were attempted despite the failure,
      // and the legacy prefs keys were still removed.
      expect(store.deleted.length, 2);
      expect(prefs.getString(syncKeyHexKey), isNull);
      expect(prefs.getBool(syncKeyRegisteredKey), isNull);
    });
  });

  group('legacy photo folder migration (R-357)', () {
    late Directory root;
    late Directory canonical;
    late Directory legacy;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('paradise-photo-mig');
      canonical = Directory('${root.path}/support/paradise_photos');
      legacy = Directory('${root.path}/documents/paradise_photos');
      await legacy.create(recursive: true);
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    test('moves files, repoints records, removes legacy copies', () async {
      final photo = File('${legacy.path}/a.jpg');
      await photo.writeAsBytes([1, 2, 3]);
      final store = Phase5Store(MemoryLedgerBackend());
      await store.saveProperties([
        _file('prop-1', photoPaths: [photo.path]),
      ]);
      final result = await migrateLegacyPhotos(
        canonical: canonical,
        legacy: legacy,
        store: store,
      );
      expect(result.moved, 1);
      expect(result.recordsUpdated, 1);
      expect(result.failed, 0);
      expect(await photo.exists(), isFalse, reason: 'legacy copy removed');
      final migrated = File('${canonical.path}/a.jpg');
      expect(await migrated.readAsBytes(), [1, 2, 3]);
      final properties = await store.loadProperties();
      expect(properties.single.photoPaths, [migrated.path]);
      // Idempotent: a second run does nothing.
      final again = await migrateLegacyPhotos(
        canonical: canonical,
        legacy: legacy,
        store: store,
      );
      expect(again.moved, 0);
      expect(again.failed, 0);
    });

    test('identical bytes deduplicate, different bytes never overwrite',
        () async {
      await canonical.create(recursive: true);
      await File('${canonical.path}/same.jpg').writeAsBytes([9, 9]);
      await File('${legacy.path}/same.jpg').writeAsBytes([9, 9]);
      await File('${canonical.path}/clash.jpg').writeAsBytes([1]);
      await File('${legacy.path}/clash.jpg').writeAsBytes([2, 2]);
      final store = Phase5Store(MemoryLedgerBackend());
      final result = await migrateLegacyPhotos(
        canonical: canonical,
        legacy: legacy,
        store: store,
      );
      expect(result.deduplicated, 1);
      expect(result.moved, 1);
      expect(
        await File('${canonical.path}/clash.jpg').readAsBytes(),
        [1],
        reason: 'existing canonical file untouched',
      );
      expect(
        await File('${canonical.path}/clash-1.jpg').readAsBytes(),
        [2, 2],
        reason: 'clashing legacy file kept under a new name',
      );
      expect(await legacy.list().length, 0);
    });

    test('missing legacy folder is a no-op', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final result = await migrateLegacyPhotos(
        canonical: canonical,
        legacy: Directory('${root.path}/nope'),
        store: store,
      );
      expect(result.moved, 0);
      expect(result.failed, 0);
    });
  });
}
