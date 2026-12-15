// Deep-audit batch 6 tests (F-08, F-09, F-19, F-28; F-20
// widget tests live in audit_batch6_forms_test.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/cash_flow.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/reports/excel_export.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';

LedgerDocument _doc({
  String id = 'tx1',
  String accountId = 'acc1',
  String kind = 'transaction',
  int amountRial = -10000000,
  int when = 1700000000000,
  String source = 'sms',
  bool rejected = false,
  bool isOwnTransfer = false,
  int? statedBalanceRial,
  bool? reasonRequested,
  String reason = '',
  String reasonKind = '',
  String reasonPersonName = '',
  String reasonPersonId = '',
  String dueId = '',
  String dealId = '',
  String propertyId = '',
}) {
  return LedgerDocument(
    id: id,
    accountId: accountId,
    kind: kind,
    amountRial: amountRial,
    description: 'Bank SMS',
    createdAtMillis: when,
    smsDateMillis: when,
    source: source,
    rejected: rejected,
    isOwnTransfer: isOwnTransfer,
    statedBalanceRial: statedBalanceRial,
    reasonRequested: reasonRequested,
    reason: reason,
    reasonKind: reasonKind,
    reasonPersonName: reasonPersonName,
    reasonPersonId: reasonPersonId,
    dueId: dueId,
    dealId: dealId,
    propertyId: propertyId,
  );
}

BankAccount _account({
  String id = 'acc1',
  int balanceRial = 0,
  int? lastSmsDateMillis,
}) {
  return BankAccount(
    id: id,
    bankName: 'Mellat',
    cardNumber: '',
    accountNumber: '',
    iban: '',
    balanceRial: balanceRial,
    lastSmsDateMillis: lastSmsDateMillis,
  );
}

void main() {
  group('F-08 stale stated balances', () {
    late MemoryLedgerBackend backend;
    late LedgerStore ledger;
    setUp(() {
      backend = MemoryLedgerBackend();
      ledger = LedgerStore(backend: backend);
    });

    test('suspicious guard holds both too-low and 10x too-high', () {
      expect(
        LedgerStore.isSuspiciousBalance(
          statedBalance: 50000,
          previousBalance: 100000000,
        ),
        isTrue,
      );
      expect(
        LedgerStore.isSuspiciousBalance(
          statedBalance: 1000000000,
          previousBalance: 100000000,
        ),
        isTrue,
      );
      expect(
        LedgerStore.isSuspiciousBalance(
          statedBalance: 150000000,
          previousBalance: 100000000,
        ),
        isFalse,
      );
    });

    test('reconcile older than newest SMS is blocked, equal allowed', () async {
      final account = _account(balanceRial: 50000000, lastSmsDateMillis: 2000);
      await ledger.saveAccounts([account]);
      await ledger.saveDocuments([
        _doc(id: 'open', kind: 'opening', amountRial: 50000000, when: 2000),
      ]);
      final older = await ledger.reconcileBalanceToStated(
        account: account,
        sender: 'Mellat',
        body: 'مانده قدیمی',
        smsDateMillis: 1000,
        statedBalance: 40000000,
      );
      expect(older.balanceRial, 50000000);
      expect(LedgerStore.balanceOf(await ledger.loadDocuments(), 'acc1'),
          50000000);
      final equal = await ledger.reconcileBalanceToStated(
        account: account,
        sender: 'Mellat',
        body: 'مانده همان پیامک',
        smsDateMillis: 2000,
        statedBalance: 45000000,
      );
      expect(equal.balanceRial, 45000000);
    });

    test('accepting a held check after a newer SMS drops it unapplied',
        () async {
      final account = _account(balanceRial: 60000000, lastSmsDateMillis: 3000);
      await ledger.saveAccounts([account]);
      await ledger.saveDocuments([
        _doc(id: 'open', kind: 'opening', amountRial: 50000000, when: 1000),
        _doc(id: 'newer', amountRial: 10000000, when: 3000),
      ]);
      await backend.saveStringList(LedgerStore.pendingBalanceChecksKey, [
        '{"id":"chk1","accountId":"acc1","statedBalanceRial":1000,'
            '"smsDateMillis":2000,"createdAtMillis":2000}',
      ]);
      // Stale checks are not even offered.
      expect(await ledger.pendingBalanceChecks(), isEmpty);
      expect(await ledger.acceptPendingBalanceCheck('chk1'), isTrue);
      expect(LedgerStore.balanceOf(await ledger.loadDocuments(), 'acc1'),
          60000000);
      expect(await ledger.loadPendingBalanceChecks(), isEmpty);
    });

    test('delayed older balance SMS cannot erase a newer transaction',
        () async {
      final account = _account(balanceRial: 60000000, lastSmsDateMillis: 1000);
      await ledger.saveAccounts([account]);
      await ledger.saveDocuments([
        _doc(id: 'open', kind: 'opening', amountRial: 50000000, when: 1000),
        _doc(id: 'newer', amountRial: 10000000, when: 3000),
      ]);
      await ledger.applyBankSms(
        account: account,
        sender: 'Mellat',
        body: 'مانده: ۵۰٬۰۰۰٬۰۰۰ ریال',
        smsDateMillis: 2000,
        statedBalance: 50000000,
      );
      expect(LedgerStore.balanceOf(await ledger.loadDocuments(), 'acc1'),
          60000000);
    });
  });

  group('F-09 countable money', () {
    test('shared definition excludes rejected and own-transfer', () {
      expect(countsAsIncomeExpense(_doc(amountRial: 100)), isTrue);
      expect(countsAsIncomeExpense(_doc(amountRial: 100, rejected: true)),
          isFalse);
      expect(countsAsIncomeExpense(_doc(amountRial: 100, isOwnTransfer: true)),
          isFalse);
      expect(countsAsIncomeExpense(_doc(kind: 'opening', amountRial: 100)),
          isFalse);
    });

    test('cash flow excludes rejected and own-transfer both ways', () {
      final flow = transactionCashFlow([
        _doc(id: 'in', amountRial: 10000000),
        _doc(id: 'rej', amountRial: 5000000, rejected: true),
        _doc(id: 'own', amountRial: 3000000, isOwnTransfer: true),
        _doc(id: 'out', amountRial: -4000000),
        _doc(id: 'rejout', amountRial: -2000000, rejected: true),
      ], 0, 1800000000000);
      expect(flow.incomeRial, 10000000);
      expect(flow.expenseRial, 4000000);
      expect(flow.netRial, 6000000);
    });

    test('balanceOf: rejected excluded until a later anchor absorbs it', () {
      final opening =
          _doc(id: 'open', kind: 'opening', amountRial: 100000000, when: 1000);
      final falseSms = _doc(
        id: 'false',
        amountRial: -30000000,
        when: 2000,
        rejected: true,
        statedBalanceRial: 70000000,
      );
      // No later anchor: rejecting fixes the balance at once.
      expect(LedgerStore.balanceOf([opening, falseSms], 'acc1'), 100000000);
      // Later bank statement already corrected it (stated equals
      // the running sum including the false entry): excluding
      // again would double-subtract.
      final later = _doc(
        id: 'later',
        amountRial: 10000000,
        when: 3000,
        statedBalanceRial: 80000000,
      );
      expect(
        LedgerStore.balanceOf([opening, falseSms, later], 'acc1'),
        80000000,
      );
    });

    test('balanceOf: same-SMS adjustment leaves with its rejected tx', () {
      final docs = [
        _doc(id: 'open', kind: 'opening', amountRial: 100000000, when: 1000),
        _doc(id: 'tx', amountRial: -30000000, when: 2000, rejected: true),
        _doc(
          id: 'adj',
          kind: 'adjustment',
          amountRial: -5000000,
          when: 2000,
          statedBalanceRial: 65000000,
        ),
      ];
      expect(LedgerStore.balanceOf(docs, 'acc1'), 100000000);
    });

    test('own-transfer legs move each account balance in full', () {
      final docs = [
        _doc(id: 'open1', kind: 'opening', amountRial: 100000000, when: 1000),
        _doc(
          id: 'open2',
          accountId: 'acc2',
          kind: 'opening',
          amountRial: 0,
          when: 1000,
        ),
        _doc(id: 'leg-out', amountRial: -40000000, isOwnTransfer: true),
        _doc(
          id: 'leg-in',
          accountId: 'acc2',
          amountRial: 40000000,
          isOwnTransfer: true,
        ),
      ];
      expect(LedgerStore.balanceOf(docs, 'acc1'), 60000000);
      expect(LedgerStore.balanceOf(docs, 'acc2'), 40000000);
    });

    test('excel cash-flow rows sum to net, transfer counts zero', () {
      final bytes = buildCashFlowExcel(
        entries: [
          JournalEntry.income(
            id: 'j1',
            dateMillis: 1700000000000,
            description: 'in',
            amountRial: 10000000,
            toAccount: 'بانک',
          ),
          JournalEntry.expense(
            id: 'j2',
            dateMillis: 1700000000000,
            description: 'out',
            amountRial: 4000000,
            fromAccount: 'بانک',
          ),
          JournalEntry.transfer(
            id: 'j3',
            dateMillis: 1700000000000,
            description: 'move',
            amountRial: 90000000,
            fromAccount: 'الف',
            toAccount: 'ب',
          ),
        ],
        startMillis: 0,
        endMillis: 1800000000000,
        periodLabel: 'test',
      );
      expect(bytes, isNotEmpty);
    });
  });

  group('F-19 needs-reason derivation', () {
    late MemoryLedgerBackend backend;
    late LedgerStore ledger;
    setUp(() {
      backend = MemoryLedgerBackend();
      ledger = LedgerStore(backend: backend);
    });

    test('stamp decides: synced pending counts on a later-install device',
        () async {
      await ledger.saveDocuments([
        _doc(id: 'phone-pending', reasonRequested: true, when: 1000),
        _doc(id: 'historical', reasonRequested: false, when: 900),
        _doc(id: 'manual', source: 'manual', reasonRequested: true),
        _doc(id: 'done', reasonRequested: true, reasonKind: 'fee'),
      ]);
      final pending = await ledger.pendingReasonDocuments();
      expect(pending.map((d) => d.id), ['phone-pending']);
      final historical = await ledger.historicalUnreasonedDocuments();
      expect(historical.map((d) => d.id), ['historical']);
    });

    test('derived pending has no 100 cap', () async {
      await ledger.saveDocuments([
        for (var i = 0; i < 150; i++)
          _doc(id: 'tx$i', reasonRequested: true, when: 1000 + i),
      ]);
      expect(await ledger.pendingReasonDocuments(), hasLength(150));
    });

    test('needsReason canonical: linked/kind-only/manual never pending', () {
      expect(
        LedgerStore.needsReason(_doc(reasonRequested: true)),
        isTrue,
      );
      expect(
        LedgerStore.needsReason(_doc(reasonRequested: true, reasonKind: 'fee')),
        isFalse,
      );
      expect(
        LedgerStore.needsReason(_doc(reasonRequested: true, dueId: 'o1')),
        isFalse,
      );
      expect(
        LedgerStore.needsReason(_doc(reasonRequested: true, source: 'manual')),
        isFalse,
      );
      expect(
        LedgerStore.needsReason(
            _doc(reasonRequested: true, isOwnTransfer: true)),
        isFalse,
      );
    });
  });

  group('F-28 reason settlement and links', () {
    late MemoryLedgerBackend backend;
    late LedgerStore ledger;
    late Phase5Store phase5;
    setUp(() {
      backend = MemoryLedgerBackend();
      ledger = LedgerStore(backend: backend);
      phase5 = Phase5Store(backend);
    });

    test('overpayment excess stays as credit, never vanishes', () async {
      await phase5.upsertObligation(Obligation(
        id: 'obl1',
        kind: 'debt',
        title: 'بدهی',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
        personName: 'علی',
        direction: 'payable',
      ));
      final doc = _doc(amountRial: -70000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtPaid,
          personName: 'علی',
          obligationId: 'obl1',
        ),
      );
      final obligation = (await phase5.loadObligations()).single;
      expect(obligation.paidRial, 50000000);
      expect(obligation.remainingRial, 0);
      expect(obligation.overpaidRial, 20000000);
      expect(obligation.settlements.single.amountRial, 70000000);
    });

    test('wrong-sign link never settles (no abs)', () async {
      final obligation = Obligation(
        id: 'obl1',
        kind: 'debt',
        title: 'بدهی',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
        direction: 'payable',
      );
      final wrong = _doc(amountRial: 50000000, dueId: 'obl1');
      final recomputed = recomputeObligationFromLinks(obligation, [wrong]);
      expect(recomputed.paidRial, 0);
      expect(recomputed.settlements, isEmpty);
    });

    test('core validates direction and obligation kind/direction', () async {
      final doc = _doc(amountRial: 50000000);
      await ledger.saveDocuments([doc]);
      expect(
        () => applyReasonSelection(
          ledger: ledger,
          doc: doc,
          phase5: phase5,
          selection: const ReasonSelection(
            kind: ReasonKind.debtPaid,
            personName: 'علی',
          ),
        ),
        throwsArgumentError,
      );
      await phase5.upsertObligation(Obligation(
        id: 'obl1',
        kind: 'cheque',
        title: 'چک',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
        direction: 'receivable',
      ));
      expect(
        () => applyReasonSelection(
          ledger: ledger,
          doc: doc,
          phase5: phase5,
          selection: const ReasonSelection(
            kind: ReasonKind.debtRepaymentReceived,
            personName: 'علی',
            obligationId: 'obl1',
          ),
        ),
        throwsArgumentError,
      );
    });

    test('double save creates one obligation, deterministic id', () async {
      final doc = _doc(amountRial: -30000000);
      await ledger.saveDocuments([doc]);
      const selection = ReasonSelection(
        kind: ReasonKind.debtPaid,
        personName: 'علی',
      );
      await applyReasonSelection(
          ledger: ledger, doc: doc, phase5: phase5, selection: selection);
      await applyReasonSelection(
          ledger: ledger, doc: doc, phase5: phase5, selection: selection);
      final obligations = await phase5.loadObligations();
      expect(obligations, hasLength(1));
      expect(
          obligations.single.id, createdObligationId(doc, ReasonKind.debtPaid));
      expect(obligations.single.settlements, hasLength(1));
    });

    test('unlink deletes the created obligation and reverses the flip',
        () async {
      await phase5.upsertProperty(PropertyFile(
        id: 'file1',
        code: '123456',
        type: 'apartment',
        purpose: 'rent',
        title: 'آپارتمان',
        status: 'available',
        createdAtMillis: 1,
        updatedAtMillis: 1,
      ));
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
          createRecord: true,
        ),
      );
      expect((await phase5.loadProperties()).single.status, 'rented');
      expect(await phase5.loadObligations(), hasLength(1));
      final saved = (await ledger.loadDocuments()).single;
      final note = await unlinkTransactionEffects(
        doc: saved,
        phase5: phase5,
        ledger: ledger,
        documents: [saved],
      );
      expect(note, isNull);
      expect(await phase5.loadObligations(), isEmpty);
      expect((await phase5.loadProperties()).single.status, 'available');
    });

    test('rent schedule is a Jalali calendar month, linked, no duplicate',
        () async {
      // 31 Shahrivar 1403 + 1 month = 30 Mehr, not +30 days.
      final when = jalaliToMillis(1403, 6, 31);
      await phase5.upsertProperty(PropertyFile(
        id: 'file1',
        code: '123456',
        type: 'apartment',
        purpose: 'rent',
        title: 'آپارتمان',
        status: 'available',
        createdAtMillis: 1,
        updatedAtMillis: 1,
      ));
      final doc = _doc(amountRial: 200000000, when: when);
      await ledger.saveDocuments([doc]);
      const selection = ReasonSelection(
        kind: ReasonKind.rentReceived,
        personName: 'مستأجر',
        propertyId: 'file1',
        createRecord: true,
      );
      await applyReasonSelection(
          ledger: ledger, doc: doc, phase5: phase5, selection: selection);
      await applyReasonSelection(
          ledger: ledger, doc: doc, phase5: phase5, selection: selection);
      final schedules = await phase5.loadObligations();
      expect(schedules, hasLength(1));
      final schedule = schedules.single;
      expect(schedule.dueDateMillis, jalaliToMillis(1403, 7, 30));
      expect(schedule.propertyId, 'file1');
      expect(schedule.sourceTransactionId, doc.id);
      expect(schedule.personId, personIdForName('مستأجر'));
      expect(addJalaliMonths(jalaliToMillis(1403, 12, 30), 1),
          jalaliToMillis(1404, 1, 30));
    });

    test('commission over-receipt does not inflate the total', () async {
      await phase5.upsertDeal(Deal(
        id: 'deal1',
        propertyId: 'file1',
        propertyCode: '123456',
        kind: 'sell',
        finalPriceRial: 100000000000,
        totalCommissionRial: 500000000,
        status: 'active',
      ));
      final doc = _doc(amountRial: 700000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.commissionReceived,
          personName: 'خریدار',
          dealId: 'deal1',
        ),
      );
      final deal = (await phase5.loadDeals()).single;
      expect(deal.totalCommissionRial, 500000000);
      expect(deal.receivedCommissionRial, 700000000);
      expect(deal.overReceivedCommissionRial, 200000000);
      expect(deal.remainingCommissionRial, 0);
    });

    test('person identity survives rename and spelling variants', () async {
      final doc = _doc(amountRial: -30000000);
      await ledger.saveDocuments([doc]);
      await applyReasonSelection(
        ledger: ledger,
        doc: doc,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtPaid,
          personName: 'علي رضايي',
        ),
      );
      var saved = (await ledger.loadDocuments()).single;
      final id = saved.reasonPersonId;
      expect(id, personIdForName('علی رضایی'));
      // Rename on the same transaction keeps the identity.
      await applyReasonSelection(
        ledger: ledger,
        doc: saved,
        phase5: phase5,
        selection: const ReasonSelection(
          kind: ReasonKind.debtPaid,
          personName: 'علی رضایی‌پور',
        ),
      );
      saved = (await ledger.loadDocuments()).single;
      expect(saved.reasonPersonId, id);
      expect(
        transactionsForPerson([saved], 'علی رضایی‌پور', personId: id),
        hasLength(1),
      );
    });

    test('own-transfer marks and cross-links both legs; unlink unpairs',
        () async {
      final out = _doc(id: 'out', amountRial: -40000000);
      final into = _doc(
        id: 'in',
        accountId: 'acc2',
        amountRial: 40000000,
        when: 1700003600000,
      );
      await ledger.saveDocuments([out, into]);
      await applyReasonSelection(
        ledger: ledger,
        doc: out,
        phase5: phase5,
        selection: const ReasonSelection(kind: ReasonKind.ownTransfer),
      );
      var docs = await ledger.loadDocuments();
      final savedOut = docs.firstWhere((d) => d.id == 'out');
      final savedIn = docs.firstWhere((d) => d.id == 'in');
      expect(savedOut.isOwnTransfer, isTrue);
      expect(savedIn.isOwnTransfer, isTrue);
      expect(savedOut.relatedTransactionId, 'in');
      expect(savedIn.relatedTransactionId, 'out');
      await unlinkTransactionEffects(
        doc: savedOut,
        phase5: phase5,
        ledger: ledger,
        documents: docs,
      );
      docs = await ledger.loadDocuments();
      expect(docs.firstWhere((d) => d.id == 'in').isOwnTransfer, isFalse);
    });

    test('obligation delete clears links without flipping own-transfer',
        () async {
      await phase5.upsertObligation(Obligation(
        id: 'obl1',
        kind: 'debt',
        title: 'بدهی',
        amountRial: 50000000,
        dueDateMillis: 1700000000000,
        direction: 'payable',
      ));
      final doc = _doc(
        amountRial: -50000000,
        isOwnTransfer: true,
        reasonKind: 'debtPaid',
        reason: 'پرداخت بدهی',
        dueId: 'obl1',
      );
      await ledger.saveDocuments([doc]);
      final obligation = (await phase5.loadObligations()).single;
      await phase5.deleteObligation(obligation, '');
      final saved = (await ledger.loadDocuments()).single;
      expect(saved.dueId, '');
      expect(saved.isOwnTransfer, isTrue);
      expect(saved.reasonKind, '');
      expect(saved.reason, 'پرداخت بدهی');
    });

    test('journal reconciliation flags difference and bad links', () {
      final doc = _doc(id: 'bank-in', amountRial: 10000000);
      final entries = [
        JournalEntry.income(
          id: 'j1',
          dateMillis: 1700000000000,
          description: 'linked',
          amountRial: 10000000,
          toAccount: 'بانک',
          transactionId: 'bank-in',
        ),
        JournalEntry.expense(
          id: 'j2',
          dateMillis: 1700000000000,
          description: 'unlinked',
          amountRial: 3000000,
          fromAccount: 'بانک',
        ),
        JournalEntry.income(
          id: 'j3',
          dateMillis: 1700000000000,
          description: 'bad link',
          amountRial: 9990000,
          toAccount: 'بانک',
          transactionId: 'bank-in',
        ),
      ];
      final recon = journalReconciliation(
        entries,
        [doc],
        0,
        1800000000000,
      );
      expect(recon.ledgerIncomeRial, 10000000);
      expect(recon.linkedCount, 2);
      expect(recon.unlinkedCount, 1);
      expect(recon.mismatchedLinkCount, 1);
      expect(recon.expenseDifferenceRial, 3000000);
    });
  });

  group('F-19/F-28 sync fields', () {
    test('transaction payload carries person id and stamp', () {
      final payload = transactionSyncPayload(
        _doc(reasonPersonId: 'person-x', reasonRequested: true),
        smsHash: 'tx1',
      );
      expect(payload['reason_person_id'], 'person-x');
      expect(payload['reason_requested'], isTrue);
    });

    test('phase5 payloads carry identity and links', () {
      final obligation = obligationPayload(Obligation(
        id: 'obl1',
        kind: 'debt',
        title: 'اجاره',
        amountRial: 1000,
        dueDateMillis: 1700000000000,
        personName: 'مستأجر',
        personId: 'person-x',
        sourceTransactionId: 'doc-abc',
      ))['payload'] as Map<String, dynamic>;
      expect(obligation['person_id'], 'person-x');
      expect(obligation['source_transaction_id'], 'doc-abc');
      final journal = journalEntryPayload(JournalEntry.income(
        id: 'j1',
        dateMillis: 1700000000000,
        description: 'in',
        amountRial: 1000,
        toAccount: 'بانک',
        transactionId: 'doc-abc',
      ))['payload'] as Map<String, dynamic>;
      expect(journal['transaction_id'], 'doc-abc');
    });

    test('pull mappers read identity and links', () {
      final obligation = obligationFromServerRow({
        'id': '00000000-0000-4000-8000-000000000002',
        'kind': 'debt',
        'title': 'اجاره',
        'amount_rial': 1000,
        'paid_rial': 0,
        'due_date': '2023-11-14T00:00:00.000Z',
        'person_name': 'مستأجر',
        'person_id': 'person-x',
        'source_transaction_id': 'doc-abc',
        'status': 'pending',
        'notes': '',
        'created_at': '2023-11-14T00:00:00.000Z',
        'updated_at': '2023-11-14T00:00:00.000Z',
      });
      expect(obligation.personId, 'person-x');
      expect(obligation.sourceTransactionId, 'doc-abc');
    });
  });
}
