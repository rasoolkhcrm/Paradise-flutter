// Phase 6 tests: sync enqueue + pull round-trip, photo upload
// queueing offline, share-link visibility rules, due alerts
// (R-017, D-029, D-030, D-031, D-032; old R-040, R-046, R-104).
import 'dart:convert';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/share_links.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:test/test.dart';

const String _testUuid = '11111111-2222-5333-8444-555555555555';

PropertyFile _property({String id = 'prop-1', int updated = 1000}) {
  return PropertyFile(
    id: id,
    code: '123456',
    type: 'apartment',
    purpose: 'sale',
    title: 'Test flat',
    totalPriceRial: 100000000,
    ownerName: 'Owner Name',
    ownerPhone: '09120000000',
    address: 'Secret street 1',
    latitude: 38.1,
    longitude: 48.2,
    createdAtMillis: 500,
    updatedAtMillis: updated,
  );
}

Deal _deal({String id = 'deal-1', String propertyId = 'prop-1'}) {
  return Deal(
    id: id,
    propertyId: propertyId,
    propertyCode: '123456',
    kind: 'sell',
    finalPriceRial: 1000000000,
    totalCommissionRial: 10000000,
    createdAtMillis: 500,
    updatedAtMillis: 1000,
  );
}

Obligation _obligation({
  String id = 'obl-1',
  String kind = 'cheque',
  int due = 0,
  int paid = 0,
  String status = 'pending',
}) {
  return Obligation(
    id: id,
    kind: kind,
    title: 'Cheque 1',
    amountRial: 5000000,
    paidRial: paid,
    dueDateMillis: due,
    status: status,
    createdAtMillis: 500,
    updatedAtMillis: 1000,
  );
}

void main() {
  group('sync uuid mapping (D-029)', () {
    test('a uuid maps to itself, so a pulled row re-enqueues to the same row',
        () {
      expect(syncUuidForLocalId(_testUuid), _testUuid);
    });

    test('a local id maps to one stable uuid', () {
      final first = syncUuidForLocalId('prop-123-456');
      expect(first, syncUuidForLocalId('prop-123-456'));
      expect(syncUuidPattern.hasMatch(first), isTrue);
      expect(syncUuidForLocalId('prop-other'), isNot(first));
    });
  });

  group('Phase 5 sync enqueue through the store hook (R-017)', () {
    late List<OutboxEntry> captured;
    late Phase5Store store;

    setUp(() {
      captured = [];
      store = Phase5Store(
        MemoryLedgerBackend(),
        onSyncEnqueue: captured.add,
      );
    });

    test('upserting a property enqueues one property entry', () async {
      await store.upsertProperty(_property());
      expect(captured, hasLength(1));
      final entry = captured.single;
      expect(entry.entity, 'property');
      expect(entry.entityId, syncUuidForLocalId('prop-1'));
      final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
      expect(payload['code'], '123456');
      expect(payload['total_price_rial'], 100000000);
    });

    test('upserting every kind enqueues its own entity', () async {
      await store.upsertDeal(_deal());
      await store.upsertObligation(_obligation());
      await store.upsertAsset(
        PersonalAsset(id: 'ast-1', kind: 'gold', name: 'Gold', amount: 2),
      );
      final entry = JournalEntry.income(
        id: 'j-1',
        dateMillis: 1000,
        description: 'Commission',
        amountRial: 1000,
        toAccount: 'bank',
      );
      await store.addJournalEntry(entry);
      expect(
        captured.map((e) => e.entity).toList(),
        ['deal', 'obligation', 'personal_asset', 'journal_entry'],
      );
    });

    test('an unbalanced journal entry enqueues nothing', () async {
      final entry = JournalEntry(
        id: 'j-bad',
        dateMillis: 1000,
        description: 'Bad',
        kind: 'expense',
        lines: [JournalLine(account: 'x', debitRial: 100)],
      );
      expect(await store.addJournalEntry(entry), isFalse);
      expect(captured, isEmpty);
    });

    test('deleting a property enqueues the trash row and the server delete',
        () async {
      await store.upsertProperty(_property());
      captured.clear();
      await store.deleteProperty(_property(), 'no longer needed');
      expect(
        captured.map((e) => e.entity).toList(),
        ['trash_record', 'delete'],
      );
      final trashPayload =
          jsonDecode(captured[0].payloadJson) as Map<String, dynamic>;
      expect(trashPayload['kind'], 'property');
      expect(trashPayload['entity_id'], 'prop-1');
      final deletePayload =
          jsonDecode(captured[1].payloadJson) as Map<String, dynamic>;
      expect(deletePayload['table'], 'properties');
      expect(deletePayload['id'], syncUuidForLocalId('prop-1'));
      expect(
        captured[1].entityId,
        syncUuidForLocalId('prop-1'),
      );
    });

    test('a delete entry refuses a non-Phase-5 table', () {
      expect(
        () => deleteSyncEntry('bank_accounts', 'x'),
        throwsArgumentError,
      );
      expect(
        () => deleteSyncEntry('transactions', 'x'),
        throwsArgumentError,
      );
    });

    test(
        'restoring trash re-enqueues the record and deletes the server trash row',
        () async {
      await store.upsertProperty(_property());
      await store.deleteProperty(_property(), 'mistake');
      captured.clear();
      final trash = await store.loadTrash();
      expect(await store.restoreTrash(trash.single.id), isTrue);
      expect(
        captured.map((e) => e.entity).toList(),
        ['property', 'delete'],
      );
      final deletePayload =
          jsonDecode(captured[1].payloadJson) as Map<String, dynamic>;
      expect(deletePayload['table'], 'phase5_trash');
    });

    test('purging expired trash enqueues a delete for each purged row',
        () async {
      await store.upsertProperty(_property());
      await store.deleteProperty(_property(), 'old');
      captured.clear();
      final purged = await store.purgeExpired(
        nowMillis:
            DateTime.now().millisecondsSinceEpoch + 31 * 24 * 60 * 60 * 1000,
      );
      expect(purged, 1);
      expect(captured, hasLength(1));
      expect(captured.single.entity, 'delete');
      final payload =
          jsonDecode(captured.single.payloadJson) as Map<String, dynamic>;
      expect(payload['table'], 'phase5_trash');
    });

    test('a throwing hook never loses the local write', () async {
      final throwing = Phase5Store(
        MemoryLedgerBackend(),
        onSyncEnqueue: (_) => throw Exception('sync broken'),
      );
      expect(await throwing.upsertProperty(_property()), isTrue);
      expect(await throwing.loadProperties(), hasLength(1));
    });
  });

  group('sync pull round-trip (R-017, D-029)', () {
    test('local record -> payload -> server row -> other device state',
        () async {
      // Device A: a property is created and its payload is what
      // sync-ingest stores on the server.
      final serverRow =
          propertyPayload(_property())['payload'] as Map<String, dynamic>;
      // Device B: a fresh store pulls the snapshot.
      final backendB = MemoryLedgerBackend();
      final storeB = Phase5Store(backendB);
      final pull = SyncPullService(phase5Store: storeB);
      final result = await pull.applySnapshot({
        'properties': [serverRow],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [],
      });
      expect(result.inserted, 1);
      final pulled = await storeB.loadProperties();
      expect(pulled, hasLength(1));
      expect(pulled.single.title, 'Test flat');
      expect(pulled.single.totalPriceRial, 100000000);
      // The pulled row keeps the server uuid as its local id, so
      // re-enqueueing it maps back to the same server row.
      expect(pulled.single.id, serverRow['id']);
      final requeued = propertySyncEntry(pulled.single);
      expect(requeued.entityId, serverRow['id']);
    });

    test('a newer server row wins, an older server row is skipped', () async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      await store.upsertProperty(_property(updated: 2000));
      final pull = SyncPullService(phase5Store: store);
      final older = propertyPayload(_property(updated: 1000))['payload']
          as Map<String, dynamic>;
      final resultOld = await pull.applySnapshot({
        'properties': [older],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [],
      });
      expect(resultOld.skipped, 1);
      expect((await store.loadProperties()).single.updatedAtMillis, 2000);
      final newer = propertyPayload(_property(updated: 3000))['payload']
          as Map<String, dynamic>;
      final resultNew = await pull.applySnapshot({
        'properties': [newer],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [],
      });
      expect(resultNew.updated, 1);
      expect((await store.loadProperties()).single.updatedAtMillis, 3000);
    });

    test('a pending outbox entry blocks the pull from overwriting the record',
        () async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      await store.upsertProperty(_property(updated: 2000));
      final outbox = SyncOutbox();
      outbox.upsert(propertySyncEntry(_property(updated: 2000)));
      final pull = SyncPullService(phase5Store: store, outbox: outbox);
      final newer = propertyPayload(_property(updated: 3000))['payload']
          as Map<String, dynamic>;
      final result = await pull.applySnapshot({
        'properties': [newer],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [],
      });
      expect(result.skipped, 1);
      expect((await store.loadProperties()).single.updatedAtMillis, 2000);
    });

    test('a server trash row deletes the local record on the other device',
        () async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      await store.upsertProperty(_property(updated: 1000));
      final trashRow = trashRecordPayload(
        TrashRecord(
          id: 'trash-1',
          kind: 'property',
          entityId: 'prop-1',
          data: _property().toJson(),
          deletedAtMillis: 2000,
          reason: 'deleted elsewhere',
        ),
      )['payload'] as Map<String, dynamic>;
      final pull = SyncPullService(phase5Store: store);
      final result = await pull.applySnapshot({
        'properties': [],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [trashRow],
      });
      expect(result.deleted, 1);
      expect(await store.loadProperties(), isEmpty);
      expect((await store.loadTrash()).single.reason, 'deleted elsewhere');
    });

    test('bank accounts and transactions pull into the ledger', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      final accountId = syncUuidForLocalId('acc-1');
      const docId = 'doc-abc';
      final pull = SyncPullService(ledgerStore: ledger);
      final result = await pull.applySnapshot({
        'bank_accounts': [
          {
            'id': accountId,
            'bank_name': 'Tejarat',
            'account_number_last4': '1234',
            'balance_rial': 5000000,
          },
        ],
        'transactions': [
          {
            'id': syncUuidForLocalId(docId),
            'bank_account_id': accountId,
            'amount_rial': 5000000,
            'balance_rial': 5000000,
            'direction': 'in',
            'sms_hash': docId,
            'occurred_at': '2026-12-10T00:00:00.000Z',
          },
        ],
        'properties': [],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [],
      });
      expect(result.inserted, 2);
      final accounts = await ledger.loadAccounts();
      expect(accounts.single.bankName, 'Tejarat');
      expect(accounts.single.balanceRial, 5000000);
      final documents = await ledger.loadDocuments();
      expect(documents.single.id, docId);
      expect(documents.single.amountRial, 5000000);
      // A second identical pull adds nothing.
      final again = await pull.applySnapshot({
        'bank_accounts': [
          {
            'id': accountId,
            'bank_name': 'Tejarat',
            'account_number_last4': '1234',
            'balance_rial': 5000000,
          },
        ],
        'transactions': [
          {
            'id': syncUuidForLocalId(docId),
            'bank_account_id': accountId,
            'amount_rial': 5000000,
            'balance_rial': 5000000,
            'direction': 'in',
            'sms_hash': docId,
            'occurred_at': '2026-12-10T00:00:00.000Z',
          },
        ],
        'properties': [],
        'people': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'phase5_trash': [],
      });
      expect(again.inserted, 0);
      expect((await ledger.loadDocuments()).length, 1);
    });
  });

  group('photo upload queueing offline (old R-040, D-030)', () {
    test('enqueue dedups and survives the queue until the drain succeeds',
        () async {
      final queue = PhotoUploadQueue();
      queue.enqueue('prop-1', '/photos/a.jpg');
      queue.enqueue('prop-1', '/photos/a.jpg');
      queue.enqueue('prop-1', '/photos/b.jpg');
      expect(queue.pendingCount, 2);

      final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];
      var invoked = 0;
      final service = PhotoService(
        invoke: (name, body) async {
          invoked++;
          expect(name, 'photo-upload');
          expect(
            body['property_id'],
            syncUuidForLocalId('prop-1'),
          );
          return {
            'ref':
                'property-photos/${syncUuidForLocalId('prop-1')}/file-$invoked.jpg',
          };
        },
        readBytes: (_) async => jpeg,
      );
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      await store.upsertProperty(
        _property().copyWith(photoPaths: ['/photos/a.jpg', '/photos/b.jpg']),
      );
      final result = await service.drainQueue(queue: queue, store: store);
      expect(result.uploaded, 2);
      expect(result.failed, 0);
      expect(queue.pendingCount, 0);
      expect(invoked, 2);
      final file = (await store.loadProperties()).single;
      expect(file.photoUrls.length, 2);
      expect(
        file.photoUrls.every(PhotoService.isStorageReference),
        isTrue,
      );
    });

    test('a failed upload stays queued for a later retry', () async {
      final queue = PhotoUploadQueue();
      queue.enqueue('prop-1', '/photos/a.jpg');
      final service = PhotoService(
        invoke: (_, __) async => throw Exception('offline'),
        readBytes: (_) async => [0xFF, 0xD8, 0xFF],
      );
      final store = Phase5Store(MemoryLedgerBackend());
      // The property exists (a deleted property's entry is
      // terminal now, F-30 — this test is about upload
      // failure while the property lives).
      await store.saveProperties([
        PropertyFile(
          id: 'prop-1',
          code: '1',
          type: 'land',
          purpose: 'sale',
          title: 't',
          photoPaths: const ['/photos/a.jpg'],
        ),
      ]);
      final result = await service.drainQueue(queue: queue, store: store);
      expect(result.uploaded, 0);
      expect(result.failed, 1);
      expect(queue.pendingCount, 1);
    });

    test('a non-image is refused before any upload is attempted', () async {
      var invoked = 0;
      final service = PhotoService(
        invoke: (_, __) async {
          invoked++;
          return {'ref': 'x'};
        },
        readBytes: (_) async => [1, 2, 3, 4],
      );
      expect(
        () => service.uploadPhoto(
          propertyId: 'prop-1',
          localPath: '/photos/a.bin',
        ),
        throwsException,
      );
      expect(invoked, 0);
    });

    test('signed URLs are cached in memory for the session', () async {
      var invoked = 0;
      final service = PhotoService(
        invoke: (name, _) async {
          invoked++;
          return {'url': 'https://example.invalid/signed-1'};
        },
      );
      const ref = 'property-photos/abc/file.jpg';
      expect(await service.signedUrl(ref), 'https://example.invalid/signed-1');
      expect(await service.signedUrl(ref), 'https://example.invalid/signed-1');
      expect(invoked, 1);
    });
  });

  group('share-link visibility rules (old R-046, D-031)', () {
    test(
        'the public payload never contains owner, code, address or coordinates',
        () {
      final payload = publicSharePayload(
        _property(),
        photoRefs: ['property-photos/x/y.jpg'],
        allowLocation: false,
      );
      expect(payload.containsKey('ownerName'), isFalse);
      expect(payload.containsKey('ownerPhone'), isFalse);
      expect(payload.containsKey('code'), isFalse);
      expect(payload.containsKey('address'), isFalse);
      expect(payload.containsKey('latitude'), isFalse);
      expect(payload.containsKey('longitude'), isFalse);
      expect(payload.containsKey('status'), isFalse);
      expect(payload['title'], 'Test flat');
      expect(payload['totalPriceRial'], 100000000);
      expect(payload['photoRefs'], ['property-photos/x/y.jpg']);
    });

    test('coordinates appear only when the manager allows the location', () {
      final allowed = publicSharePayload(
        _property(),
        photoRefs: [],
        allowLocation: true,
      );
      expect(allowed['latitude'], 38.1);
      expect(allowed['longitude'], 48.2);
      final denied = publicSharePayload(
        _property(),
        photoRefs: [],
        allowLocation: false,
      );
      expect(denied.containsKey('latitude'), isFalse);
    });

    test('the public URL is the share page with a fragment token', () {
      // Audit Low, batch 11: token in the fragment, never the
      // query (logs/history). Old ?token= links still open.
      final url = ShareLinkService.publicUrlForToken('abcdef123456');
      expect(
        url,
        'https://rasoolkhcrm.github.io/Paradise-flutter/share/#token=abcdef123456',
      );
      expect(
        ShareLinkService.fragmentUrl(
          'https://rasoolkhcrm.github.io/Paradise-flutter/share/?token=abcdef123456',
          'abcdef123456',
        ),
        url,
      );
    });

    test('a link is usable only while enabled and unexpired', () {
      final now = DateTime.now();
      ShareLink link({bool enabled = true, DateTime? expires}) {
        return ShareLink(
          id: 'l1',
          propertyId: 'p',
          token: 't',
          url: 'u',
          enabled: enabled,
          expiresAt: expires,
          allowLocation: false,
          photoRefs: const [],
          createdAtMillis: 0,
        );
      }

      expect(link().isUsable, isTrue);
      expect(link(enabled: false).isUsable, isFalse);
      expect(
        link(expires: now.add(const Duration(days: 1))).isUsable,
        isTrue,
      );
      expect(
        link(expires: now.subtract(const Duration(days: 1))).isUsable,
        isFalse,
      );
    });

    test('create/list/revoke call the share-links function', () async {
      final calls = <String>[];
      final service = ShareLinkService(
        invoke: (name, body) async {
          calls.add(body['action'] as String);
          if (body['action'] == 'create') {
            return {
              'link': {
                'id': 'l1',
                'property_id': syncUuidForLocalId('prop-1'),
                'token': 'tokentokentokentokentokentoken12',
                'url': ShareLinkService.publicUrlForToken(
                  'tokentokentokentokentokentoken12',
                ),
                'enabled': true,
                'expires_at': null,
                'allow_location': false,
                'photo_paths': [],
                'created_at': '2026-12-10T00:00:00.000Z',
              },
            };
          }
          if (body['action'] == 'list') {
            return {'links': []};
          }
          return {'ok': true};
        },
      );
      final link = await service.createLink(
        propertyId: 'prop-1',
        allowLocation: false,
        photoRefs: [],
      );
      expect(link.token, 'tokentokentokentokentokentoken12');
      expect(link.url.contains('#token='), isTrue);
      expect(await service.listLinks('prop-1'), isEmpty);
      await service.revokeLink(link.token);
      expect(calls, ['create', 'list', 'revoke']);
    });
  });

  group('due-date bell notifications (old R-104, D-032)', () {
    const day = 24 * 60 * 60 * 1000;
    const now = 1796000000000;

    test('cheques alert at 3 days, others at 7 days, overdue always', () {
      expect(dueAlertDue(_obligation(due: now + 3 * day), now), isTrue);
      expect(dueAlertDue(_obligation(due: now + 4 * day), now), isFalse);
      expect(
        dueAlertDue(
          _obligation(kind: 'installment', due: now + 7 * day),
          now,
        ),
        isTrue,
      );
      expect(
        dueAlertDue(
          _obligation(kind: 'installment', due: now + 8 * day),
          now,
        ),
        isFalse,
      );
      expect(dueAlertDue(_obligation(due: now - day), now), isTrue);
    });

    test('settled dues never alert', () {
      expect(
        dueAlertDue(
          _obligation(due: now - day, paid: 5000000, status: 'settled'),
          now,
        ),
        isFalse,
      );
    });

    test('candidates come soonest first', () {
      final candidates = dueAlertCandidates([
        _obligation(id: 'a', kind: 'installment', due: now + 5 * day),
        _obligation(id: 'b', due: now + 1 * day),
        _obligation(id: 'c', kind: 'installment', due: now + 9 * day),
      ], now);
      expect(candidates.map((o) => o.id).toList(), ['b', 'a']);
    });

    test('each due notifies at most once per day', () async {
      final sent = <Map<String, String>>[];
      final notifications = ParadiseNotifications(
        sender: (
            {required title, required body, required kind, itemKey}) async {
          sent.add({'title': title, 'body': body, 'kind': kind});
        },
      );
      final service = DueAlertService(notifications: notifications);
      final dues = [_obligation(due: now + 2 * day)];
      expect(await service.checkAndNotify(dues, nowMillis: now), 1);
      expect(sent, hasLength(1));
      expect(sent.single['kind'], 'due');
      // No amount may ever appear in the notification body.
      expect(sent.single['body']!.contains('5'), isFalse);
      expect(sent.single['body']!.contains('5000000'), isFalse);
      // A second check the same day notifies nothing.
      expect(await service.checkAndNotify(dues, nowMillis: now), 0);
      expect(sent, hasLength(1));
      // The next day it notifies again.
      expect(
        await service.checkAndNotify(dues, nowMillis: now + day),
        1,
      );
      expect(sent, hasLength(2));
    });
  });
}
