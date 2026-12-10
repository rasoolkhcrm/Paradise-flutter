// Widget tests for the Paradise card shells
// (lib/ui/widgets/paradise_card.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';

Future<void> pumpCard(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  testWidgets('standard card renders its child and fires onTap',
      (tester) async {
    var tapped = false;
    await pumpCard(
      tester,
      ParadiseCard(
        onTap: () => tapped = true,
        child: const Text('محتوای کارت'),
      ),
    );
    expect(find.text('محتوای کارت'), findsOneWidget);
    await tester.tap(find.text('محتوای کارت'));
    expect(tapped, isTrue);
  });

  testWidgets('hero card renders its child', (tester) async {
    await pumpCard(
      tester,
      const ParadiseHeroCard(child: Text('دارایی کل')),
    );
    expect(find.text('دارایی کل'), findsOneWidget);
  });

  testWidgets('bank card masks the number and shows the balance',
      (tester) async {
    final account = BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991123456789',
      accountNumber: '',
      iban: '',
      balanceRial: 21775398,
      holderName: 'صاحب حساب',
    );
    await pumpCard(
      tester,
      ParadiseBankCard(account: account, locale: 'fa'),
    );
    expect(find.text('Tejarat'), findsOneWidget);
    expect(find.text('صاحب حساب'), findsOneWidget);
    // Masked by default: last 4 digits only.
    expect(find.text('•••• ۶۷۸۹'), findsOneWidget);
    expect(find.text('۶۰۳۷ ۹۹۱۱ ۲۳۴۵ ۶۷۸۹'), findsNothing);
    // Balance: 21,775,398 Rial -> 2,177,539 Toman, truncated.
    expect(find.text('۲,۱۷۷,۵۳۹ تومان'), findsOneWidget);
  });

  testWidgets('bank card shows the last-update line from the SMS date',
      (tester) async {
    final account = BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991123456789',
      accountNumber: '',
      iban: '',
      balanceRial: 1000,
      lastSmsDateMillis: 1796000000000,
      updatedAtMillis: 1795900000000,
    );
    await pumpCard(
      tester,
      ParadiseBankCard(account: account, locale: 'fa'),
    );
    expect(find.textContaining('آخرین به‌روزرسانی:'), findsOneWidget);
  });

  testWidgets('bank card hides the last-update line when unknown',
      (tester) async {
    final account = BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991123456789',
      accountNumber: '',
      iban: '',
      balanceRial: 1000,
    );
    await pumpCard(
      tester,
      ParadiseBankCard(account: account, locale: 'fa'),
    );
    expect(find.textContaining('آخرین به‌روزرسانی:'), findsNothing);
  });

  testWidgets('bank card eye toggle reveals the grouped number',
      (tester) async {
    final account = BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991123456789',
      accountNumber: '',
      iban: '',
      balanceRial: 1000,
    );
    await pumpCard(
      tester,
      ParadiseBankCard(account: account, locale: 'fa'),
    );
    await tester.tap(find.byTooltip('نمایش شماره'));
    await tester.pump();
    expect(find.text('6037 9911 2345 6789'), findsOneWidget);
    expect(find.text('•••• ۶۷۸۹'), findsNothing);
  });
}
