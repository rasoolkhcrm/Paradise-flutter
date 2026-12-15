// Deep-audit batch 6 widget tests: F-20 in-dialog validation
// and dirty-form protection, F-19 bank-SMS review honesty.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';

Widget _app(Widget home) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: home,
  );
}

void main() {
  group('F-20 validate in-dialog, fields survive', () {
    testWidgets('accounting add: invalid amount keeps form and fields',
        (tester) async {
      final backend = MemoryLedgerBackend();
      await tester.pumpWidget(_app(AccountingPage(
        store: Phase5Store(backend),
        ledger: LedgerStore(backend: backend),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تراکنش جدید').first);
      await tester.pumpAndSettle();
      // Description first, then submit with no amount.
      await tester.enterText(find.byType(TextField).at(1), 'فروش');
      await tester.tap(find.text('ثبت'));
      await tester.pumpAndSettle();
      expect(find.text('مبلغ را وارد کنید.'), findsOneWidget);
      expect(find.text('فروش'), findsOneWidget);
      // Barrier tap cannot discard the dirty form.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('تراکنش جدید'), findsWidgets);
      // Cancel asks before discarding.
      await tester.tap(find.text('انصراف'));
      await tester.pumpAndSettle();
      expect(find.text('تغییرات ذخیره نشده است'), findsOneWidget);
      await tester.tap(find.text('ادامهٔ ویرایش'));
      await tester.pumpAndSettle();
      expect(find.text('فروش'), findsOneWidget);
      await tester.tap(find.text('انصراف'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('دور انداختن'));
      await tester.pumpAndSettle();
      expect(find.text('مبلغ را وارد کنید.'), findsNothing);
    });

    testWidgets('obligations add: invalid amount keeps the dialog',
        (tester) async {
      final backend = MemoryLedgerBackend();
      await tester.pumpWidget(_app(ObligationsPage(
        store: Phase5Store(backend),
        autoOpenAdd: true,
      )));
      await tester.pumpAndSettle();
      expect(find.text('ذخیره'), findsOneWidget);
      await tester.tap(find.text('ذخیره'));
      await tester.pumpAndSettle();
      expect(find.text('مبلغ را وارد کنید.'), findsOneWidget);
      expect(find.text('ذخیره'), findsOneWidget);
    });

    testWidgets('deals receipt: over-remaining keeps the dialog',
        (tester) async {
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      final deal = Deal(
        id: 'deal1',
        propertyId: 'file1',
        propertyCode: '123456',
        kind: 'sell',
        finalPriceRial: 100000000000,
        totalCommissionRial: 100000000,
        status: 'active',
      );
      await store.upsertDeal(deal);
      await tester.pumpWidget(_app(DealDetailPage(store: store, deal: deal)));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('ثبت دریافت کمیسیون').last);
      await tester.tap(find.text('ثبت دریافت کمیسیون').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '999999999');
      await tester.tap(find.text('ثبت'));
      await tester.pumpAndSettle();
      expect(find.text('مبلغ بیشتر از ماندهٔ کمیسیون است.'), findsOneWidget);
      expect(find.text('ثبت دریافت کمیسیون'), findsWidgets);
    });
  });

  group('F-19 bank SMS review honesty', () {
    testWidgets('manual is not a پیامک; historical tab and bank name show',
        (tester) async {
      final backend = MemoryLedgerBackend();
      final ledger = LedgerStore(backend: backend);
      await ledger.saveAccounts([
        BankAccount(
          id: 'acc1',
          bankName: 'Mellat',
          cardNumber: '',
          accountNumber: '',
          iban: '',
          balanceRial: 0,
        ),
      ]);
      LedgerDocument doc({
        required String id,
        required String source,
        required bool? requested,
        String reasonKind = '',
      }) {
        return LedgerDocument(
          id: id,
          accountId: 'acc1',
          kind: 'transaction',
          amountRial: 10000000,
          description: 'واریز',
          createdAtMillis: 1700000000000,
          smsDateMillis: 1700000000000,
          source: source,
          reasonRequested: requested,
          reasonKind: reasonKind,
        );
      }

      await ledger.saveDocuments([
        doc(id: 'pending', source: 'sms', requested: true),
        doc(id: 'historical', source: 'sms', requested: false),
        doc(id: 'manual', source: 'manual', requested: true),
      ]);
      await tester.pumpWidget(_app(BankSmsPage(
        ledger: ledger,
        phase5Store: Phase5Store(backend),
      )));
      await tester.pumpAndSettle();
      // One pending (the manual entry is not counted as پیامک),
      // historical has its own tab, the row names its bank.
      expect(find.textContaining('۱ تراکنش در انتظار دلیل'), findsWidgets);
      expect(find.textContaining('قدیمی'), findsWidgets);
      expect(find.textContaining('ملت'), findsWidgets);
      await tester.tap(find.textContaining('قدیمی').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('ملت'), findsWidgets);
    });
  });
}
