// R-365: standard Android back model + cash-flow single-pass
// equivalence.
//
// Back: sub-page/dialog closes first; back on a main tab other
// than Home goes Home; back on Home asks once
// («برای خروج دوباره بک بزن»); a second press inside the
// window exits; after the window the next press asks again.
// ignore: deprecated_member_use -- matches the app-wide material import; CI info ceiling
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/cash_flow.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('standard back model: tab -> home -> ask -> exit',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    var exitCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') exitCalls++;
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    var fakeNow = DateTime(2026, 12, 15, 10);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        home: HomeShell(now: () => fakeNow),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('مجموع دارایی'), findsOneWidget);

    // Sub-page: back pops it, shell untouched (no exit ask).
    final shellContext = tester.element(find.byType(HomeShell));
    Navigator.of(shellContext).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('زیرصفحه')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('زیرصفحه'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('زیرصفحه'), findsNothing);
    expect(find.text('برای خروج دوباره بک بزن'), findsNothing);
    expect(exitCalls, 0);

    // Dialog: back closes it first.
    showDialog<void>(
      context: shellContext,
      builder: (_) => const AlertDialog(content: Text('گفتگو')),
    );
    await tester.pumpAndSettle();
    expect(find.text('گفتگو'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('گفتگو'), findsNothing);
    expect(exitCalls, 0);

    // Main tab other than Home: back goes Home, never exits.
    await tester.tap(find.text('دارایی‌ها').first);
    await tester.pumpAndSettle();
    expect(find.text('مجموع دارایی'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('مجموع دارایی'), findsOneWidget);
    expect(exitCalls, 0);

    // Home, first press: ask, do not exit.
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('برای خروج دوباره بک بزن'), findsOneWidget);
    expect(exitCalls, 0);

    // Window expires: next press asks again, still no exit.
    fakeNow = fakeNow.add(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 3));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('برای خروج دوباره بک بزن'), findsOneWidget);
    expect(exitCalls, 0);

    // Second press inside the window: exit.
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(exitCalls, 1);
  });

  test('cumulativeDailyCashFlow single pass matches per-day sums', () {
    LedgerDocument doc(int dayOffset, int amount) {
      final day = DateTime(2026, 12, 15 + dayOffset, 12);
      return LedgerDocument(
        id: 'd$dayOffset-$amount',
        accountId: 'a1',
        kind: 'transaction',
        description: 'test',
        amountRial: amount,
        createdAtMillis: day.millisecondsSinceEpoch,
        smsDateMillis: day.millisecondsSinceEpoch,
      );
    }

    final docs = [
      doc(0, 100),
      doc(0, -40),
      doc(-1, 50),
      doc(-29, 7),
      doc(-30, 999), // outside the 30-day window
      doc(1, 999), // future, outside
    ];
    final today = DateTime(2026, 12, 15);
    final series = cumulativeDailyCashFlow(docs, today);
    expect(series.length, 30);
    expect(series.first.incomeRial, 7);
    expect(series[28].incomeRial, 57);
    expect(series.last.incomeRial, 157);
    expect(series.last.expenseRial, 40);
    // Cross-check every day against the windowed totals.
    for (var i = 0; i < 30; i++) {
      final totals = transactionCashFlow(
        docs,
        series.first.dayStartMillis,
        series[i].dayStartMillis + 24 * 60 * 60 * 1000,
      );
      expect(series[i].incomeRial, totals.incomeRial, reason: 'day $i');
      expect(series[i].expenseRial, totals.expenseRial, reason: 'day $i');
    }
  });
}
