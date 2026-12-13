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
    // R-332 stage 4: Persian bank name only, masked number with
    // its label, live balance, «مشخصات کارت» pill — no holder
    // name, no Latin name, no refresh button on the card.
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
    expect(find.text('بانک تجارت'), findsOneWidget);
    expect(find.text('Tejarat'), findsNothing);
    expect(find.text('صاحب حساب'), findsNothing);
    expect(find.text('شمارهٔ کارت'), findsOneWidget);
    expect(find.text('مشخصات کارت'), findsOneWidget);
    expect(find.byIcon(Icons.refresh_outlined), findsNothing);
    // Masked: last 4 digits only.
    expect(find.text('•••• ۶۷۸۹'), findsOneWidget);
    expect(find.text('۶۰۳۷ ۹۹۱۱ ۲۳۴۵ ۶۷۸۹'), findsNothing);
    // Balance: 21,775,398 Rial -> 2,177,539 Toman, truncated,
    // unit after the amount (rich text: the unit is smaller).
    expect(
      find.textContaining('۲٬۱۷۷٬۵۳۹', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('تومان', findRichText: true), findsWidgets);
  });

  testWidgets('bank card shows the balance label only (R-336)', (tester) async {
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
    // R-336: the green dot and «به‌روزرسانی لحظه‌ای» are gone
    // from the card — the page's ONE connection light owns that
    // statement.
    expect(find.text('موجودی فعلی'), findsOneWidget);
    expect(find.textContaining('به‌روزرسانی لحظه‌ای'), findsNothing);
  });

  testWidgets('bank card balance label shows even without an SMS date',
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
    expect(find.text('موجودی فعلی'), findsOneWidget);
  });

  testWidgets('bank card details pill fires onDetails', (tester) async {
    final account = BankAccount(
      bankName: 'Tejarat',
      cardNumber: '6037991123456789',
      accountNumber: '',
      iban: '',
      balanceRial: 1000,
    );
    var details = false;
    await pumpCard(
      tester,
      ParadiseBankCard(
        account: account,
        locale: 'fa',
        onDetails: () => details = true,
      ),
    );
    await tester.tap(find.text('مشخصات کارت'));
    await tester.pump();
    expect(details, isTrue);
    // The number stays masked on the card; the full grouped
    // number lives on the details page the pill opens.
    expect(find.text('6037 9911 2345 6789'), findsNothing);
    expect(find.text('•••• ۶۷۸۹'), findsOneWidget);
  });
}
