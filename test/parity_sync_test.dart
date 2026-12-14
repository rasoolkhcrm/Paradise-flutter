// R-352 full cross-device data parity: reason metadata payload,
// pull merge (metadata last-write-wins, pending local edit wins),
// reminders/obligation/asset fields, and the coordinator parity
// backfill watermark.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:shared_preferences/shared_preferences.dart';

LedgerDocument _doc({int updated = 2000, String reason = 'پرداخت بدهی'}) {
  return LedgerDocument(
    id: 'doc-manual-0123456789abcdef',
    accountId: 'acc-1',
    kind: 'transaction',
    amountRial: -50000000,
    description: 'برداشت از حساب',
    createdAtMillis: 1000,
    updatedAtMillis: updated,
    reason: reason,
    reasonKind: 'debtPaid',
    reasonPersonName: 'علی',
    relatedTransactionId: 'doc-other',
    propertyId: 'prop-1',
    dealId: 'deal-1',
    dueId: 'obl-1',
  );
}

Map<String, dynamic> _serverTx(LedgerDocument doc) {
  final payload = transactionSyncPayload(doc, smsHash: doc.id);
  return {
    ...payload,
    'occurred_at': '2026-12-14T00:00:01.000Z',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('transaction payload carries reason metadata with mapped link ids', () {
    final payload = transactionSyncPayload(_doc(), smsHash: _doc().id);
    expect(payload['reason'], 'پرداخت بدهی');
    expect(payload['reason_kind'], 'debtPaid');
    expect(payload['reason_person_name'], 'علی');
    expect(payload['related_transaction_id'], 'doc-other');
    expect(payload['property_id'], syncUuidForLocalId('prop-1'));
    expect(payload['deal_id'], syncUuidForLocalId('deal-1'));
    expect(payload['due_id'], syncUuidForLocalId('obl-1'));
    expect(payload['metadata_updated_at'], isNotNull);
  });

  test('obligation, asset, reminder and bank payloads carry parity fields', () {
    final obligation = Obligation(
      id: 'obl-1',
      kind: 'cheque',
      title: 'چک',
      amountRial: 1000,
      dueDateMillis: 5000,
      chequeNumber: '123456',
      bankName: 'تجارت',
      installmentCount: 12,
      settlements: [SettlementRecord(amountRial: 100, dateMillis: 4000)],
      direction: 'receivable',
      notes: 'یادداشت',
      createdAtMillis: 1000,
      updatedAtMillis: 2000,
    );
    final op = obligationPayload(obligation)['payload'] as Map;
    expect(op['cheque_number'], '123456');
    expect(op['bank_name'], 'تجارت');
    expect(op['installment_count'], 12);
    expect(op['direction'], 'receivable');
    expect(op['notes'], 'یادداشت');
    expect((op['settlements'] as List).length, 1);

    final asset = PersonalAsset(
      id: 'asset-1',
      kind: 'other',
      name: 'زمین',
      amount: 1,
      propertyKind: 'land',
      createdAtMillis: 1000,
      updatedAtMillis: 2000,
    );
    expect(
      (personalAssetPayload(asset)['payload'] as Map)['property_kind'],
      'land',
    );

    final reminder = Reminder(
      id: 'rem-1',
      title: 'تماس',
      dueDateMillis: 9000,
      createdAtMillis: 1000,
      updatedAtMillis: 2000,
    );
    final rp = reminderPayload(reminder);
    expect(rp['entity'], 'reminder');
    expect((rp['payload'] as Map)['title'], 'تماس');

    final account = BankAccount(
      bankName: 'تجارت',
      cardNumber: '1234567812345678',
      accountNumber: '1',
      iban: '',
      balanceRial: 1000,
      expiry: '1407/01',
      lowBalanceThresholdRial: 5000,
      id: 'acc-1',
    );
    final bp = bankAccountSyncPayload(account);
    expect(bp['expiry'], '1407/01');
    expect(bp['low_balance_threshold_rial'], 5000);
    expect(bp.values, isNot(contains('1234567812345678')));
  });

  test('pull merges reason metadata into an existing transaction', () async {
    final backend = MemoryLedgerBackend();
    final ledger = LedgerStore(backend: backend);
    await ledger.saveDocuments([_doc(updated: 1000, reason: '')]);
    final phase5 = Phase5Store(MemoryLedgerBackend());
    await phase5.saveProperties([
      PropertyFile(
        id: 'prop-1',
        code: '1',
        type: 'land',
        purpose: 'sale',
        createdAtMillis: 1,
        updatedAtMillis: 1,
      ),
    ]);
    final pull = SyncPullService(phase5Store: phase5, ledgerStore: ledger);
    final result = await pull.applySnapshot({
      'transactions': [_serverTx(_doc())],
      'reminders': [
        {
          'id': syncUuidForLocalId('rem-1'),
          'title': 'تماس',
          'due_date': '2026-12-20T00:00:00.000Z',
          'done': false,
          'created_at': '2026-12-14T00:00:00.000Z',
          'updated_at': '2026-12-14T01:00:00.000Z',
        },
      ],
    });
    expect(result.updated, greaterThanOrEqualTo(1));
    final doc = (await ledger.loadDocuments()).single;
    expect(doc.reason, 'پرداخت بدهی');
    expect(doc.reasonPersonName, 'علی');
    expect(doc.propertyId, 'prop-1');
    expect((await phase5.loadReminders()).single.title, 'تماس');
  });

  test('pull never clobbers a pending local reason edit', () async {
    final backend = MemoryLedgerBackend();
    final ledger = LedgerStore(backend: backend);
    await ledger.saveDocuments([_doc(updated: 9000, reason: 'دلیل محلی')]);
    final outbox = SyncOutbox();
    outbox.upsert(transactionOutboxEntry(_doc(updated: 9000)));
    final pull = SyncPullService(
      phase5Store: Phase5Store(MemoryLedgerBackend()),
      ledgerStore: ledger,
      outbox: outbox,
    );
    await pull.applySnapshot({
      'transactions': [_serverTx(_doc())],
    });
    expect((await ledger.loadDocuments()).single.reason, 'دلیل محلی');
  });

  test('coordinator parity enqueue backfills once, then by watermark',
      () async {
    SharedPreferences.setMockInitialValues({});
    final outbox = SyncOutbox();
    var uploads = 0;
    final coordinator = SyncCoordinator(
      outbox: outbox,
      uploadOutbox: () async {
        uploads++;
        return outbox.pendingCount;
      },
      pull: SyncPullService(
        invoke: (name, body) async => <String, dynamic>{},
      ),
    );
    await coordinator.syncNow();
    expect(uploads, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getInt(SyncCoordinator.parityWatermarkKey),
      isNotNull,
    );
    // Second run with nothing changed enqueues nothing new.
    final before = outbox.pendingCount;
    await coordinator.syncNow();
    expect(outbox.pendingCount, before);
    expect(jsonEncode(outbox.entries.map((e) => e.entity).toList()),
        isNot(contains('reminder')));
  });
}
