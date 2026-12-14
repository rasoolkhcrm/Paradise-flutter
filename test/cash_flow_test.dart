// R-349 regression tests: the dashboard cash flow counts real
// bank transactions over the last 30 days, historical ones
// included, own transfers and adjustments excluded.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/cash_flow.dart';
import 'package:paradise/accounting/ledger_store.dart';

LedgerDocument _tx(
  String id,
  int amountRial,
  int atMillis, {
  String kind = 'transaction',
  bool ownTransfer = false,
  bool smsDated = true,
}) {
  return LedgerDocument(
    id: id,
    accountId: 'acc-1',
    kind: kind,
    amountRial: amountRial,
    smsDateMillis: smsDated ? atMillis : null,
    description: 'Bank SMS',
    createdAtMillis: atMillis,
    isOwnTransfer: ownTransfer,
  );
}

void main() {
  // Pinned "today": 2026-12-14 13:40 local. The current window
  // is 2026-11-15 .. 2026-12-14 inclusive; the previous window
  // is 2026-10-16 .. 2026-11-14 inclusive.
  final today = DateTime(2026, 12, 14, 13, 40);
  final window = lastDaysWindow(today);
  final prevWindow = lastDaysWindow(today, offsetDays: 30);

  test('window boundaries are whole local days ending today', () {
    expect(
      window.startMillis,
      DateTime(2026, 11, 15).millisecondsSinceEpoch,
    );
    expect(
      window.endMillis,
      DateTime(2026, 12, 15).millisecondsSinceEpoch,
    );
    expect(prevWindow.endMillis, window.startMillis);
    expect(
      prevWindow.startMillis,
      DateTime(2026, 10, 16).millisecondsSinceEpoch,
    );
  });

  test(
      'current-month historical and post-install transactions '
      'both count; boundaries are exact', () {
    final docs = [
      // First instant of the window: counts.
      _tx('first', 100000000, window.startMillis),
      // Historical (pre-install) but inside the window: counts.
      _tx(
        'historical',
        300000000,
        DateTime(2026, 12, 5).millisecondsSinceEpoch,
      ),
      // Post-install expense today: counts.
      _tx('today-out', -100000000, today.millisecondsSinceEpoch),
      // Last instant of the window: counts.
      _tx('last', 50000000, window.endMillis - 1),
      // Tomorrow and the day before the window: excluded.
      _tx('tomorrow', 999000000, window.endMillis),
      _tx('before', 888000000, window.startMillis - 1),
    ];
    final flow = transactionCashFlow(
      docs,
      window.startMillis,
      window.endMillis,
    );
    expect(flow.incomeRial, 450000000);
    expect(flow.expenseRial, 100000000);
    expect(flow.netRial, 350000000);
  });

  test('previous 30 days feed the comparison percent', () {
    final docs = [
      _tx(
        'prev-in',
        400000000,
        DateTime(2026, 11, 10).millisecondsSinceEpoch,
      ),
      _tx(
        'prev-out',
        -250000000,
        DateTime(2026, 11, 14, 23, 59).millisecondsSinceEpoch,
      ),
      _tx(
        'cur-in',
        500000000,
        DateTime(2026, 12, 2).millisecondsSinceEpoch,
      ),
      _tx(
        'cur-out',
        -200000000,
        DateTime(2026, 12, 8).millisecondsSinceEpoch,
      ),
    ];
    final current = transactionCashFlow(
      docs,
      window.startMillis,
      window.endMillis,
    );
    final previous = transactionCashFlow(
      docs,
      prevWindow.startMillis,
      prevWindow.endMillis,
    );
    expect(previous.incomeRial, 400000000);
    expect(previous.expenseRial, 250000000);
    // The dashboard's percent change: +25% income, -20% expense.
    expect(
      (current.incomeRial - previous.incomeRial) / previous.incomeRial * 100,
      25,
    );
    expect(
      (current.expenseRial - previous.expenseRial) / previous.expenseRial * 100,
      -20,
    );
  });

  test(
      'own transfers and adjustments never count; manual '
      'transactions date by creation time', () {
    final at = DateTime(2026, 12, 10).millisecondsSinceEpoch;
    final docs = [
      _tx('own-in', 1000000000, at, ownTransfer: true),
      _tx('own-out', -1000000000, at, ownTransfer: true),
      _tx('adjustment', 777000000, at, kind: 'adjustment'),
      _tx('manual', 60000000, at, smsDated: false),
      _tx('real-out', -40000000, at),
    ];
    final flow = transactionCashFlow(
      docs,
      window.startMillis,
      window.endMillis,
    );
    expect(flow.incomeRial, 60000000);
    expect(flow.expenseRial, 40000000);
    expect(flow.netRial, 20000000);
  });

  test('cumulative series spans 30 days and ends at the totals', () {
    final docs = [
      _tx(
        'early',
        100000000,
        DateTime(2026, 11, 20).millisecondsSinceEpoch,
      ),
      _tx(
        'late-out',
        -30000000,
        DateTime(2026, 12, 14, 9).millisecondsSinceEpoch,
      ),
    ];
    final days = cumulativeDailyCashFlow(docs, today);
    expect(days, hasLength(30));
    expect(
      days.first.dayStartMillis,
      DateTime(2026, 11, 15).millisecondsSinceEpoch,
    );
    expect(
      days.last.dayStartMillis,
      DateTime(2026, 12, 14).millisecondsSinceEpoch,
    );
    // Flat until the first transaction day, then it moves: the
    // series is not flat overall.
    expect(days.first.incomeRial, 0);
    expect(days.last.incomeRial, 100000000);
    expect(days.last.expenseRial, 30000000);
    final totals = transactionCashFlow(
      docs,
      window.startMillis,
      window.endMillis,
    );
    expect(days.last.incomeRial, totals.incomeRial);
    expect(days.last.expenseRial, totals.expenseRial);
  });

  test('empty window is an honest flat zero series', () {
    final days = cumulativeDailyCashFlow(const [], today);
    expect(days, hasLength(30));
    expect(
      days.every((d) => d.incomeRial == 0 && d.expenseRial == 0),
      isTrue,
    );
  });
}
