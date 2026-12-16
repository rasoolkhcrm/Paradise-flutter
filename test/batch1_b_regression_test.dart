// Audit-fix Batch 1, part B regression tests (items 3, 4, 6, 7,
// 10, 11). Each group pins one verified audit finding:
//
// 3. A bank SMS arriving while the app is open on a non-bank
//    page was ignored: the manifest receiver exits while the UI
//    is alive, but the in-app listener only registered when the
//    bank accounts page opened. The listener is now app-wide,
//    started by PinLock after unlock.
// 4. A sync pull saved its stale ledger lists unconditionally
//    and could clobber a concurrent reason edit / background
//    SMS. Writes now serialise process-wide and the pull
//    three-way-merges against a fresh re-read at save time.
// 6. One permanently-failing outbox entry blocked the queue
//    forever. Entry-specific rejections now continue past the
//    entry and quarantine it after N failures (kept stored).
// 7. The trash pending guard checked only the local id form,
//    never the outbox's uuid form.
// 10. After a reboot with the SMS permission revoked, the
//    service restored the live card claiming monitoring. It
//    now shows the honest stopped state (Kotlin source pins:
//    no Android SDK here, the foreground_service_timeout_test
//    pattern).
// 11. The background SMS engine applied transactions without
//    enqueueing them for sync.
//
// The SMS bodies are SYNTHETIC (invented numbers in the real
// format, copied from the R-062 samples), never real data.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/background/background_sms.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'isolate_test_helpers.dart';

const String _tejaratBody =
    '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\n'
    'از طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';

/// In-memory checkpoint store: the sweep sees a fresh install.
class _MemoryCheckpointStore implements SmsCheckpointStore {
  var checkpoint = const SmsCheckpoint();

  @override
  Future<SmsCheckpoint> load() async => checkpoint;

  @override
  Future<void> save(SmsCheckpoint value) async {
    checkpoint = value;
  }
}

/// Fake SMS service: Android behaviour on the host, a canned
/// inbox, and a captured live-delivery callback.
class _FakeSmsService extends SmsService {
  _FakeSmsService({this.granted = true, this.inbox = const []})
      : super(forAndroidOverride: true);

  final bool granted;
  final List<SmsRecord> inbox;
  void Function(SmsRecord)? onMessage;
  var listening = false;

  @override
  Future<bool> get isPermissionGranted async => granted;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async {
    final rows = inbox
        .where(
          (m) => beforeDateMillis == null || m.dateMillis <= beforeDateMillis,
        )
        .toList()
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    return rows.take(limit).toList();
  }

  @override
  Future<bool> startListening({
    required void Function(SmsRecord) onMessage,
  }) async {
    listening = true;
    this.onMessage = onMessage;
    return true;
  }

  @override
  void stopListening() {
    listening = false;
    onMessage = null;
  }
}

/// A backend whose first save of one key waits on a gate, so a
/// test can hold a pull mid-save while a concurrent write lands.
class _GatedBackend extends MemoryLedgerBackend {
  String? gatedKey;
  Completer<void>? gate;
  var gateReached = false;

  @override
  Future<bool> saveList(
    String key,
    List<Map<String, dynamic>> value,
  ) async {
    final currentGate = gate;
    if (key == gatedKey && currentGate != null && !gateReached) {
      gateReached = true;
      await currentGate.future;
    }
    return super.saveList(key, value);
  }
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue, reason: 'condition never became true');
}

OutboxEntry _entry(String id, {int attempts = 0, int quarantinedUntil = 0}) {
  return OutboxEntry(
    id: id,
    entity: 'transaction',
    entityId: '11111111-1111-4111-8111-111111111111',
    payloadJson: '{"amount_rial":100}',
    createdAtMillis: 0,
    attempts: attempts,
    quarantinedUntilMillis: quarantinedUntil,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // R-369: an already-registered device — no code-word prompt.
    SharedPreferences.setMockInitialValues(
        <String, Object>{'sync_key_registered': true});
  });

  group('item 3: app-wide foreground SMS listener', () {
    late LedgerStore ledger;
    late SyncOutbox outbox;
    late List<String> notifications;

    Future<ForegroundSmsListener> buildListener(
      _FakeSmsService sms,
    ) async {
      ledger = LedgerStore(backend: MemoryLedgerBackend());
      outbox = SyncOutbox();
      notifications = [];
      await ledger.createAccountFromSender(
        sender: 'tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        accountNumber: '0000000009484',
        openingBalance: 0,
        smsDateMillis: 500,
      );
      return ForegroundSmsListener(
        smsService: sms,
        ledger: ledger,
        discovery: AccountDiscoveryStore(),
        outbox: outbox,
        checkpointStore: _MemoryCheckpointStore(),
        onSyncNeeded: () {},
        notifyTransaction: ({required bankName, required moneyIn}) async {
          notifications.add('$bankName:$moneyIn');
        },
        refreshNotification: () async {},
      );
    }

    test(
        'a live SMS is applied with no bank page involved, '
        'enqueued, notified once, and a duplicate books nothing', () async {
      final sms = _FakeSmsService();
      final listener = await buildListener(sms);
      await listener.start();
      expect(listener.isStarted, isTrue);
      expect(sms.listening, isTrue);

      // Delivery exactly as the native receiver does it, while
      // (in the real app) any non-bank page is showing.
      final message = SmsRecord(
        sender: 'tejarat',
        body: _tejaratBody,
        dateMillis: 1000,
      );
      sms.onMessage!(message);
      await _until(() => listener.changeSignal.value > 0);

      final docs = await ledger.loadDocuments();
      final transactions = docs.where((d) => d.kind == 'transaction').toList();
      expect(transactions, hasLength(1));
      expect(transactions.single.amountRial, 10000000);
      // Account + transaction queued for sync.
      expect(
        outbox.entries.map((e) => e.entity),
        containsAll(<String>['bank_account', 'transaction']),
      );
      expect(notifications, hasLength(1));
      expect(notifications.single, endsWith(':true'));

      // The same message delivered again (foreground + re-scan
      // + background engine all see it): deduped by SMS hash.
      final changed = await listener.handleMessage(message);
      expect(changed, isFalse);
      expect(
        (await ledger.loadDocuments()).where((d) => d.kind == 'transaction'),
        hasLength(1),
      );
      expect(notifications, hasLength(1));
    });

    test('the start sweep applies a message received while locked', () async {
      final missed = SmsRecord(
        sender: 'tejarat',
        body: _tejaratBody,
        dateMillis: 1000,
      );
      final sms = _FakeSmsService(inbox: [missed]);
      final listener = await buildListener(sms);
      await listener.start();
      final transactions = (await ledger.loadDocuments())
          .where((d) => d.kind == 'transaction')
          .toList();
      expect(transactions, hasLength(1));
      // Swept messages are not live arrivals: no notification.
      expect(notifications, isEmpty);
      expect(outbox.pendingCount, greaterThan(0));
    });

    test('no permission: the listener does not register', () async {
      final sms = _FakeSmsService(granted: false);
      final listener = await buildListener(sms);
      await listener.start();
      expect(listener.isStarted, isFalse);
      expect(sms.listening, isFalse);
    });

    testWidgets('PinLock starts the listener only after unlock',
        (tester) async {
      var starts = 0;
      final store = _MemoryPinStore();
      final auth = PinAuth(store: store, iterations: 100);
      // PIN hashing runs on a worker isolate (P-09): direct
      // calls and the unlock interaction must go through the
      // isolate helpers, or fake-async never completes them.
      await runIsolateWork(tester, () => auth.setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth,
            startSmsListener: () async {
              starts++;
            },
            child: const Text('app'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Locked: no SMS handling may start before the unlock.
      expect(starts, 0);
      const fa = ['۰', '۱', '۲', '۳', '۴'];
      await runIsolateInteraction(
        tester,
        () async {
          for (final digit in [1, 2, 3, 4]) {
            await tester.tap(find.text(fa[digit]));
            await tester.pump();
          }
        },
        () => starts > 0,
      );
      expect(find.text('app'), findsOneWidget);
      expect(starts, 1);
    });
  });

  group('item 4: sync-pull write race', () {
    late _GatedBackend backend;
    late LedgerStore ledger;
    const docId = 'doc-race';
    final accountId = syncUuidForLocalId('acc-race');

    Map<String, dynamic> snapshot() {
      final metadata = DateTime.now()
          .subtract(const Duration(days: 1))
          .toUtc()
          .toIso8601String();
      return {
        'bank_accounts': [
          {
            'id': accountId,
            'bank_name': 'Tejarat',
            'account_number_last4': '9484',
            'balance_rial': 7000000,
          },
        ],
        'transactions': [
          {
            'id': syncUuidForLocalId(docId),
            'bank_account_id': accountId,
            'amount_rial': 10000000,
            'balance_rial': 10000000,
            'sms_hash': docId,
            'occurred_at': '2026-12-10T00:00:00.000Z',
            'reason': 'server reason',
            'metadata_updated_at': metadata,
          },
        ],
      };
    }

    setUp(() async {
      backend = _GatedBackend();
      ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([
        BankAccount(
          id: accountId,
          bankName: 'Tejarat',
          cardNumber: '',
          accountNumber: '9484',
          iban: '',
          balanceRial: 10000000,
        ),
      ]);
      await ledger.saveDocuments([
        LedgerDocument(
          id: docId,
          accountId: accountId,
          kind: 'transaction',
          amountRial: 10000000,
          description: '',
          createdAtMillis: 1000,
          updatedAtMillis: 1000,
        ),
      ]);
    });

    test('a reason edit during the pull survives the pull save', () async {
      backend.gatedKey = LedgerStore.accountsKey;
      backend.gate = Completer<void>();
      final pull = SyncPullService(ledgerStore: ledger);
      final pullFuture = pull.applySnapshot(snapshot());
      await _until(() => backend.gateReached);

      // The edit goes through a SEPARATE store instance, like
      // the reason sheet's, while the pull is mid-save.
      final editor = LedgerStore(backend: backend);
      final editFuture = editor.setDocumentReason(docId, 'local reason');
      backend.gate!.complete();

      await pullFuture;
      expect(await editFuture, isTrue);
      final doc = (await ledger.loadDocuments()).single;
      expect(doc.reason, 'local reason');
      // The pulled account balance still landed.
      expect((await ledger.loadAccounts()).single.balanceRial, 7000000);
    });

    test(
        'a cross-isolate write during the pull (background SMS) '
        'is preserved by the fresh merge', () async {
      backend.gatedKey = LedgerStore.accountsKey;
      backend.gate = Completer<void>();
      final pull = SyncPullService(ledgerStore: ledger);
      final pullFuture = pull.applySnapshot(snapshot());
      await _until(() => backend.gateReached);

      // Simulate the background engine's isolate: it cannot
      // take the lock, so it writes the lists directly — a new
      // transaction document and the balance it moved.
      final freshDocs = await ledger.loadDocuments();
      freshDocs.add(
        LedgerDocument(
          id: 'doc-background',
          accountId: accountId,
          kind: 'transaction',
          amountRial: 5000000,
          description: '',
          createdAtMillis: 2000,
          updatedAtMillis: 2000,
        ),
      );
      await backend.saveList(
        LedgerStore.documentsKey,
        freshDocs.map((d) => d.toJson()).toList(),
      );
      backend.gate!.complete();
      await pullFuture;

      final docs = await ledger.loadDocuments();
      expect(docs.map((d) => d.id), containsAll([docId, 'doc-background']));
      // The pulled reason metadata still merged.
      expect(docs.firstWhere((d) => d.id == docId).reason, 'server reason');
    });
  });

  group('item 6: outbox head-of-line blocking', () {
    setUp(() {
      SupabaseService.resetDiagnosticsForTest();
      SupabaseService.instance.markInitializedForTest();
    });
    tearDown(SupabaseService.resetDiagnosticsForTest);

    test(
        'a 400 entry no longer blocks later entries, and is '
        'quarantined after N failures but kept stored', () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('bad', attempts: 4));
      outbox.enqueue(_entry('good'));
      final sent = <String>[];
      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          sent.add(entries.map((e) => e.id).join(','));
          if (entries.any((e) => e.id == 'bad')) {
            throw const SyncIngestException('rejected', status: 400);
          }
          return {'applied': entries.length, 'skipped': 0};
        },
      );
      // The good entry uploaded in the same run, past the bad one.
      expect(confirmed, 1);
      expect(sent, contains('good'));
      // The bad entry is kept, quarantined (5th failure), and
      // still counts as pending.
      expect(outbox.pendingCount, 1);
      final bad = outbox.entries.single;
      expect(bad.id, 'bad');
      expect(bad.attempts, 5);
      expect(
        bad.isQuarantinedAt(DateTime.now().millisecondsSinceEpoch),
        isTrue,
      );

      // A later run skips the quarantined entry entirely:
      // nothing is sent, nothing is dropped.
      var calls = 0;
      final again = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          calls++;
          return {'applied': entries.length, 'skipped': 0};
        },
      );
      expect(again, 0);
      expect(calls, 0);
      expect(outbox.pendingCount, 1);
    });

    test(
        'an expired quarantine retries, and a payload change '
        'resets quarantine at once', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final outbox = SyncOutbox();
      outbox.enqueue(
        _entry('bad', attempts: 5, quarantinedUntil: now - 1000),
      );
      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async =>
            {'applied': entries.length, 'skipped': 0},
      );
      expect(confirmed, 1);
      expect(outbox.pendingCount, 0);

      // Upsert with a changed payload replaces the entry fresh.
      final quarantined = SyncOutbox();
      quarantined.enqueue(
        _entry('x', attempts: 9, quarantinedUntil: now + 100000000),
      );
      quarantined.upsert(
        const OutboxEntry(
          id: 'x',
          entity: 'transaction',
          entityId: '11111111-1111-4111-8111-111111111111',
          payloadJson: '{"amount_rial":200}',
          createdAtMillis: 0,
        ),
      );
      expect(quarantined.entries.single.attempts, 0);
      expect(quarantined.entries.single.quarantinedUntilMillis, 0);
    });

    test('a network failure never quarantines the head entry', () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('head', attempts: 4));
      outbox.enqueue(_entry('later'));
      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async =>
            throw const SyncIngestException('down', status: 500),
      );
      expect(confirmed, 0);
      // The run stopped (later entries would fail the same
      // way), both entries stay, and the head is NOT
      // quarantined: the failure was not about its payload.
      // Account + transaction + opening/adjustment document.
      expect(outbox.pendingCount, 2);
      expect(outbox.entries.first.attempts, 5);
      expect(outbox.entries.first.quarantinedUntilMillis, 0);
    });
  });

  group('item 7: trash pending guard checks both id forms', () {
    test(
        'a server trash row does not delete a record with a '
        'pending outbox entry (uuid form)', () async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      final property = PropertyFile(
        id: 'prop-1',
        code: '123456',
        type: 'apartment',
        purpose: 'sale',
        title: 'Test flat',
        createdAtMillis: 500,
        updatedAtMillis: 1000,
      );
      await store.upsertProperty(property);
      // The pending entry carries the server uuid form, exactly
      // as propertySyncEntry builds it.
      final outbox = SyncOutbox();
      outbox.upsert(propertySyncEntry(property));
      expect(outbox.entries.single.entityId, syncUuidForLocalId('prop-1'));

      final trashRow = trashRecordPayload(
        TrashRecord(
          id: 'trash-1',
          kind: 'property',
          entityId: 'prop-1',
          data: property.toJson(),
          deletedAtMillis: 2000,
          reason: 'deleted elsewhere',
        ),
      )['payload'] as Map<String, dynamic>;
      final pull = SyncPullService(phase5Store: store, outbox: outbox);
      final result = await pull.applySnapshot({
        'properties': [],
        'deals': [],
        'obligations': [],
        'personal_assets': [],
        'journal_entries': [],
        'reminders': [],
        'phase5_trash': [trashRow],
      });
      // The local edit has not uploaded yet: the record stays.
      expect(result.deleted, 0);
      expect(await store.loadProperties(), hasLength(1));
    });
  });

  group('item 11: background SMS enqueues sync', () {
    test('applyInboxToLedger queues account + transaction', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      await ledger.createAccountFromSender(
        sender: 'tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        accountNumber: '0000000009484',
        openingBalance: 0,
        smsDateMillis: 500,
      );
      final outbox = SyncOutbox();
      final changed = await applyInboxToLedger(
        [
          SmsRecord(
            sender: 'tejarat',
            body: _tejaratBody,
            dateMillis: 1000,
          ),
        ],
        ledger: ledger,
        discovery: AccountDiscoveryStore(),
        outbox: outbox,
      );
      expect(changed, 1);
      expect(
        outbox.entries.map((e) => e.entity),
        containsAll(<String>['bank_account', 'transaction']),
      );
      // A re-apply (duplicate) enqueues nothing new.
      final again = await applyInboxToLedger(
        [
          SmsRecord(
            sender: 'tejarat',
            body: _tejaratBody,
            dateMillis: 1000,
          ),
        ],
        ledger: ledger,
        discovery: AccountDiscoveryStore(),
        outbox: outbox,
      );
      expect(again, 0);
      expect(outbox.pendingCount, 3);
    });
  });

  group('item 10: honest notification without SMS permission', () {
    String read(String path) {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: 'missing $path');
      return file.readAsStringSync();
    }

    const dir = 'android/app/src/main/kotlin/com/paradise/paradise';

    test('boot receiver checks SMS permission before starting', () {
      final boot = read('$dir/ParadiseBootReceiver.kt');
      expect(boot, contains('hasSmsPermissions'));
      expect(boot, contains('showSmsPermissionStoppedNotification'));
      // The permission check comes before the service start.
      expect(
        boot.indexOf('hasSmsPermissions'),
        lessThan(boot.indexOf('ParadiseForegroundService.start(')),
      );
    });

    test('service refuses the live card without SMS permission', () {
      final service = read('$dir/ParadiseForegroundService.kt');
      expect(service, contains('SMS_PERMISSION_STOPPED_BODY'));
      final onStart = service.substring(
        service.indexOf('override fun onStartCommand('),
      );
      expect(onStart, contains('hasSmsPermissions'));
      expect(onStart, contains('START_NOT_STICKY'));
      // The guard runs before the stored live card is restored.
      expect(
        onStart.indexOf('hasSmsPermissions'),
        lessThan(onStart.indexOf('storedData(this)')),
      );
      // The stopped text carries no digits (no amount or
      // account number) and never the banned technical name.
      final bodyLine = service
          .split('\n')
          .firstWhere((line) => line.contains('دسترسی پیامک قطع شده'));
      expect(RegExp(r'[0-9۰-۹]').hasMatch(bodyLine), isFalse);
      expect(bodyLine, isNot(contains('سوپابیس')));
    });

    test('hasSmsPermissions requires both READ and RECEIVE', () {
      final receiver = read('$dir/ParadiseSmsReceiver.kt');
      final helper = receiver.substring(
        receiver.indexOf('fun hasSmsPermissions'),
      );
      expect(helper, contains('RECEIVE_SMS'));
      expect(helper, contains('READ_SMS'));
    });
  });
}

/// In-memory PIN store for the PinLock wiring test.
class _MemoryPinStore implements PinStore {
  String? record;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    record = null;
    return true;
  }
}
