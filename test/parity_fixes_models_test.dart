// Parity re-audit fixes (R-042, R-043, R-045, R-091, R-102, R-103,
// R-128, R-131, R-152, R-159/R-160 excluded — see below, R-165,
// R-170, R-176, R-177, R-178): property filters, obligation
// due-range + settlement history + per-kind fields, per-account
// cash flow + custom report range, deal-form date + reverse
// commission link + editable draft total, reason-sheet links,
// deal-card dates, aged-photo retention.
import 'package:test/test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/storage/photo_cleanup.dart';

PropertyFile _file({
  String id = 'p1',
  String type = 'apartment',
  String purpose = 'sale',
  String status = 'available',
  String landKind = '',
  String apartmentScope = '',
  String title = '',
}) {
  return PropertyFile(
    id: id,
    code: '123456',
    type: type,
    purpose: purpose,
    title: title,
    landKind: landKind,
    apartmentScope: apartmentScope,
    status: status,
  );
}

Obligation _obligation({
  String id = 'o1',
  String kind = 'cheque',
  int amountRial = 10000000,
  int paidRial = 0,
  required int dueDateMillis,
  String status = 'pending',
}) {
  return Obligation(
    id: id,
    kind: kind,
    title: 'test',
    amountRial: amountRial,
    paidRial: paidRial,
    dueDateMillis: dueDateMillis,
    status: status,
  );
}

LedgerDocument _doc({
  String id = 'tx1',
  int amountRial = 50000000,
  String kind = 'transaction',
  String source = 'sms',
  String reason = '',
  String dealId = '',
  bool rejected = false,
  bool isOwnTransfer = false,
}) {
  return LedgerDocument(
    id: id,
    accountId: 'acc1',
    kind: kind,
    amountRial: amountRial,
    description: 'بانک تجارت',
    createdAtMillis: 1700000000000,
    smsDateMillis: 1700000000000,
    reason: reason,
    source: source,
    dealId: dealId,
    rejected: rejected,
    isOwnTransfer: isOwnTransfer,
  );
}

void main() {
  group('R-176 filterProperties type + status', () {
    final files = [
      _file(id: 'p1', type: 'land', status: 'available'),
      _file(id: 'p2', type: 'apartment', status: 'sold', purpose: 'sale'),
      _file(id: 'p3', type: 'shop', status: 'available', purpose: 'rent'),
    ];

    test('type filter narrows to one kind', () {
      expect(filterProperties(files, 'all', '', type: 'land').length, 1);
      expect(
        filterProperties(files, 'all', '', type: 'land').single.id,
        'p1',
      );
      expect(filterProperties(files, 'all', '', type: 'shop').length, 1);
    });

    test('status filter narrows to one status', () {
      final sold = filterProperties(files, 'all', '', status: 'sold');
      expect(sold.length, 1);
      expect(sold.single.id, 'p2');
    });

    test('type + status + purpose compose', () {
      expect(
        filterProperties(
          files,
          'rent',
          '',
          type: 'shop',
          status: 'available',
        ).length,
        1,
      );
      expect(
        filterProperties(
          files,
          'sale',
          '',
          type: 'shop',
          status: 'available',
        ),
        isEmpty,
      );
    });

    test('defaults keep the old behaviour', () {
      expect(filterProperties(files, 'all', '').length, 3);
      expect(filterProperties(files, 'sale', '').length, 2);
    });
  });

  group('R-152 obligation per-kind fields', () {
    test('cheque number, bank and installment count round-trip', () {
      final cheque = Obligation(
        id: 'o1',
        kind: 'cheque',
        title: 'چک',
        amountRial: 1000,
        dueDateMillis: 1,
        chequeNumber: '12345',
        bankName: 'تجارت',
      );
      final restored = Obligation.fromJson(cheque.toJson());
      expect(restored.chequeNumber, '12345');
      expect(restored.bankName, 'تجارت');

      final plan = Obligation(
        id: 'o2',
        kind: 'installment',
        title: 'قسط',
        amountRial: 1000,
        dueDateMillis: 1,
        installmentCount: 12,
      );
      expect(
        Obligation.fromJson(plan.toJson()).installmentCount,
        12,
      );
    });

    test('old JSON without the new fields still parses', () {
      final old = {
        'id': 'o9',
        'kind': 'debt',
        'title': 'قدیمی',
        'amountRial': 500,
        'dueDateMillis': 1,
      };
      final restored = Obligation.fromJson(old);
      expect(restored.chequeNumber, '');
      expect(restored.bankName, '');
      expect(restored.installmentCount, 0);
      expect(restored.settlements, isEmpty);
    });

    test('unset per-kind fields do not serialize', () {
      final json = _obligation(dueDateMillis: 1).toJson();
      expect(json.containsKey('chequeNumber'), isFalse);
      expect(json.containsKey('bankName'), isFalse);
      expect(json.containsKey('installmentCount'), isFalse);
      expect(json.containsKey('settlements'), isFalse);
    });
  });

  group('R-178 settlement history', () {
    test('each settle appends a dated record with the amount', () {
      final obligation = _obligation(
        dueDateMillis: 1,
        amountRial: 10000000,
      );
      final first = obligation.settle(4000000, 1700000000000);
      expect(first.settlements.length, 1);
      expect(first.settlements.single.amountRial, 4000000);
      expect(first.settlements.single.dateMillis, 1700000000000);
      expect(first.paidRial, 4000000);
      expect(first.status, 'partial');

      final second = first.settle(6000000, 1700100000000);
      expect(second.settlements.length, 2);
      expect(second.settlements.last.amountRial, 6000000);
      expect(second.isSettled, isTrue);
      expect(second.status, 'settled');
    });

    test('settlement history survives a JSON round trip', () {
      final settled = _obligation(dueDateMillis: 1)
          .settle(3000000, 1700000000000)
          .settle(7000000, 1700100000000);
      final restored = Obligation.fromJson(settled.toJson());
      expect(restored.settlements.length, 2);
      expect(restored.settlements.first.amountRial, 3000000);
      expect(restored.settlements.last.dateMillis, 1700100000000);
      expect(restored.paidRial, 10000000);
    });

    test('settle keeps per-kind fields and still rejects overpay', () {
      final cheque = Obligation(
        id: 'o1',
        kind: 'cheque',
        title: 'چک',
        amountRial: 1000,
        dueDateMillis: 1,
        chequeNumber: '99',
        bankName: 'ملی',
      );
      final settled = cheque.settle(1000, 5);
      expect(settled.chequeNumber, '99');
      expect(settled.bankName, 'ملی');
      expect(
        () => _obligation(dueDateMillis: 1, amountRial: 100).settle(101, 5),
        throwsArgumentError,
      );
    });
  });

  group('R-178 due-range filter', () {
    // 2026-12-10 15:30 local: Jalali 1405-09-19.
    final now = DateTime(2026, 12, 10, 15, 30).millisecondsSinceEpoch;
    final todayStart =
        DateTime(2026, 12, 10).millisecondsSinceEpoch;
    const day = 24 * 60 * 60 * 1000;

    test('today covers only today', () {
      final bounds = dueRangeBounds('today', now);
      expect(bounds.startMillis, todayStart);
      expect(bounds.endMillis, todayStart + day);
    });

    test('week covers today plus six days', () {
      final bounds = dueRangeBounds('week', now);
      expect(bounds.startMillis, todayStart);
      expect(bounds.endMillis, todayStart + 7 * day);
    });

    test('month covers the current Jalali month', () {
      final bounds = dueRangeBounds('month', now);
      expect(bounds.startMillis, jalaliToMillis(1405, 9, 1));
      expect(bounds.endMillis, jalaliToMillis(1405, 10, 1));
    });

    test('custom uses the caller range, all covers everything', () {
      final custom = dueRangeBounds(
        'custom',
        now,
        customStartMillis: 100,
        customEndMillis: 200,
      );
      expect((custom.startMillis, custom.endMillis), (100, 200));
      final all = dueRangeBounds('all', now);
      expect(all.startMillis, 0);
      expect(all.endMillis, greaterThan(now));
    });

    test('filter keeps only dues inside the range', () {
      final obligations = [
        _obligation(id: 'today', dueDateMillis: todayStart + 1000),
        _obligation(id: 'week', dueDateMillis: todayStart + 3 * day),
        _obligation(id: 'month', dueDateMillis: todayStart + 10 * day),
        _obligation(id: 'past', dueDateMillis: todayStart - day),
      ];
      expect(
        filterObligationsByDueRange(obligations, 'today', now)
            .map((o) => o.id),
        ['today'],
      );
      expect(
        filterObligationsByDueRange(obligations, 'week', now)
            .map((o) => o.id)
            .toSet(),
        {'today', 'week'},
      );
      expect(
        filterObligationsByDueRange(obligations, 'month', now)
            .map((o) => o.id)
            .toSet(),
        // The whole Jalali month, past days included: 'past' (Dec
        // 9) is still Azar.
        {'today', 'week', 'month', 'past'},
      );
      expect(
        filterObligationsByDueRange(obligations, 'all', now).length,
        4,
      );
    });
  });

  group('R-165 monthly total', () {
    test('sums open dues inside the current Jalali month only', () {
      // 2026-12-10: Jalali month Azar 1405 (2026-11-22..2026-12-22).
      final now = DateTime(2026, 12, 10).millisecondsSinceEpoch;
      final obligations = [
        _obligation(
          id: 'in',
          dueDateMillis: DateTime(2026, 12, 15).millisecondsSinceEpoch,
          amountRial: 1000000,
        ),
        _obligation(
          id: 'partial',
          dueDateMillis: DateTime(2026, 12, 20).millisecondsSinceEpoch,
          amountRial: 1000000,
          paidRial: 400000,
        ),
        _obligation(
          id: 'next-month',
          dueDateMillis: DateTime(2026, 12, 25).millisecondsSinceEpoch,
          amountRial: 9000000,
        ),
        _obligation(
          id: 'settled',
          dueDateMillis: DateTime(2026, 12, 12).millisecondsSinceEpoch,
          amountRial: 5000000,
          paidRial: 5000000,
          status: 'settled',
        ),
        _obligation(
          id: 'last-month',
          dueDateMillis: DateTime(2026, 11, 10).millisecondsSinceEpoch,
          amountRial: 7000000,
        ),
      ];
      // 'in' 1,000,000 + 'partial' 600,000 remaining; the rest are
      // out of the month or settled. (Dec 25 is Dey, not Azar.)
      expect(monthlyObligationsRemaining(obligations, now), 1600000);
      expect(
        monthlyObligationsRemaining(
          obligations,
          DateTime(2026, 11, 10).millisecondsSinceEpoch,
        ),
        7000000,
      );
      expect(
        monthlyObligationsRemaining(
          obligations,
          DateTime(2026, 12, 10).millisecondsSinceEpoch,
        ),
        1600000,
      );
      expect(
        monthlyObligationsRemaining(
          [],
          DateTime(2026, 12, 10).millisecondsSinceEpoch,
        ),
        0,
      );
    });
  });

  group('R-170 cash flow per bank account', () {
    test('breaks income and expense down by journal account', () {
      final entries = [
        JournalEntry.income(
          id: 'j1',
          dateMillis: 1000,
          description: 'commission',
          amountRial: 5000000,
          toAccount: 'bank-tejarat',
        ),
        JournalEntry.expense(
          id: 'j2',
          dateMillis: 2000,
          description: 'office',
          amountRial: 2000000,
          fromAccount: 'bank-tejarat',
        ),
        JournalEntry.income(
          id: 'j3',
          dateMillis: 3000,
          description: 'rent',
          amountRial: 3000000,
          toAccount: 'bank-melli',
        ),
        JournalEntry.transfer(
          id: 'j4',
          dateMillis: 4000,
          description: 'move',
          amountRial: 9000000,
          fromAccount: 'bank-tejarat',
          toAccount: 'bank-melli',
        ),
        JournalEntry.income(
          id: 'j5',
          dateMillis: 999999999,
          description: 'too late',
          amountRial: 1000000,
          toAccount: 'bank-tejarat',
        ),
      ];
      final byAccount = cashFlowReportByAccount(entries, 0, 10000);
      expect(byAccount.length, 2);
      expect(byAccount['bank-tejarat']!.incomeRial, 5000000);
      expect(byAccount['bank-tejarat']!.expenseRial, 2000000);
      expect(byAccount['bank-tejarat']!.netRial, 3000000);
      expect(byAccount['bank-melli']!.incomeRial, 3000000);
      expect(byAccount['bank-melli']!.expenseRial, 0);
      expect(byAccount['bank-melli']!.netRial, 3000000);
      // The per-account figures add back to the totals.
      final totals = cashFlowReport(entries, 0, 10000);
      expect(
        byAccount.values.fold(0, (s, v) => s + v.incomeRial),
        totals.incomeRial,
      );
      expect(
        byAccount.values.fold(0, (s, v) => s + v.expenseRial),
        totals.expenseRial,
      );
      expect(byAccount.containsKey('transfer'), isFalse);
    });
  });

  group('R-102 unlinked commission transactions', () {
    test('keeps only incoming, unlinked, accepted SMS transactions', () {
      final docs = [
        _doc(id: 'ok', reason: 'کمیسیون'),
        _doc(id: 'out', amountRial: -100),
        _doc(id: 'linked', dealId: 'deal-1'),
        _doc(id: 'rejected', rejected: true),
        _doc(id: 'own', isOwnTransfer: true),
        _doc(id: 'manual', source: 'manual'),
        _doc(id: 'adjustment', kind: 'adjustment'),
        _doc(id: 'no-reason'),
      ];
      final picked = unlinkedCommissionTransactions(docs);
      expect(picked.map((d) => d.id).toSet(), {'ok', 'no-reason'});
    });

    test('newest first', () {
      final dated = [
        LedgerDocument(
          id: 'old',
          accountId: 'acc1',
          kind: 'transaction',
          amountRial: 100,
          description: '',
          createdAtMillis: 1000,
          smsDateMillis: 1000,
        ),
        LedgerDocument(
          id: 'new',
          accountId: 'acc1',
          kind: 'transaction',
          amountRial: 100,
          description: '',
          createdAtMillis: 2000,
          smsDateMillis: 2000,
        ),
      ];
      expect(
        unlinkedCommissionTransactions(dated).map((d) => d.id),
        ['new', 'old'],
      );
    });

    test('store query reads through the backend', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.saveDocuments([
        _doc(id: 'tx1', reason: 'کمیسیون'),
        _doc(id: 'tx2', dealId: 'deal-1'),
      ]);
      final picked = await store.loadUnlinkedCommissionTransactions();
      expect(picked.map((d) => d.id), ['tx1']);
    });
  });

  group('R-045 aged deal photos', () {
    const day = 24 * 60 * 60 * 1000;
    final now = DateTime(2026, 12, 10).millisecondsSinceEpoch;
    final properties = [
      PropertyFile(
        id: 'p-old',
        code: '111111',
        type: 'apartment',
        purpose: 'sale',
        photoPaths: const ['/photos/old1.jpg', '/photos/old2.jpg'],
      ),
      PropertyFile(
        id: 'p-new',
        code: '222222',
        type: 'apartment',
        purpose: 'sale',
        photoPaths: const ['/photos/new1.jpg'],
      ),
      PropertyFile(
        id: 'p-open',
        code: '333333',
        type: 'apartment',
        purpose: 'sale',
        photoPaths: const ['/photos/open1.jpg'],
      ),
    ];
    final deals = [
      Deal(
        id: 'd-old',
        propertyId: 'p-old',
        propertyCode: '111111',
        kind: 'sell',
        finalPriceRial: 100,
        totalCommissionRial: 10,
        status: 'completed',
        completedAtMillis: now - 200 * day,
      ),
      Deal(
        id: 'd-new',
        propertyId: 'p-new',
        propertyCode: '222222',
        kind: 'sell',
        finalPriceRial: 100,
        totalCommissionRial: 10,
        status: 'completed',
        completedAtMillis: now - 10 * day,
      ),
      Deal(
        id: 'd-open',
        propertyId: 'p-open',
        propertyCode: '333333',
        kind: 'sell',
        finalPriceRial: 100,
        totalCommissionRial: 10,
        status: 'active',
        completedAtMillis: now - 200 * day,
      ),
    ];

    test('only photos of deals completed past retention qualify', () {
      final aged = findAgedDealPhotoPaths(
        deals: deals,
        properties: properties,
        nowMillis: now,
        retentionDays: 90,
      );
      expect(aged.map((a) => a.photoPath).toSet(), {
        '/photos/old1.jpg',
        '/photos/old2.jpg',
      });
      expect(aged.every((a) => a.propertyId == 'p-old'), isTrue);
    });

    test('retention 0 disables the rule entirely', () {
      expect(
        findAgedDealPhotoPaths(
          deals: deals,
          properties: properties,
          nowMillis: now,
          retentionDays: 0,
        ),
        isEmpty,
      );
    });

    test('a deal without a completion date never qualifies', () {
      final noDate = [
        Deal(
          id: 'd-nodate',
          propertyId: 'p-old',
          propertyCode: '111111',
          kind: 'sell',
          finalPriceRial: 100,
          totalCommissionRial: 10,
          status: 'completed',
        ),
      ];
      expect(
        findAgedDealPhotoPaths(
          deals: noDate,
          properties: properties,
          nowMillis: now,
          retentionDays: 30,
        ),
        isEmpty,
      );
    });
  });

  group('R-042 / R-103 deal form model support', () {
    test('Deal.copyWith can move the deal date', () {
      final deal = Deal(
        id: 'd1',
        propertyId: 'p1',
        propertyCode: '123456',
        kind: 'sell',
        finalPriceRial: 100,
        totalCommissionRial: 1000,
        createdAtMillis: 1000,
      );
      final moved = deal.copyWith(createdAtMillis: 2000);
      expect(moved.createdAtMillis, 2000);
      expect(moved.totalCommissionRial, 1000);
    });
  });
}
