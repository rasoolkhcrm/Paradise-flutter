// Assets two-section layout tests (R-247).
//
// The Assets page shows bank accounts FIRST — the real per-bank
// gradient cards with ALL transactions below them (newest first,
// new ones marked "جدید", every row naming its bank) — and then
// the personal assets section. Seeding follows
// test/parity_reaudit_test.dart: both stores use the
// SharedPreferences-backed JsonStore, so the page's own internal
// ledger reads the same seeded data.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_transaction_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: Scaffold(body: child),
  );
}

/// Seeds one Tejarat account with two transactions: a newer
/// withdrawal still waiting for a reason, and an older deposit.
/// Returns the Phase5 store for the page.
Future<Phase5Store> _seedBankData() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Tejarat',
      cardNumber: '5859831111222233',
      accountNumber: '0000012345',
      iban: '',
      balanceRial: 0,
      id: 'acc-tejarat',
      sender: 'tejarat',
      accountClue: '222233',
      createdAtMillis: 1000,
    ),
  ]);
  await ledger.saveDocuments([
    LedgerDocument(
      id: 'doc-new',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: -50000000,
      smsDateMillis: 3000,
      description: 'خرید',
      createdAtMillis: 3000,
    ),
    LedgerDocument(
      id: 'doc-old',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: 100000000,
      smsDateMillis: 1000,
      description: 'واریز حقوق',
      createdAtMillis: 1000,
    ),
  ]);
  await ledger.enqueuePendingReason('doc-new');
  return store;
}

Future<void> _pumpAssets(WidgetTester tester, Phase5Store store) async {
  await tester.pumpWidget(_wrap(AssetsPage(store: store)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  group('Assets two-section layout (R-247)', () {
    testWidgets('bank accounts come before transactions and other assets',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      // At the top: the bank section header sits above the
      // transactions header.
      final bankTop = tester.getTopLeft(find.text('حساب‌های بانکی')).dy;
      final transactionsTop =
          tester.getTopLeft(find.text('تراکنش‌ها')).dy;
      expect(bankTop, lessThan(transactionsTop));

      // The personal-assets section lives below the bank content:
      // scrolling down to it moves the bank section off the top.
      await tester.scrollUntilVisible(
        find.text('دارایی‌های دیگر'),
        300,
      );
      expect(find.text('دارایی‌های دیگر'), findsOneWidget);
      expect(find.text('حساب‌های بانکی'), findsNothing);
    });

    testWidgets(
        'transactions are newest-first with the pending one marked new',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      final rows = tester
          .widgetList<ParadiseTransactionRow>(
            find.byType(ParadiseTransactionRow),
          )
          .toList();
      expect(rows, hasLength(2));
      // The newer transaction is first, and it is the pending one.
      expect(rows.first.doc.id, 'doc-new');
      expect(rows.first.isNew, isTrue);
      expect(rows.last.doc.id, 'doc-old');
      expect(rows.last.isNew, isFalse);
      // Exactly one "جدید" mark, on the pending row.
      expect(find.text('جدید'), findsOneWidget);
    });

    testWidgets('every transaction row shows its bank name',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      // Both rows carry the bank name plus the masked card digits
      // (the row's detail text also carries the reason line, so
      // match by containment, not exact text).
      expect(
        find.textContaining('بانک تجارت • •••• ۲۲۳۳'),
        findsNWidgets(2),
      );
    });

    testWidgets('withdrawal and deposit show signed amounts',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      // The sign is explicit text, never colour alone: the
      // withdrawal carries a minus, the deposit a plus.
      expect(find.text('−۵,۰۰۰,۰۰۰'), findsOneWidget);
      expect(find.text('+۱۰,۰۰۰,۰۰۰'), findsOneWidget);
      // The direction marks are still there: up for money out,
      // down for money in.
      expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
      expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    });

    testWidgets('tapping a transaction opens the reason sheet',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      expect(find.text('دلیل تراکنش'), findsNothing);
      await tester.tap(find.text('خرید'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('دلیل تراکنش'), findsOneWidget);
    });

    testWidgets(
        'with no personal assets the empty state shows and nothing is invented',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      await tester.scrollUntilVisible(
        find.text('هنوز دارایی ثبت نشده است'),
        300,
      );
      expect(find.text('هنوز دارایی ثبت نشده است'), findsOneWidget);
      // No asset card exists: no edit button anywhere on the page.
      expect(find.byTooltip('ویرایش'), findsNothing);
    });
  });
}
