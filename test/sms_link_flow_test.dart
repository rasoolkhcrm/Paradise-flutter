// SMS link flow tests (old R-102, R-128, R-154, R-166, R-179,
// R-186): a bank SMS transaction links to a draft deal (commission)
// or an open obligation (cheque / installment / debt), and the
// Bank SMS review page classifies transactions into needs-review /
// recorded / rejected.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';

LedgerDocument _doc({
  String id = 'tx1',
  int amountRial = 50000000,
  String reason = '',
  String dealId = '',
  String dueId = '',
  bool rejected = false,
}) {
  return LedgerDocument(
    id: id,
    accountId: 'acc1',
    kind: 'transaction',
    amountRial: amountRial,
    description: 'بانک تجارت',
    createdAtMillis: 1700000000000,
    reason: reason,
    dealId: dealId,
    dueId: dueId,
    rejected: rejected,
  );
}

void main() {
  group('LedgerDocument link fields', () {
    test('dealId and rejected survive a JSON round trip', () {
      final doc = _doc(dealId: 'deal-1', rejected: true);
      final restored = LedgerDocument.fromJson(doc.toJson());
      expect(restored.dealId, 'deal-1');
      expect(restored.rejected, isTrue);
      expect(restored.dueId, '');
    });

    test('unlinked documents serialize exactly as before', () {
      final json = _doc().toJson();
      expect(json.containsKey('dealId'), isFalse);
      expect(json.containsKey('rejected'), isFalse);
      expect(json.containsKey('dueId'), isFalse);
    });
  });

  group('LedgerStore.setDocumentLink / setDocumentRejected', () {
    test('links a transaction to a deal and an obligation', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.saveDocuments([_doc()]);
      expect(await store.setDocumentLink('tx1', dealId: 'deal-1'), isTrue);
      expect(await store.setDocumentLink('tx1', dueId: 'due-1'), isTrue);
      final docs = await store.loadDocuments();
      expect(docs.single.dealId, 'deal-1');
      expect(docs.single.dueId, 'due-1');
    });

    test('rejecting removes the document from the pending list', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.saveDocuments([_doc()]);
      await store.enqueuePendingReason('tx1');
      expect(await store.setDocumentRejected('tx1', true), isTrue);
      expect(await store.pendingReasonDocuments(), isEmpty);
      final docs = await store.loadDocuments();
      expect(docs.single.rejected, isTrue);
    });

    test('linking an unknown document returns false', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      expect(await store.setDocumentLink('nope', dealId: 'd'), isFalse);
      expect(await store.setDocumentRejected('nope', true), isFalse);
    });
  });

  group('Phase5Store.createDraftDealFromSms', () {
    test('creates a draft deal with an SMS-sourced bank receipt', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final deal = await store.createDraftDealFromSms(
        propertyId: 'p1',
        propertyCode: '123456',
        amountRial: 50000000,
        dateMillis: 1700000000000,
        transactionId: 'tx1',
      );
      expect(deal, isNotNull);
      expect(deal!.status, 'draft');
      expect(deal.kind, 'sell');
      expect(deal.totalCommissionRial, 50000000);
      expect(deal.finalPriceRial, 0);
      expect(deal.receipts.length, 1);
      expect(deal.receipts.single.kind, 'bank');
      expect(deal.receipts.single.amountRial, 50000000);
      expect(deal.receipts.single.transactionId, 'tx1');
      // The deal is saved and enqueued for sync.
      final deals = await store.loadDeals();
      expect(deals.length, 1);
    });

    test('zero or negative amounts create nothing', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      expect(
        await store.createDraftDealFromSms(
          propertyId: 'p1',
          propertyCode: '123456',
          amountRial: 0,
          dateMillis: 1700000000000,
          transactionId: 'tx1',
        ),
        isNull,
      );
      expect(await store.loadDeals(), isEmpty);
    });
  });

  group('CommissionReceipt transactionId', () {
    test('survives a JSON round trip and stays absent when empty', () {
      final receipt = CommissionReceipt(
        id: 'r1',
        amountRial: 50000000,
        dateMillis: 1700000000000,
        kind: 'bank',
        transactionId: 'tx1',
      );
      final restored = CommissionReceipt.fromJson(receipt.toJson());
      expect(restored.transactionId, 'tx1');
      final plain = CommissionReceipt(
        id: 'r2',
        amountRial: 1000,
        dateMillis: 1700000000000,
      );
      expect(plain.toJson().containsKey('transactionId'), isFalse);
    });
  });
}
