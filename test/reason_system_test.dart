// Smart transaction-reason system tests (R-351): amount- and
// direction-aware ranking (fees as a range, never forced),
// scenario automation, derived entity state from links,
// partial settlement, unlink recompute and no double-settle.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';

LedgerDocument _doc({
  String id = 'tx1',
  int amountRial = -10000000,
  int when = 1700000000000,
  String accountId = 'acc1',
}) {
  return LedgerDocument(
    id: id,
    accountId: accountId,
    kind: 'transaction',
    amountRial: amountRial,
    description: 'Bank SMS',
    createdAtMillis: when,
    smsDateMillis: when,
  );
}

PropertyFile _file({String status = 'available', String purpose = 'sale'}) {
  return PropertyFile(
    id: 'file1',
    code: '123456',
    type: 'land',
    purpose: purpose,
    title: 'زمین فروشی',
    status: status,
    totalPriceRial: 100000000000,
    monthlyRentRial: 200000000,
    rentDepositRial: 5000000000,
    createdAtMillis: 1,
    updatedAtMillis: 1,
  );
}

void main() {
  group('amount-aware ranking (fees are a range, never forced)', () {
    test('۷۰ تومان right after a transfer suggests the fee first', () {
      final parent = _doc(id: 'parent', amountRial: -50000000);
      final fee = _doc(id: 'fee', amountRial: -700, when: 1700000060000);
      final options = reasonOptionsFor(fee, documents: [parent, fee]);
      expect(options.first.kind, ReasonKind.fee);
      expect(options.first.suggested, isTrue);
      expect(options.first.relatedTransactionId, 'parent');
      // Never the only option: daily purchase stays available.
      expect(
        options.map((o) => o.kind),
        contains(ReasonKind.dailyPurchase),
      );
    });

    test('۲۰٬۰۰۰ تومان standalone offers خرید روزانه prominently', () {
      final doc = _doc(amountRial: -200000);
      final options = reasonOptionsFor(doc, documents: [doc]);
      final daily = options.indexWhere(
        (o) => o.kind == ReasonKind.dailyPurchase,
      );
      final fee = options.indexWhere((o) => o.kind == ReasonKind.fee);
      expect(daily, greaterThanOrEqualTo(0));
      expect(fee, greaterThan(daily));
      expect(options[fee].suggested, isFalse);
    });

    test('۳۵٬۰۰۰ تومان still offers کارمزد', () {
      final doc = _doc(amountRial: -350000);
      final options = reasonOptionsFor(doc, documents: [doc]);
      expect(options.map((o) => o.kind), contains(ReasonKind.fee));
    });

    test('tiny amounts rank implausible options last, never hide them', () {
      // Audit Low (batch 11): a threshold must not hide the correct
      // classification. Implausible options sink below the plausible
      // ones (and below سایر) but stay tappable.
      final doc = _doc(amountRial: -10000); // ۱٬۰۰۰ تومان
      final options = reasonOptionsFor(doc, documents: [doc]);
      final kinds = options.map((o) => o.kind).toSet();
      expect(kinds, contains(ReasonKind.fee));
      expect(kinds, contains(ReasonKind.dailyPurchase));
      expect(kinds, contains(ReasonKind.rentPaid));
      expect(kinds, contains(ReasonKind.installmentPaid));
      expect(kinds, contains(ReasonKind.chequePaid));
      expect(kinds, contains(ReasonKind.commissionPaid));
      final daily = options.indexWhere(
        (o) => o.kind == ReasonKind.dailyPurchase,
      );
      final rent = options.indexWhere((o) => o.kind == ReasonKind.rentPaid);
      expect(rent, greaterThan(daily));
      expect(options[rent].suggested, isFalse);
    });

    test('direction sets never mix', () {
      final inDoc = _doc(amountRial: 500000000);
      final outDoc = _doc(amountRial: -500000000);
      final inKinds = reasonOptionsFor(inDoc).map((o) => o.kind).toSet();
      final outKinds = reasonOptionsFor(outDoc).map((o) => o.kind).toSet();
      expect(inKinds, contains(ReasonKind.commissionReceived));
      expect(inKinds, isNot(contains(ReasonKind.debtPaid)));
      expect(outKinds, contains(ReasonKind.debtPaid));
      expect(outKinds, isNot(contains(ReasonKind.commissionReceived)));
    });

    test('exact obligation remainder is suggested with its link', () {
      final obligation = Obligation(
        id: 'obl1',
        kind: 'debt',
        title: 'بدهی به علی',
        amountRial: 50000000,
        paidRial: 20000000,
        dueDateMillis: 1700000000000,
        personName: 'علی',
      );
      final doc = _doc(amountRial: -30000000);
      final options = reasonOptionsFor(doc, obligations: [obligation]);
      expect(options.first.kind, ReasonKind.debtPaid);
      expect(options.first.obligationId, 'obl1');
      expect(options.first.personName, 'علی');
    });
  });

  group('scenario automation', () {
    late MemoryLedgerBackend backend;
    late LedgerStore ledger;
    late Phase5Store phase5;

    setUp(() {
      backend = MemoryLedgerBackend();
      ledger = LedgerStore(backend: backend);
      phase5 = Phase5Store(backend);
    });

    test('fee links to its parent transaction', () async {
      final parent = _doc(id: 'parent', amountRial: -50000000);
      final fee = _doc(id: 'fee', amountRial: -10000, when: 1700000060000);
      await ledger.saveDocuments([parent, fee]);
      await applyReasonSelection(
        ledger: ledger,
        doc: fee,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.fee,
          relatedTransactionId: 'parent',
        ),
      );
      final saved =
          (await ledger.loadDocuments()).firstWhere((d) => d.id == 'fee');
      expect(saved.reasonKind, 'fee');
      expect(saved.relatedTransactionId, 'parent');
      expect(saved.reason, 'کارمزد تراکنش قبلی');
    });

    test('debt paid records who and creates a settled record', () async {
      final doc = _doc(amountRial: -30000000);
      await ledger.saveDocuments([doc]);
      final result = await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtPaid,
          personName: 'علی',
        ),
      );
      final obligations = await phase5.loadObligations();
      expect(obligations, hasLength(1));
      expect(obligations.single.direction, 'payable');
      expect(obligations.single.personName, 'علی');
      expect(obligations.single.isSettled, isTrue);
      expect(result.obligationId, obligations.single.id);
      final saved = (await ledger.loadDocuments()).single;
      expect(saved.reasonPersonName, 'علی');
      expect(saved.dueId, obligations.single.id);
      // Bidirectional visibility.
      expect(
        transactionsForObligation([saved], obligations.single.id),
        hasLength(1),
      );
      expect(transactionsForPerson([saved], 'علی'), hasLength(1));
    });

    test('repayment received settles a receivable, partial then full',
        () async {
      final receivable = Obligation(
        id: 'rec1',
        kind: 'debt',
        title: 'طلب از رضا',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
        personName: 'رضا',
        direction: 'receivable',
      );
      await phase5.upsertObligation(receivable);
      final first = _doc(id: 'tx-a', amountRial: 20000000);
      final second = _doc(
        id: 'tx-b',
        amountRial: 30000000,
        when: 1700001000000,
      );
      await ledger.saveDocuments([first, second]);
      await applyReasonSelection(
        ledger: ledger,
        doc: first,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtRepaymentReceived,
          personName: 'رضا',
          obligationId: 'rec1',
        ),
      );
      var stored = (await phase5.loadObligations()).single;
      expect(stored.paidRial, 20000000);
      expect(stored.remainingRial, 30000000);
      expect(stored.status, 'partial');

      await applyReasonSelection(
        ledger: ledger,
        doc: second,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtRepaymentReceived,
          personName: 'رضا',
          obligationId: 'rec1',
        ),
      );
      stored = (await phase5.loadObligations()).single;
      expect(stored.isSettled, isTrue);
      expect(stored.status, 'settled');

      // Re-saving the same transaction never double-settles.
      final savedSecond =
          (await ledger.loadDocuments()).firstWhere((d) => d.id == 'tx-b');
      await applyReasonSelection(
        ledger: ledger,
        doc: savedSecond,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtRepaymentReceived,
          personName: 'رضا',
          obligationId: 'rec1',
        ),
      );
      stored = (await phase5.loadObligations()).single;
      expect(stored.paidRial, 50000000);
    });

    test('unlink recomputes obligation state', () async {
      final obligation = Obligation(
        id: 'obl1',
        kind: 'installment',
        title: 'قسط',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
      );
      await phase5.upsertObligation(obligation);
      final doc = _doc(amountRial: -20000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.installmentPaid,
          obligationId: 'obl1',
        ),
      );
      expect((await phase5.loadObligations()).single.paidRial, 20000000);
      final linked = (await ledger.loadDocuments()).single;
      await unlinkTransactionEffects(
        doc: linked,
        phase5: phase5,
        documents: await ledger.loadDocuments(),
      );
      final stored = (await phase5.loadObligations()).single;
      expect(stored.paidRial, 0);
      expect(stored.status, 'pending');
      expect(stored.settlements, isEmpty);
    });

    test('commission received records receipt and flips file to sold',
        () async {
      await phase5.upsertProperty(_file());
      final doc = _doc(amountRial: 800000000);
      await ledger.saveDocuments([doc]);
      final result = await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.commissionReceived,
          personName: 'خریدار',
          propertyId: 'file1',
          openDealAfter: true,
        ),
      );
      expect(result.dealToOpen, isNotNull);
      final deal = (await phase5.loadDeals()).single;
      expect(deal.receivedCommissionRial, 800000000);
      expect(deal.receipts.single.transactionId, 'tx1');
      expect(deal.status, 'active');
      final file = (await phase5.loadProperties()).single;
      expect(file.status, 'sold');
      final saved = (await ledger.loadDocuments()).single;
      expect(saved.dealId, deal.id);
      expect(saved.propertyId, 'file1');
      expect(transactionsForDeal([saved], deal), hasLength(1));
      expect(transactionsForProperty([saved], 'file1'), hasLength(1));
    });

    test('commission paid records a real payment link (F-28)', () async {
      await phase5.upsertProperty(_file());
      final deal = Deal(
        id: 'deal1',
        propertyId: 'file1',
        propertyCode: '123456',
        kind: 'sell',
        finalPriceRial: 100000000000,
        totalCommissionRial: 1000000000,
        status: 'active',
      );
      await phase5.upsertDeal(deal);
      final doc = _doc(amountRial: -100000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.commissionPaid,
          personName: 'همکار',
          dealId: 'deal1',
        ),
      );
      final stored = (await phase5.loadDeals()).single;
      // A real 'paid' payment record linked to the transaction,
      // not only a note (audit F-28); it never counts as a
      // receipt of money in.
      expect(stored.receipts, hasLength(1));
      expect(stored.receipts.single.kind, 'paid');
      expect(stored.receipts.single.transactionId, doc.id);
      expect(stored.receipts.single.note, contains('کمیسیون پرداخت‌شده'));
      expect(stored.receivedCommissionRial, 0);
      expect(stored.paidCommissionRial, 100000000);
      expect((await ledger.loadDocuments()).single.dealId, 'deal1');
    });

    test('rent and deposit flip the file to rented', () async {
      await phase5.upsertProperty(_file(purpose: 'rent'));
      final doc = _doc(amountRial: 200000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.rentReceived,
          personName: 'مستأجر',
          propertyId: 'file1',
        ),
      );
      expect((await phase5.loadProperties()).single.status, 'rented');
    });

    test('installment plan amounts are positive and counted', () async {
      final doc = _doc(amountRial: -50000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.installmentPaid,
          installmentCount: 10,
        ),
      );
      final plan = (await phase5.loadObligations()).single;
      expect(plan.amountRial, 500000000);
      expect(plan.paidRial, 50000000);
      expect(plan.installmentCount, 10);
      expect(plan.status, 'partial');
    });

    test('loan received creates an open payable', () async {
      final doc = _doc(amountRial: 1000000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.loanReceived,
          personName: 'بانک',
        ),
      );
      final loan = (await phase5.loadObligations()).single;
      expect(loan.direction, 'payable');
      expect(loan.paidRial, 0);
      expect(loan.remainingRial, 1000000000);
      expect(loan.isSettled, isFalse);
    });

    test('cheque for deal remainder also receipts the commission', () async {
      await phase5.upsertProperty(_file());
      final deal = Deal(
        id: 'deal1',
        propertyId: 'file1',
        propertyCode: '123456',
        kind: 'sell',
        finalPriceRial: 100000000000,
        totalCommissionRial: 500000000,
        status: 'active',
      );
      await phase5.upsertDeal(deal);
      final cheque = Obligation(
        id: 'chq1',
        kind: 'cheque',
        title: 'ماندهٔ کمیسیون',
        amountRial: 500000000,
        dueDateMillis: 1700000000000,
        dealId: 'deal1',
        direction: 'receivable',
      );
      await phase5.upsertObligation(cheque);
      final doc = _doc(amountRial: 500000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.chequeReceived,
          obligationId: 'chq1',
        ),
      );
      expect((await phase5.loadObligations()).single.isSettled, isTrue);
      final storedDeal = (await phase5.loadDeals()).single;
      expect(storedDeal.receivedCommissionRial, 500000000);
      expect(storedDeal.receipts.single.transactionId, 'tx1');
    });
  });

  group('sync through existing schema', () {
    test('receivable direction round-trips via its own column (R-352)', () {
      final obligation = Obligation(
        id: 'rec1',
        kind: 'debt',
        title: 'طلب از رضا',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
        personName: 'رضا',
        notes: 'یادداشت',
        direction: 'receivable',
      );
      final payload =
          obligationPayload(obligation)['payload'] as Map<String, dynamic>;
      final restored = obligationFromServerRow({
        'id': payload['id'],
        'kind': payload['kind'],
        'title': payload['title'],
        'amount_rial': payload['amount_rial'],
        'paid_rial': payload['paid_rial'],
        'due_date': payload['due_date'],
        'person_name': payload['person_name'],
        'deal_id': payload['deal_id'],
        'status': payload['status'],
        'notes': payload['notes'],
        'direction': payload['direction'],
        'created_at': payload['created_at'],
        'updated_at': payload['updated_at'],
      });
      expect(restored.direction, 'receivable');
      expect(restored.notes, 'یادداشت');
    });
  });
}
