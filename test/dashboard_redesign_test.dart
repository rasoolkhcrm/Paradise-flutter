// Dashboard redesign tests (R-332 stage 3): the hero cash-flow
// chart scrub + legend isolation, the eye privacy toggle, the
// exact four quick tiles, and the reminder time-picker sheet.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime _today = DateTime(2026, 12, 12, 12);

Future<Phase5Store> _pumpDashboard(
  WidgetTester tester, {
  int? dollarRateRial,
}) async {
  SharedPreferences.setMockInitialValues({
    if (dollarRateRial != null)
      tgjuHistoryKey: jsonEncode([
        {
          'fetchedAtMillis': _today.millisecondsSinceEpoch,
          'quotes': {dollarRateKey: dollarRateRial},
        },
      ]),
  });
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(412, 915);
  addTearDown(tester.view.reset);
  final ledger = LedgerStore(backend: JsonStore());
  final store = Phase5Store(JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Blu',
      cardNumber: '6219861234567890',
      accountNumber: '0000055555',
      iban: '',
      balanceRial: 10000000000,
      id: 'acc-blu',
      lastSmsDateMillis: _today.millisecondsSinceEpoch,
    ),
  ]);
  final pendingAt = DateTime(2026, 12, 11, 20, 58).millisecondsSinceEpoch;
  await ledger.enqueuePendingReason('doc-pending');
  await ledger.recordInstallMomentIfAbsent(
    nowMillis: pendingAt - 60000,
  );
  // Bank transactions feed the hero cash flow (R-349): the last
  // 30 days against the 30 days before them. Today is pinned to
  // 2026-12-12, so the current window starts 2026-11-13 and the
  // previous one ends 2026-11-12.
  LedgerDocument tx(String id, int amountRial, DateTime at) => LedgerDocument(
        id: id,
        accountId: 'acc-blu',
        kind: 'transaction',
        amountRial: amountRial,
        smsDateMillis: at.millisecondsSinceEpoch,
        description: 'پیامک بانکی',
        createdAtMillis: at.millisecondsSinceEpoch,
      );
  await ledger.saveDocuments([
    // The pending-reason transaction seeded above (expense
    // 900,000 Toman inside the current window).
    LedgerDocument(
      id: 'doc-pending',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: -9000000,
      smsDateMillis: pendingAt,
      description: 'پیامک بانکی',
      createdAtMillis: pendingAt,
    ),
    // Previous 30 days: income 40M Toman, expense 25M Toman.
    tx('doc-prev-in', 400000000, DateTime(2026, 11, 10)),
    tx('doc-prev-out', -250000000, DateTime(2026, 11, 12)),
    // Last 30 days: income 50M Toman; expense 19.1M here plus
    // the pending 0.9M above = 20M; net +30M Toman.
    tx('doc-in', 500000000, DateTime(2026, 12, 2)),
    tx('doc-out', -191000000, DateTime(2026, 12, 8)),
  ]);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      theme: paradiseLightTheme(),
      home: Scaffold(
        body: DashboardPage(
          store: store,
          onOpenTab: (_) {},
          now: () => _today,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  return store;
}

void main() {
  testWidgets('header, hero, banner and exactly four quick tiles',
      (tester) async {
    await _pumpDashboard(tester);
    expect(find.text('داشبورد'), findsOneWidget);
    expect(find.text('شنبه، ۲۱ آذر ۱۴۰۵'), findsOneWidget);
    expect(find.text('مجموع دارایی'), findsOneWidget);
    expect(find.textContaining('تخمینی'), findsNothing);
    expect(find.text('۱٬۰۰۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    expect(find.text('جریان نقدی ۳۰ روز گذشته'), findsOneWidget);
    expect(find.text('درآمد ۳۰ روز گذشته'), findsOneWidget);
    expect(find.text('۵۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    expect(find.text('هزینهٔ ۳۰ روز گذشته'), findsOneWidget);
    expect(find.text('۲۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    // R-350: the noisy percent comparisons are gone, and with no
    // dollar rate ever loaded the USD equivalent stays hidden.
    expect(find.textContaining('٪'), findsNothing);
    expect(find.textContaining('نسبت به ۳۰ روز قبل'), findsNothing);
    expect(find.byKey(const ValueKey('dashboard-wealth-usd')), findsNothing);
    expect(find.text('خالص جریان نقدی ۳۰ روز گذشته'), findsOneWidget);
    expect(find.text('+۳۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    // Pending-reason banner with its review action.
    expect(find.text('۱ تراکنش در انتظار ثبت دلیل'), findsOneWidget);
    expect(find.text('بررسی'), findsOneWidget);
    // Exactly four quick tiles, and no SMS-scan tile anywhere.
    for (final key in [
      'quick-deal',
      'quick-file',
      'quick-cheque',
      'quick-reminder',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    expect(find.text('معاملهٔ جدید'), findsOneWidget);
    expect(find.text('فایل جدید'), findsOneWidget);
    expect(find.text('چک جدید'), findsOneWidget);
    expect(find.text('یادآوری جدید'), findsOneWidget);
    expect(find.textContaining('اسکن پیامک'), findsNothing);
  });

  testWidgets('one small USD wealth equivalent with a known rate',
      (tester) async {
    // Wealth is 10,000,000,000 Rial; at 2,500,000 Rial per dollar
    // the display-only equivalent is exactly 4,000 dollars.
    await _pumpDashboard(tester, dollarRateRial: 2500000);
    expect(
      find.byKey(const ValueKey('dashboard-wealth-usd')),
      findsOneWidget,
    );
    expect(find.text('≈ ۴٬۰۰۰ دلار'), findsOneWidget);
    // The eye toggle hides it with every other hero amount.
    await tester.tap(find.byKey(const ValueKey('dashboard-eye-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dashboard-wealth-usd')), findsNothing);
    expect(find.text('≈ ۴٬۰۰۰ دلار'), findsNothing);
  });

  testWidgets('chart drag shows values, legend tap isolates a series',
      (tester) async {
    await _pumpDashboard(tester);
    final chart = find.byKey(const ValueKey('dashboard-cashflow-chart'));
    await tester.drag(chart, const Offset(-180, 0));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('dashboard-cashflow-tooltip')),
      findsOneWidget,
    );
    expect(find.textContaining('تجمعی'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('flow-legend-income')));
    await tester.pumpAndSettle();
    // The expense legend dims while income is isolated.
    final expenseLegend = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.text('هزینه').first,
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(expenseLegend.opacity, 0.4);
    // Tapping again restores both series.
    await tester.tap(find.byKey(const ValueKey('flow-legend-income')));
    await tester.pumpAndSettle();
    final restored = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.text('هزینه').first,
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(restored.opacity, 1);
  });

  testWidgets('eye toggle hides every hero amount', (tester) async {
    await _pumpDashboard(tester);
    expect(find.text('۱٬۰۰۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dashboard-eye-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('••••••••'), findsOneWidget);
    expect(find.text('۱٬۰۰۰٬۰۰۰٬۰۰۰'), findsNothing);
    expect(find.text('۵۰٬۰۰۰٬۰۰۰'), findsNothing);
    expect(find.text('۲۰٬۰۰۰٬۰۰۰'), findsNothing);
    expect(find.text('+۳۰٬۰۰۰٬۰۰۰'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('dashboard-eye-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('۱٬۰۰۰٬۰۰۰٬۰۰۰'), findsOneWidget);
  });

  testWidgets('reminder tile opens the time-picker sheet and saves',
      (tester) async {
    final store = await _pumpDashboard(tester);
    final tile = find.byKey(const ValueKey('quick-reminder'));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('فردا، ساعت ۹ صبح'), findsOneWidget);
    expect(find.text('سه روز دیگر'), findsOneWidget);
    expect(find.text('هفتهٔ آینده'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'تماس با مشتری');
    await tester.pump();
    await tester.tap(find.text('ثبت یادآوری'));
    await tester.pumpAndSettle();
    final reminders = await store.loadReminders();
    expect(reminders, hasLength(1));
    expect(reminders.single.title, 'تماس با مشتری');
    expect(reminders.single.done, isFalse);
  });
}
