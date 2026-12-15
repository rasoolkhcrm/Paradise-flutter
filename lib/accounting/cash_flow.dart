// Cash-flow aggregation over ledger bank transactions (R-349).
//
// The dashboard hero chart and its income/expense totals describe
// real money movement on the owner's bank accounts, so they are
// built from ledger transaction documents — SMS-detected and
// hand-entered alike — including historical pre-install
// transactions already scanned from the inbox. Historical
// transactions count here as the real cash flow they are; the
// reason rule is separate and unchanged (R-248: they never ask
// for a reason and never count as new). The manual accounting
// journal is a different book and feeds the Reports page only
// (R-170); it never feeds this chart, which is why the chart
// used to show zeros despite bank activity.
//
// Counting rules:
// - only kind 'transaction' documents; 'adjustment' documents
//   (bank-wins balance corrections) are never income or expense;
// - own transfers are excluded from both sides (R-118): the
//   money never left the owner's pocket;
// - rejected transactions are excluded (audit F-09): the owner
//   said not-mine/false, so they are not income or expense on
//   any surface — the shared [countsAsIncomeExpense] decides;
// - a transaction is dated by its SMS date, falling back to its
//   creation time for hand-entered ones;
// - income is the sum of positive amounts, expense the sum of
//   the absolute value of negative amounts, all in Rial.
library;

import 'package:paradise/accounting/ledger_store.dart';

/// Income/expense/net totals in Rial over one window.
typedef CashFlowTotals = ({int incomeRial, int expenseRial, int netRial});

/// Cumulative income/expense at the end of one local calendar
/// day, identified by the day's local start instant.
typedef CashFlowDay = ({
  int dayStartMillis,
  int incomeRial,
  int expenseRial,
});

/// The rolling window of the last [days] local calendar days
/// ending today, shifted back by [offsetDays] whole days (the
/// previous window is the same length with offsetDays == days).
/// The window is [startMillis, endMillis): it starts at local
/// midnight [days] - 1 days before today and ends at local
/// midnight tomorrow, so today's transactions all count.
({int startMillis, int endMillis}) lastDaysWindow(
  DateTime today, {
  int days = 30,
  int offsetDays = 0,
}) {
  final startDay = DateTime(
    today.year,
    today.month,
    today.day - (days - 1) - offsetDays,
  );
  final endDay = DateTime(
    today.year,
    today.month,
    today.day + 1 - offsetDays,
  );
  return (
    startMillis: startDay.millisecondsSinceEpoch,
    endMillis: endDay.millisecondsSinceEpoch,
  );
}

/// Income/expense totals of the bank transactions dated inside
/// [startMillis, endMillis).
CashFlowTotals transactionCashFlow(
  List<LedgerDocument> documents,
  int startMillis,
  int endMillis,
) {
  var income = 0;
  var expense = 0;
  for (final doc in documents) {
    if (!_counts(doc)) continue;
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    if (millis < startMillis || millis >= endMillis) continue;
    if (doc.amountRial > 0) {
      income += doc.amountRial;
    } else if (doc.amountRial < 0) {
      expense += -doc.amountRial;
    }
  }
  return (incomeRial: income, expenseRial: expense, netRial: income - expense);
}

/// Cumulative daily income/expense over the last [days] local
/// calendar days ending today, oldest first. A window with no
/// transactions is a flat zero series — rendered honestly, never
/// a fake curve.
List<CashFlowDay> cumulativeDailyCashFlow(
  List<LedgerDocument> documents,
  DateTime today, {
  int days = 30,
}) {
  // Single pass (R-365): bucket each document into its day once
  // instead of rescanning all documents for every day
  // (30 x N per dashboard build before).
  final dayStarts = <int>[
    for (var back = days - 1; back >= 0; back--)
      DateTime(today.year, today.month, today.day - back)
          .millisecondsSinceEpoch,
  ];
  final windowEnd =
      DateTime(today.year, today.month, today.day + 1).millisecondsSinceEpoch;
  final dailyIncome = List<int>.filled(days, 0);
  final dailyExpense = List<int>.filled(days, 0);
  for (final doc in documents) {
    if (!_counts(doc)) continue;
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    if (millis < dayStarts.first || millis >= windowEnd) continue;
    // Binary search: last day start <= millis.
    var lo = 0;
    var hi = days - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (dayStarts[mid] <= millis) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    if (doc.amountRial > 0) {
      dailyIncome[lo] += doc.amountRial;
    } else if (doc.amountRial < 0) {
      dailyExpense[lo] += -doc.amountRial;
    }
  }
  final series = <CashFlowDay>[];
  var income = 0;
  var expense = 0;
  for (var i = 0; i < days; i++) {
    income += dailyIncome[i];
    expense += dailyExpense[i];
    series.add((
      dayStartMillis: dayStarts[i],
      incomeRial: income,
      expenseRial: expense,
    ));
  }
  return series;
}

bool _counts(LedgerDocument doc) => countsAsIncomeExpense(doc);
