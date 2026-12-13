// Home shell notification deep-link test (R-244, D-043; R-345).
//
// When the app is launched from a notification tap, the shell
// opens the Bank SMS review page on top of the home tab instead
// of landing on the dashboard. The R-345 targets: 'bank_sms'
// («مشاهده») opens the transactions view; 'add_reason' (card
// body / «ثبت دلیل») opens it with the reason sheet for the
// newest pending transaction already up. The shell mounts only
// after the permission gate and PIN unlock, so neither target
// can bypass them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('notification launch opens the Bank SMS review page',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('fa'),
        home: HomeShell(openBankSmsReview: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('پیامک‌های بانکی'), findsOneWidget);
  });

  testWidgets("'bank_sms' target opens the transactions view", (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('fa'),
        home: HomeShell(openTarget: 'bank_sms', openTargetNonce: 1),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('پیامک‌های بانکی'), findsOneWidget);
  });

  testWidgets("'add_reason' target opens the review page (no pending)",
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('fa'),
        home: HomeShell(openTarget: 'add_reason', openTargetNonce: 1),
      ),
    );
    await tester.pumpAndSettle();
    // No pending transaction exists, so no reason sheet is
    // invented; the review page itself is open.
    expect(find.text('پیامک‌های بانکی'), findsOneWidget);
  });

  testWidgets('normal launch stays on the dashboard', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('fa'),
        home: HomeShell(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('پیامک‌های بانکی'), findsNothing);
    expect(find.text('داشبورد'), findsOneWidget);
  });

  testWidgets(
      'add_reason lands directly on the reason sheet for the '
      'newest pending transaction (R-345)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final ledger = LedgerStore(backend: MemoryLedgerBackend());
    await ledger.saveAccounts([
      BankAccount(
        bankName: 'Tejarat',
        cardNumber: '5859831111222233',
        accountNumber: '0000000009484',
        iban: '',
        balanceRial: 0,
        id: 'acc-tejarat',
        sender: 'tejarat',
        accountClue: '0000000009484',
        createdAtMillis: 5000,
      ),
    ]);
    final account = (await ledger.loadAccounts()).single;
    await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
    await ledger.applyBankSms(
      account: account,
      sender: 'tejarat',
      body: '*بانک تجارت*\nحساب: 0000000009484\n'
          'واریز: 10,000,000 ریال\nاز طریق: همراه بانک\n'
          'مانده: 10,154,839 ریال\n1405/07/07\n19:27',
      smsDateMillis: 3000,
      parsedAmount: 10000000,
      statedBalance: 10154839,
    );
    expect((await ledger.pendingReasonDocuments()).length, 1);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        home: BankSmsPage(
          ledger: ledger,
          autoOpenReasonForNewestPending: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The reason sheet is already up — no extra tap needed.
    expect(find.text('دلیل تراکنش'), findsOneWidget);
  });
}
