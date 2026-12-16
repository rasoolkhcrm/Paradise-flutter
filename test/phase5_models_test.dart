// Phase 5 core tests: accounting core, commission, debt settlement,
// trash/purge, Toman display, property pricing and validation, deal
// completion rules, TGJU parsing, Jalali month ranges (R-015, R-016,
// R-009, R-010; old R-010, R-047, R-083, R-097, R-103, R-153, R-169,
// R-170, R-036).
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:test/test.dart';

PropertyFile _property({int? total, int? perMetre, double? area}) {
  return PropertyFile(
    id: 'p1',
    code: '123456',
    type: 'apartment',
    purpose: 'sale',
    areaSqm: area,
    totalPriceRial: total,
    pricePerMetreRial: perMetre,
  );
}

Deal _deal(
    {int total = 100000000, List<CommissionReceipt> receipts = const []}) {
  return Deal(
    id: 'd1',
    propertyId: 'p1',
    propertyCode: '123456',
    kind: 'sell',
    finalPriceRial: 10000000000,
    totalCommissionRial: total,
    receipts: receipts,
  );
}

void main() {
  group('money display (binding rule)', () {
    test('Toman truncates toward zero, never rounds', () {
      expect(formatToman(21775398), '۲٬۱۷۷٬۵۳۹');
      expect(formatToman(21775399), '۲٬۱۷۷٬۵۳۹');
      expect(formatToman(-5), '۰');
      expect(formatToman(-25), '\u200e−۲');
      expect(formatToman(0), '۰');
    });

    test('Toman input parses Persian digits and multiplies by 10', () {
      expect(parseTomanInput('۱۲٬۳۴۵'), 123450);
      expect(parseTomanInput('100'), 1000);
      expect(parseTomanInput('abc'), isNull);
      expect(parseTomanInput('-5'), isNull);
      expect(parseTomanInput(''), isNull);
    });

    test('Toman input rejects zero and overflow (audit A-06)', () {
      expect(parseTomanInput('0'), isNull);
      expect(parseTomanInput('۰'), isNull);
      expect(parseTomanInput('000'), isNull);
      // x10 would wrap past the 64-bit range: rejected, never a
      // negative Rial.
      expect(parseTomanInput('922337203685477581'), isNull);
      expect(parseTomanInput('99999999999999999999999999'), isNull);
      expect(parseTomanInput('922337203685477580'), 9223372036854775800);
      expect(parseTomanInput('1.5'), isNull);
      expect(parseTomanInput('+5'), isNull);
    });

    test('quantity input rejects Infinity/NaN/zero/negative (A-06)', () {
      expect(parseQuantityInput('10'), 10);
      expect(parseQuantityInput('۲٫۵'), 2.5);
      expect(parseQuantityInput('۱٬۲۵۰'), 1250);
      expect(parseQuantityInput('1,250.5'), 1250.5);
      expect(parseQuantityInput('Infinity'), isNull);
      expect(parseQuantityInput('-Infinity'), isNull);
      expect(parseQuantityInput('NaN'), isNull);
      expect(parseQuantityInput('1e999'), isNull);
      expect(parseQuantityInput('1e5'), isNull);
      expect(parseQuantityInput('0'), isNull);
      expect(parseQuantityInput('0.0'), isNull);
      expect(parseQuantityInput('-3'), isNull);
      expect(parseQuantityInput(''), isNull);
      expect(parseQuantityInput('abc'), isNull);
      expect(parseQuantityInput('9999999999999999'), isNull);
    });
  });

  group('double-entry journal (old R-010)', () {
    test('income and expense entries balance', () {
      final income = JournalEntry.income(
        id: 'j1',
        dateMillis: 1000,
        description: 'commission',
        amountRial: 5000000,
        toAccount: 'bank-tejarat',
      );
      expect(income.isBalanced, isTrue);
      expect(income.totalDebits, income.totalCredits);
      final expense = JournalEntry.expense(
        id: 'j2',
        dateMillis: 1000,
        description: 'office rent',
        amountRial: 2000000,
        fromAccount: 'bank-tejarat',
      );
      expect(expense.isBalanced, isTrue);
    });

    test('transfer between own accounts is neither income nor expense', () {
      final transfer = JournalEntry.transfer(
        id: 'j3',
        dateMillis: 1000,
        description: 'move to savings',
        amountRial: 10000000,
        fromAccount: 'bank-tejarat',
        toAccount: 'bank-mellat',
      );
      expect(transfer.kind, 'transfer');
      expect(transfer.isBalanced, isTrue);
      final report = cashFlowReport([transfer], 0, 9999999999999);
      expect(report.incomeRial, 0);
      expect(report.expenseRial, 0);
      expect(report.netRial, 0);
    });

    test('unbalanced entries are rejected', () {
      final bad = JournalEntry(
        id: 'j4',
        dateMillis: 1000,
        description: 'bad',
        kind: 'expense',
        lines: [JournalLine(account: 'expense', debitRial: 100)],
      );
      expect(bad.isBalanced, isFalse);
      final bothSides = JournalEntry(
        id: 'j5',
        dateMillis: 1000,
        description: 'bad',
        kind: 'expense',
        lines: [
          JournalLine(account: 'a', debitRial: 100, creditRial: 100),
          JournalLine(account: 'b', creditRial: 100),
        ],
      );
      expect(bothSides.isBalanced, isFalse);
    });

    test('cash-flow report sums income and expense in a range', () {
      final entries = [
        JournalEntry.income(
          id: 'a',
          dateMillis: 1000,
          description: 'in',
          amountRial: 7000000,
          toAccount: 'bank',
        ),
        JournalEntry.expense(
          id: 'b',
          dateMillis: 2000,
          description: 'out',
          amountRial: 3000000,
          fromAccount: 'bank',
        ),
        JournalEntry.income(
          id: 'c',
          dateMillis: 99999999999999,
          description: 'later',
          amountRial: 9000000,
          toAccount: 'bank',
        ),
      ];
      final report = cashFlowReport(entries, 0, 10000);
      expect(report.incomeRial, 7000000);
      expect(report.expenseRial, 3000000);
      expect(report.netRial, 4000000);
    });
  });

  group('commission split and deal completion (old R-097, R-169)', () {
    test('half split is exact, odd Rial goes to the second half', () {
      expect(_deal(total: 100000001).commissionSplit(), (50000000, 50000001));
      expect(_deal(total: 100000000).commissionSplit(), (50000000, 50000000));
    });

    test('partial commission leaves a remainder; full receipt completes', () {
      final deal = _deal(receipts: [
        CommissionReceipt(id: 'r1', amountRial: 40000000, dateMillis: 1),
      ]);
      expect(deal.receivedCommissionRial, 40000000);
      expect(deal.remainingCommissionRial, 60000000);
      expect(deal.canComplete, isFalse);
      expect(deal.canAddReceipt(60000001), isFalse);
      expect(deal.canAddReceipt(60000000), isTrue);
      final full = _deal(receipts: [
        CommissionReceipt(id: 'r1', amountRial: 40000000, dateMillis: 1),
        CommissionReceipt(id: 'r2', amountRial: 60000000, dateMillis: 2),
      ]);
      expect(full.remainingCommissionRial, 0);
      expect(full.canComplete, isTrue);
    });

    test('a cancelled or draft deal cannot complete', () {
      final cancelled = _deal().copyWith(status: 'cancelled');
      expect(cancelled.canComplete, isFalse);
    });

    test('commission report totals received and remaining', () {
      final report = commissionReport([
        _deal(receipts: [
          CommissionReceipt(id: 'r1', amountRial: 40000000, dateMillis: 1),
        ]),
        _deal(total: 50000000),
      ]);
      expect(report.totalRial, 150000000);
      expect(report.receivedRial, 40000000);
      expect(report.remainingRial, 110000000);
    });
  });

  group('debt settlement (old R-153)', () {
    test('partial settlement leaves a live remaining balance', () {
      final debt = Obligation(
        id: 'o1',
        kind: 'debt',
        title: 'loan',
        amountRial: 100000000,
        dueDateMillis: 2000000000000,
      );
      final after = debt.settle(30000000, 1000);
      expect(after.paidRial, 30000000);
      expect(after.remainingRial, 70000000);
      expect(after.status, 'partial');
      expect(after.isSettled, isFalse);
      final done = after.settle(70000000, 2000);
      expect(done.isSettled, isTrue);
      expect(done.status, 'settled');
    });

    test('overpayment and non-positive settlement throw', () {
      final debt = Obligation(
        id: 'o1',
        kind: 'debt',
        title: 'loan',
        amountRial: 1000,
        dueDateMillis: 2000000000000,
      );
      expect(() => debt.settle(1001, 1), throwsArgumentError);
      expect(() => debt.settle(0, 1), throwsArgumentError);
    });

    test('due alerts: cheques at 3 days, others at 7 days', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      const day = 24 * 60 * 60 * 1000;
      final cheque = Obligation(
        id: 'c1',
        kind: 'cheque',
        title: 'cheque',
        amountRial: 1000,
        dueDateMillis: now + 2 * day,
      );
      final debt = Obligation(
        id: 'd1',
        kind: 'debt',
        title: 'debt',
        amountRial: 1000,
        dueDateMillis: now + 6 * day,
      );
      final far = Obligation(
        id: 'f1',
        kind: 'debt',
        title: 'far',
        amountRial: 1000,
        dueDateMillis: now + 30 * day,
      );
      expect(cheque.needsAlert, isTrue);
      expect(debt.needsAlert, isTrue);
      expect(far.needsAlert, isFalse);
      expect(
        upcomingDues([far, cheque, debt], now).map((o) => o.id).toList(),
        ['c1', 'd1', 'f1'],
      );
    });
  });

  group('property pricing and validation (old R-039, R-083)', () {
    test('two-way price: per-metre and total recompute from area', () {
      expect(PropertyFile.totalFromPerMetre(1000000, 120), 120000000);
      expect(PropertyFile.perMetreFromTotal(120000000, 120), 1000000);
      expect(PropertyFile.totalFromPerMetre(1000000, null), isNull);
      expect(PropertyFile.perMetreFromTotal(120000000, 0), isNull);
    });

    test('all fields optional: an empty form validates', () {
      expect(_property().validate(), isEmpty);
    });

    test('impossible values are rejected', () {
      final bad = PropertyFile(
        id: 'p',
        code: '1',
        type: 'apartment',
        purpose: 'sale',
        areaSqm: -5,
        latitude: 200,
        totalPriceRial: -1,
      );
      expect(bad.validate(), containsAll(['area', 'latitude', 'totalPrice']));
    });

    test('file code is a random 6-digit number', () {
      final code = randomFileCode();
      expect(RegExp(r'^\d{6}$').hasMatch(code), isTrue);
    });

    test('customer preview never leaks owner, code, street or coordinates', () {
      final file = PropertyFile(
        id: 'p',
        code: '654321',
        type: 'apartment',
        purpose: 'sale',
        address: 'No 12, Main Street',
        ownerName: 'Ali',
        ownerPhone: '09123456789',
        latitude: 38.1,
        longitude: 48.2,
        status: 'available',
      );
      final preview = file.toPublicJson();
      expect(preview.containsKey('ownerName'), isFalse);
      expect(preview.containsKey('ownerPhone'), isFalse);
      expect(preview.containsKey('code'), isFalse);
      expect(preview.containsKey('address'), isFalse);
      expect(preview.containsKey('latitude'), isFalse);
      expect(preview.containsKey('status'), isFalse);
      expect(preview['city'], 'سرعین');
      expect(preview['province'], 'اردبیل');
    });

    test('list filter: sale/rent tabs and Persian-aware search', () {
      final files = [
        _property(total: 1).copyWith(purpose: 'sale', title: 'آپارتمان سرعین'),
        _property(total: 2)
            .copyWith(purpose: 'rent', title: 'ویلا', city: 'اردبیل'),
      ];
      expect(filterProperties(files, 'sale', '').length, 1);
      expect(filterProperties(files, 'all', 'آپارتمان').length, 1);
      expect(filterProperties(files, 'all', 'سرعين').length, 1);
    });
  });

  group('photo validation (old R-136)', () {
    test('JPEG, PNG and WebP pass; other bytes fail', () {
      expect(isSupportedImageBytes([0xFF, 0xD8, 0xFF, 0xE0]), isTrue);
      expect(
        isSupportedImageBytes(
          [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        ),
        isTrue,
      );
      expect(
        isSupportedImageBytes([
          0x52,
          0x49,
          0x46,
          0x46,
          0,
          0,
          0,
          0,
          0x57,
          0x45,
          0x42,
          0x50,
        ]),
        isTrue,
      );
      expect(isSupportedImageBytes([0x25, 0x50, 0x44, 0x46]), isFalse);
      expect(isSupportedImageBytes([]), isFalse);
    });
  });

  group('personal assets (old R-035, R-065, R-067, R-182)', () {
    test('live price wins; purchase price is the offline fallback', () {
      final gold = PersonalAsset(
        id: 'a1',
        kind: 'gold',
        name: 'طلای ۱۸ عیار',
        amount: 10,
        unit: 'gram',
        purchasePriceRial: 100000000,
        rateKey: 'geram18',
      );
      expect(gold.currentValueRial(120000000), 1200000000);
      expect(gold.currentValueRial(null), 1000000000);
      expect(gold.purchaseValueRial(), 1000000000);
      final unknown = PersonalAsset(
        id: 'a2',
        kind: 'other',
        name: 'watch',
        amount: 1,
      );
      expect(unknown.currentValueRial(null), isNull);
    });
  });

  group('trash and purge (old R-047)', () {
    test('deleted records purge after one month, not before', () {
      const now = 2000000000000;
      expect(trashIsPurgeable(now - 29 * 24 * 60 * 60 * 1000, now), isFalse);
      expect(trashIsPurgeable(now - 31 * 24 * 60 * 60 * 1000, now), isTrue);
    });

    test(
        'store: delete moves to trash, restore brings it back, purge removes old trash',
        () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final file = _property(total: 1000);
      await store.upsertProperty(file);
      expect((await store.loadProperties()).length, 1);
      await store.deleteProperty(file, 'sold elsewhere');
      expect(await store.loadProperties(), isEmpty);
      final trash = await store.loadTrash();
      expect(trash.length, 1);
      expect(trash.first.reason, 'sold elsewhere');
      expect(await store.restoreTrash(trash.first.id), isTrue);
      expect((await store.loadProperties()).length, 1);
      expect(await store.loadTrash(), isEmpty);
      // Unbalanced journal entries are refused.
      final bad = JournalEntry(
        id: 'bad',
        dateMillis: 1,
        description: 'bad',
        kind: 'expense',
        lines: [JournalLine(account: 'x', debitRial: 5)],
      );
      expect(await store.addJournalEntry(bad), isFalse);
      expect(await store.loadJournal(), isEmpty);
      // Purge: old trash goes, fresh trash stays.
      await store.deleteProperty(file, 'again');
      final old = (await store.loadTrash()).first;
      final aged = TrashRecord(
        id: old.id,
        kind: old.kind,
        entityId: old.entityId,
        data: old.data,
        deletedAtMillis:
            DateTime.now().millisecondsSinceEpoch - 40 * 24 * 60 * 60 * 1000,
        reason: old.reason,
      );
      await store.saveTrash([aged]);
      expect(await store.purgeExpired(), 1);
      expect(await store.loadTrash(), isEmpty);
    });
  });

  group('TGJU parsing (old R-036, R-006)', () {
    test('parses the feed verbatim: Rial prices with commas and Persian digits',
        () {
      final quotes = parseTgjuFeed({
        'current': {
          'price_dollar_rl': {'p': '۲٬۹۱۱٬۰۰۰', 'ts': '2026-12-09 19:59:56'},
          'geram18': {'p': '263,428,000', 'ts': '2026-12-09 19:59:49'},
          'sekee': {'p': 'not a number', 'ts': ''},
        },
      }, [
        'price_dollar_rl',
        'geram18',
        'sekee',
        'missing'
      ]);
      expect(quotes['price_dollar_rl']!.priceRial, 2911000);
      expect(quotes['geram18']!.priceRial, 263428000);
      expect(quotes.containsKey('sekee'), isFalse);
      expect(quotes.containsKey('missing'), isFalse);
      expect(quotes['price_dollar_rl']!.quotedAt, '2026-12-09 19:59:56');
    });
  });

  group('sync payloads (D-023)', () {
    test('property and journal payloads carry stable uuids and Rial amounts',
        () {
      final entry = propertyPayload(_property(total: 120000000, area: 120));
      expect(entry['entity'], 'property');
      expect(entry['entity_id'], entry['payload']['id']);
      expect(entry['payload']['total_price_rial'], 120000000);
      expect(entry['payload']['code'], '123456');
      final journal = journalEntryPayload(
        JournalEntry.income(
          id: 'j1',
          dateMillis: 1000,
          description: 'in',
          amountRial: 5000000,
          toAccount: 'bank',
        ),
      );
      expect(journal['entity'], 'journal_entry');
      expect(journal['payload']['kind'], 'income');
      expect(
        (journal['payload']['lines'] as List).length,
        2,
      );
      final deal = dealPayload(_deal());
      expect(deal['payload']['property_id'], isNotNull);
      final trash = trashRecordPayload(
        TrashRecord(
          id: 't1',
          kind: 'property',
          entityId: 'p1',
          data: {'id': 'p1'},
          deletedAtMillis: 1000,
        ),
      );
      expect(trash['entity'], 'trash_record');
    });
  });

  group('Jalali month ranges (old R-049, R-170)', () {
    test('2026-12-10 is 19 Azar 1405 and the month range is consistent', () {
      final j = toJalali(2026, 12, 10);
      expect((j.jy, j.jm, j.jd), (1405, 9, 19));
      final range = jalaliMonthRange(1405, 9);
      final start = DateTime.fromMillisecondsSinceEpoch(range.startMillis);
      expect((start.year, start.month, start.day), (2026, 11, 22));
      final end = DateTime.fromMillisecondsSinceEpoch(range.endMillis);
      expect((end.year, end.month, end.day), (2026, 12, 22));
      expect(range.endMillis - range.startMillis, 30 * 24 * 60 * 60 * 1000);
      expect(jalaliMonthLength(1405, 12), 29);
      expect(jalaliMonthLength(1403, 12), 30);
    });
  });
}
