// Batch 5 regression tests (deep-audit F-11..F-13, F-15..F-18):
// edit-in-flight confirmation, delete/restore ordering,
// watermark failure isolation, corrupt recovery once, pull
// echo suppression, rename/clear propagation, clue cross-match.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:shared_preferences/shared_preferences.dart';

OutboxEntry _entry(String payload, {String id = 'e1'}) => OutboxEntry(
      id: id,
      entity: 'property',
      entityId: '11111111-1111-4111-8111-111111111111',
      payloadJson: payload,
      createdAtMillis: 1000,
    );

PropertyFile _property({String id = 'prop-1', int updated = 1000}) {
  return PropertyFile(
    id: id,
    code: '123456',
    type: 'apartment',
    purpose: 'sale',
    title: 'Flat',
    createdAtMillis: 500,
    updatedAtMillis: updated,
  );
}

BankAccount _account({
  String id = 'acc-1',
  int balance = 1000000,
  int updated = 1000,
  String holder = 'Holder',
  String expiry = '12/28',
  int? threshold = 5000,
  String clue = '1234567890',
  String card = '',
  String accountNumber = '1234567890',
  int balanceClock = 0,
}) {
  return BankAccount(
    id: id,
    bankName: 'Refah',
    cardNumber: card,
    accountNumber: accountNumber,
    iban: '',
    balanceRial: balance,
    holderName: holder,
    expiry: expiry,
    accountClue: clue,
    createdAtMillis: 500,
    updatedAtMillis: updated,
    lowBalanceThresholdRial: threshold,
    balanceUpdatedAtMillis: balanceClock,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F-11 edit during upload', () {
    setUp(() {
      SupabaseService.resetDiagnosticsForTest();
      SupabaseService.instance.markInitializedForTest();
    });
    tearDown(SupabaseService.resetDiagnosticsForTest);

    test('confirmation removes only the exact payload sent', () async {
      final outbox = SyncOutbox();
      outbox.upsert(_entry('{"v":1}'));
      final sentPayloads = <String>[];
      await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          sentPayloads.add(entries.single.payloadJson);
          if (sentPayloads.length == 1) {
            // Edit lands while the first payload is in flight.
            outbox.upsert(_entry('{"v":2}'));
          }
          return {'applied': entries.length, 'skipped': 0};
        },
      );
      // Both payloads uploaded; nothing lost, queue drained.
      expect(sentPayloads, ['{"v":1}', '{"v":2}']);
      expect(outbox.pendingCount, 0);
    });

    test('failure does not burn attempts on the newer edit', () async {
      final outbox = SyncOutbox();
      outbox.upsert(_entry('{"v":1}'));
      await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          outbox.upsert(_entry('{"v":2}'));
          throw const SyncIngestException('down', status: 500);
        },
      );
      final kept = outbox.entries.single;
      expect(kept.payloadJson, '{"v":2}');
      expect(kept.attempts, 0);
      expect(kept.quarantinedUntilMillis, 0);
    });
  });

  group('F-12 delete/restore ordering', () {
    test('restore cancels queued entity delete and trash upsert', () async {
      final outbox = SyncOutbox();
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend, onSyncEnqueue: outbox.upsert);
      await store.upsertProperty(_property());
      outbox.clear();
      await store.deleteProperty(_property(), 'test');
      expect(
        outbox.entries.map((e) => e.entity),
        containsAll(['trash_record', 'delete']),
      );
      final trash = (await store.loadTrash()).single;
      await store.restoreTrash(trash.id);
      // No entity delete remains; the restore upsert and the
      // trash-row delete are what upload.
      final deletes = outbox.entries.where((e) => e.entity == 'delete');
      expect(deletes, hasLength(1));
      expect(
        jsonDecode(deletes.single.payloadJson)['table'],
        'phase5_trash',
      );
      expect(
        outbox.entries.any((e) => e.entity == 'property'),
        isTrue,
      );
      expect(outbox.entries.any((e) => e.entity == 'trash_record'), isFalse);
    });

    test('re-delete after restore cancels the restore upsert', () async {
      final outbox = SyncOutbox();
      outbox.upsert(propertySyncEntry(_property()));
      outbox.upsert(deleteSyncEntry('properties', 'prop-1'));
      expect(outbox.entries.map((e) => e.entity), ['delete']);
    });

    test('quarantined delete is cancelled by restore', () async {
      final outbox = SyncOutbox();
      final delete = deleteSyncEntry('properties', 'prop-1');
      outbox.enqueue(OutboxEntry(
        id: delete.id,
        entity: delete.entity,
        entityId: delete.entityId,
        payloadJson: delete.payloadJson,
        createdAtMillis: 0,
        attempts: 9,
        quarantinedUntilMillis:
            DateTime.now().millisecondsSinceEpoch + 100000000,
      ));
      outbox.upsert(propertySyncEntry(_property()));
      expect(outbox.entries.map((e) => e.entity), ['property']);
    });

    test('journal restore enqueues and deal-link clear propagates', () async {
      final outbox = SyncOutbox();
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend, onSyncEnqueue: outbox.upsert);
      final entry = JournalEntry.income(
        id: 'j-1',
        dateMillis: 1000,
        description: 'commission',
        amountRial: 100000,
        toAccount: 'bank',
        dealId: 'deal-1',
      );
      await store.addJournalEntry(entry);
      await store.deleteJournalEntry(entry, 'test');
      outbox.clear();
      final trash = (await store.loadTrash()).single;
      await store.restoreTrash(trash.id);
      expect(
        outbox.entries.any((e) => e.entity == 'journal_entry'),
        isTrue,
      );

      // Pull: a server journal row with the deal link cleared
      // and a newer clock replaces the local linked copy.
      final pull = SyncPullService(phase5Store: store, outbox: SyncOutbox());
      await pull.applySnapshot({
        'journal_entries': [
          {
            'id': syncUuidForLocalId('j-1'),
            'date': '1970-01-01T00:00:01.000Z',
            'description': 'commission',
            'kind': 'income',
            'lines': entry.lines.map((l) => l.toJson()).toList(),
            'deal_id': null,
            'created_at': '1970-01-01T00:00:01.000Z',
            'updated_at': DateTime.now().toUtc().toIso8601String(),
            'server_updated_at': DateTime.now().toUtc().toIso8601String(),
          },
        ],
      });
      expect((await store.loadJournal()).single.dealId, '');
    });
  });

  group('F-13/F-16 parity, watermarks, recovery, echo', () {
    test('negative balance and zero opening sync legitimately', () {
      final payload = bankAccountSyncPayload(_account(balance: -5000));
      expect(payload['balance_rial'], -5000);
      final opening = LedgerDocument(
        id: 'doc-open-acc-1',
        accountId: 'acc-1',
        kind: 'opening',
        amountRial: 0,
        description: 'Opening',
        createdAtMillis: 1000,
      );
      final txPayload = transactionOutboxEntry(opening);
      expect(jsonDecode(txPayload.payloadJson)['kind'], 'opening');
    });

    test('one bad record does not block others; retry next run', () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      // Empty bank name: payload builder throws for this record.
      await ledger.saveAccounts([
        _account(id: 'acc-bad').copyWith(bankName: ''),
        _account(id: 'acc-good', clue: '9999999999'),
      ]);
      final outbox = SyncOutbox();
      // Coordinator reads JsonStore (SharedPreferences), so seed
      // it through the same keys the ledger uses.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        LedgerStore.accountsKey,
        jsonEncode([
          _account(id: 'acc-bad').copyWith(bankName: '').toJson(),
          _account(id: 'acc-good', clue: '9999999999').toJson(),
        ]),
      );
      final coordinator = SyncCoordinator(
        outbox: outbox,
        uploadOutbox: () async => 0,
        pull: SyncPullService(
          invoke: (name, body) async => <String, dynamic>{},
        ),
        phase5Store: Phase5Store(MemoryLedgerBackend()),
        photoQueue: PhotoUploadQueue(),
      );
      await coordinator.syncNow();
      expect(
        outbox.entries.any((e) => e.entity == 'bank_account'),
        isTrue,
      );
      // Watermark did not advance past the failed record.
      expect(prefs.getInt(SyncCoordinator.parityWatermarkKey), isNull);
    });

    test('corrupt row flags recovery; recovery resets after rebuild', () async {
      SharedPreferences.setMockInitialValues({
        PersistentOutbox.storageKey: jsonEncode({
          'version': 1,
          'entries': [
            {'bogus': true},
          ],
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final outbox = PersistentOutbox(prefs: prefs);
      expect(outbox.recoveredFromCorruption, isTrue);
      final coordinator = SyncCoordinator(
        outbox: outbox,
        uploadOutbox: () async => 0,
        pull: SyncPullService(
          invoke: (name, body) async => <String, dynamic>{},
        ),
        phase5Store: Phase5Store(MemoryLedgerBackend()),
        photoQueue: PhotoUploadQueue(),
      );
      await coordinator.syncNow();
      expect(outbox.recoveredFromCorruption, isFalse);
    });

    test('photo queue corruption flags rebuild', () async {
      SharedPreferences.setMockInitialValues({
        PhotoUploadQueue.storageKey: 'not json',
      });
      final prefs = await SharedPreferences.getInstance();
      final queue = PhotoUploadQueue(prefs: prefs);
      expect(queue.recoveredFromCorruption, isTrue);
    });

    test('pulled record does not echo into parity enqueue', () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryLedgerBackend();
      final phase5 = Phase5Store(backend);
      final outbox = SyncOutbox();
      final pull = SyncPullService(phase5Store: phase5, outbox: outbox);
      final property = _property(updated: 2000);
      final payload = jsonDecode(propertySyncEntry(property).payloadJson)
          as Map<String, dynamic>;
      await pull.applySnapshot({
        'properties': [
          {
            ...payload,
            'server_updated_at': '2026-12-15T00:00:00.000Z',
          },
        ],
      });
      final local = (await phase5.loadProperties()).single;
      final entry = propertySyncEntry(local);
      expect(outbox.isConfirmedPayload(entry), isTrue);
    });
  });

  group('F-15 merge-on-save', () {
    test('phase5 save preserves concurrent addition, delete removes', () async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      await store.upsertProperty(_property(id: 'prop-a'));
      // A concurrent writer adds prop-b behind this pass.
      final stale = await store.loadProperties();
      await store.upsertProperty(_property(id: 'prop-b'));
      await store.saveProperties(stale, mergeConcurrent: true);
      expect(
        (await store.loadProperties()).map((p) => p.id),
        containsAll(['prop-a', 'prop-b']),
      );
      await store.deleteProperty(_property(id: 'prop-a'), 'test');
      expect(
        (await store.loadProperties()).map((p) => p.id),
        ['prop-b'],
      );
    });

    test('photo drain registers on fresh property, keeps queue on failure',
        () async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      await store.upsertProperty(_property());
      final queue = PhotoUploadQueue();
      await queue.enqueue('prop-1', '/tmp/photo.jpg');
      await queue.recordUploaded(
          queue.pending.single, 'property-photos/x/y.jpg');
      // Concurrent edit after queueing.
      await store.upsertProperty(
        _property(updated: 9999).copyWith(title: 'Edited title'),
      );
      final service = PhotoService(
        invoke: (name, body) async => <String, dynamic>{},
        readBytes: (path) async => [0xFF, 0xD8, 0xFF],
      );
      final result = await service.drainQueue(queue: queue, store: store);
      expect(result.uploaded, 1);
      final file = (await store.loadProperties()).single;
      expect(file.title, 'Edited title');
      expect(file.photoUrls, contains('property-photos/x/y.jpg'));
      expect(queue.pendingCount, 0);
    });
  });

  group('F-17 account pull merge', () {
    Map<String, dynamic> serverRow({
      String bankName = 'Refah Renamed',
      String holder = '',
      String expiry = '',
      int? threshold,
      String card = '',
      int balance = 2000000,
      int detailsMillis = 5000,
      int balanceMillis = 6000,
      bool withDetailsClock = true,
    }) {
      String iso(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true)
          .toIso8601String();
      return {
        'id': syncUuidForLocalId('acc-1'),
        'bank_name': bankName,
        'balance_rial': balance,
        'holder_name': holder,
        'expiry': expiry,
        'low_balance_threshold_rial': threshold,
        'card_number': card,
        'account_number': '1234567890',
        'sheba': '',
        'identifiers_updated_at': iso(detailsMillis),
        if (withDetailsClock) 'details_updated_at': iso(detailsMillis),
        'balance_updated_at': iso(balanceMillis),
        'account_clue': '1234567890',
        'sender': '',
        'ledger_account_id': 'ledger-acc-1',
        'last_sms_at': iso(6000),
        'created_at': iso(500),
      };
    }

    test('rename and deliberate clear propagate with details clock', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([_account(card: '6037991123456789')]);
      final pull = SyncPullService(ledgerStore: ledger, outbox: SyncOutbox());
      await pull.applySnapshot({
        'bank_accounts': [serverRow()],
      });
      final merged = (await ledger.loadAccounts()).single;
      expect(merged.bankName, 'Refah Renamed');
      expect(merged.holderName, '');
      expect(merged.expiry, '');
      expect(merged.lowBalanceThresholdRial, isNull);
      expect(merged.cardNumber, '');
      expect(merged.balanceRial, 2000000);
      expect(merged.accountClue, '1234567890');
      expect(merged.ledgerAccountId, 'ledger-acc-1');
      expect(merged.lastSmsDateMillis, 6000);
    });

    test('clockless wipe-shaped row cannot clear stored values', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([_account(card: '6037991123456789')]);
      final pull = SyncPullService(ledgerStore: ledger, outbox: SyncOutbox());
      await pull.applySnapshot({
        'bank_accounts': [serverRow(withDetailsClock: false)],
      });
      final merged = (await ledger.loadAccounts()).single;
      expect(merged.holderName, 'Holder');
      expect(merged.expiry, '12/28');
      expect(merged.cardNumber, '6037991123456789');
    });

    test('stale server balance does not overwrite newer local', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([
        _account(balance: 3000000, balanceClock: 9000),
      ]);
      final pull = SyncPullService(ledgerStore: ledger, outbox: SyncOutbox());
      await pull.applySnapshot({
        'bank_accounts': [serverRow(balanceMillis: 6000)],
      });
      expect((await ledger.loadAccounts()).single.balanceRial, 3000000);
    });

    test('opening document pulls and does not double-count', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([_account()]);
      await ledger.saveDocuments([
        LedgerDocument(
          id: 'doc-open-acc-1',
          accountId: 'acc-1',
          kind: 'opening',
          amountRial: 1000000,
          description: 'Opening',
          createdAtMillis: 500,
          updatedAtMillis: 500,
        ),
      ]);
      final pull = SyncPullService(ledgerStore: ledger, outbox: SyncOutbox());
      await pull.applySnapshot({
        'transactions': [
          {
            'id': syncUuidForLocalId('doc-open-other'),
            'bank_account_id': syncUuidForLocalId('acc-1'),
            'amount_rial': 1000000,
            'balance_rial': 1000000,
            'direction': 'in',
            'kind': 'opening',
            'sms_hash': 'doc-open-other',
            'occurred_at': '1970-01-01T00:00:01.000Z',
            'metadata_updated_at': '1970-01-01T00:00:02.000Z',
          },
        ],
      });
      final docs = await ledger.loadDocuments();
      expect(docs.where((d) => d.kind == 'opening'), hasLength(1));
      expect(LedgerStore.balanceOf(docs, 'acc-1'), 1000000);
    });
  });

  group('F-18 clue identity', () {
    test('labelled account wins over bare 16-digit run; boundaries', () {
      const body = 'شماره حساب: 1234567890 پیگیری 6037991123456789';
      expect(extractAccountClue(body), '1234567890');
      expect(
        extractAccountClues(body),
        containsAll(['1234567890', '6037991123456789']),
      );
      // 16-digit slice of a longer run is not a card clue.
      expect(extractAccountClue('ref 16037991123456789'), isNull);
    });

    test('card vs account number routes to one account', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([
        _account(
          card: '6037991123456789',
          accountNumber: '1234567890',
          clue: '1234567890',
        ),
      ]);
      final byCard = await ledger.findAccountForSms(
        sender: '',
        body: 'بانک رفاه کارت 6037991123456789 برداشت',
      );
      expect(byCard?.id, 'acc-1');
      final byAccount = await ledger.findAccountForSms(
        sender: '',
        body: 'بانک رفاه شماره حساب: 1234567890 برداشت',
      );
      expect(byAccount?.id, 'acc-1');
    });

    test('editing full numbers updates the clue', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([_account()]);
      await ledger.updateAccount(
        _account().copyWith(
          accountNumber: '9876543210',
          updatedAtMillis: 5000,
        ),
      );
      expect((await ledger.loadAccounts()).single.accountClue, '9876543210');
    });

    test('masked clue routes only to a unique match, else held', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([
        _account(card: '6037991123456789', clue: '6037991123456789'),
        _account(
          id: 'acc-2',
          card: '6037991199996789',
          accountNumber: '5555555555',
          clue: '5555555555',
        ),
      ]);
      // Both end in 6789: ambiguous, never guessed.
      final ambiguous = await ledger.findAccountForSms(
        sender: '',
        body:
            'بانک رفاه کارت ****6789 برداشت مبلغ 10000 تومان مانده 50000 تومان',
      );
      expect(ambiguous, isNull);
      final candidate = candidateFromMessage(
        SmsRecord(
          sender: '',
          body:
              'بانک رفاه کارت ****6789 برداشت مبلغ 10000 تومان مانده 50000 تومان',
          dateMillis: 1000,
        ),
      );
      expect(candidate?.clue, '*6789');
    });

    test('confirming other-form candidate creates no duplicate', () async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([
        _account(
          card: '6037991123456789',
          accountNumber: '',
          clue: '6037991123456789',
        ),
      ]);
      SharedPreferences.setMockInitialValues({});
      final discovery = AccountDiscoveryStore();
      final candidate = DiscoveredAccount(
        key: discoveryKey(bankName: 'Refah', clue: '1234567890'),
        bankName: 'Refah',
        clue: '1234567890',
        cardNumber: '6037991123456789',
        accountNumber: '1234567890',
        sender: '',
        lastBalanceRial: 1000000,
        firstSmsDateMillis: 1000,
        lastSmsDateMillis: 1000,
        messageCount: 0,
        status: DiscoveryStatus.pending,
        messages: const [],
      );
      final confirmed = await confirmDiscoveredAccount(
        ledger: ledger,
        discovery: discovery,
        candidate: candidate,
      );
      expect(confirmed.id, 'acc-1');
      expect(await ledger.loadAccounts(), hasLength(1));
      expect(
        (await ledger.loadAccounts()).single.accountNumber,
        '1234567890',
      );
    });
  });
}
