// R-348/R-349 regression tests (owner bug reports 2026-12-14):
// a client property file's price must never enter the owner's
// total wealth or the assets-summary values, and the hero
// cash-flow chart must show the last 30 days of real bank
// transactions, historical ones included, while historical
// transactions still never ask for a reason.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime _today = DateTime(2026, 12, 14, 13, 40);

Future<LedgerStore> _pumpDashboard(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(412, 915);
  addTearDown(tester.view.reset);
  final ledger = LedgerStore(backend: JsonStore());
  final store = Phase5Store(JsonStore());
  // Bank balance 1,000,000,000 Toman.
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
  // Installed 2026-12-10: the 2026-12-05 income is historical,
  // the 2026-12-12 expense is post-install and asks a reason.
  final installAt = DateTime(2026, 12, 10).millisecondsSinceEpoch;
  final historicalAt = DateTime(2026, 12, 5).millisecondsSinceEpoch;
  final newAt = DateTime(2026, 12, 12).millisecondsSinceEpoch;
  await ledger.saveDocuments([
    LedgerDocument(
      id: 'doc-historical',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: 300000000,
      smsDateMillis: historicalAt,
      description: 'پیامک بانکی',
      createdAtMillis: historicalAt,
    ),
    LedgerDocument(
      id: 'doc-new',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: -100000000,
      smsDateMillis: newAt,
      description: 'پیامک بانکی',
      createdAtMillis: newAt,
    ),
  ]);
  await ledger.recordInstallMomentIfAbsent(nowMillis: installAt);
  await ledger.enqueuePendingReason('doc-new');
  // Personal asset worth 200,000,000 Toman.
  await store.saveAssets([
    PersonalAsset(
      id: 'asset-1',
      kind: 'other',
      name: 'ملک شخصی',
      amount: 1,
      purchasePriceRial: 2000000000,
    ),
  ]);
  // The owner's test listing: a client's land priced
  // 124,080,000,000 Toman. It is not his wealth.
  await store.saveProperties([
    PropertyFile(
      id: 'file-1',
      code: '263879',
      type: 'land',
      purpose: 'sale',
      title: 'زمین فروشی',
      areaSqm: 4136,
      totalPriceRial: 1240800000000,
      status: 'available',
      createdAtMillis: _today.millisecondsSinceEpoch,
      updatedAtMillis: _today.millisecondsSinceEpoch,
    ),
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
  return ledger;
}

void main() {
  testWidgets(
      'total wealth is bank + personal assets only; the listing '
      'price appears nowhere in the totals', (tester) async {
    await _pumpDashboard(tester);
    expect(find.text('مجموع دارایی'), findsOneWidget);
    // 1,000,000,000 bank + 200,000,000 personal = 1,200,000,000
    // Toman; the 124,080,000,000-Toman listing is not added.
    expect(find.text('۱٬۲۰۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    expect(find.textContaining('۱۲۴٬۰۸۰٬۰۰۰٬۰۰۰'), findsNothing);
    // Assets summary: counts only for the listing row.
    await tester.scrollUntilVisible(find.text('فایل‌های ملکی'), 200);
    await tester.pumpAndSettle();
    expect(find.text('۱ فایل (۱ فعال)'), findsOneWidget);
    expect(find.textContaining('۱۲۴٬۰۸۰٬۰۰۰٬۰۰۰'), findsNothing);
  });

  testWidgets(
      'chart totals count historical transactions; only the '
      'post-install one asks for a reason', (tester) async {
    final ledger = await _pumpDashboard(tester);
    expect(find.text('جریان نقدی ۳۰ روز گذشته'), findsOneWidget);
    expect(
      find.text('در ۳۰ روز گذشته جریان نقدی ثبت نشده است.'),
      findsNothing,
    );
    // Historical income 30,000,000 Toman and post-install
    // expense 10,000,000 Toman, net +20,000,000.
    expect(find.text('درآمد ۳۰ روز گذشته'), findsOneWidget);
    expect(find.text('۳۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    expect(find.text('هزینهٔ ۳۰ روز گذشته'), findsOneWidget);
    expect(find.text('۱۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    expect(find.text('+۲۰٬۰۰۰٬۰۰۰'), findsOneWidget);
    // Reason rule unchanged: exactly one pending reason, the
    // post-install transaction; the historical one never asks.
    expect(find.text('۱ تراکنش در انتظار ثبت دلیل'), findsOneWidget);
    final pending = await ledger.pendingReasonDocuments();
    expect(pending.map((d) => d.id), ['doc-new']);
    // Aggregation never touches stored balances.
    final accounts = await ledger.loadAccounts();
    expect(accounts.single.balanceRial, 10000000000);
  });
}
