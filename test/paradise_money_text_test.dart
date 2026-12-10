// Widget tests for Paradise money text
// (lib/ui/widgets/paradise_money_text.dart). The money rule:
// Rial in, Toman out, truncated toward zero, never rounded.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_money_text.dart';

Future<void> pumpMoney(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  testWidgets('positive amount shows + and truncated Toman',
      (tester) async {
    // 21,775,398 Rial -> 2,177,539 Toman (remainder dropped).
    await pumpMoney(
      tester,
      const ParadiseMoneyText(amountRial: 21775398),
    );
    expect(find.text('+۲,۱۷۷,۵۳۹'), findsOneWidget);
  });

  testWidgets('negative amount shows the minus sign', (tester) async {
    await pumpMoney(
      tester,
      const ParadiseMoneyText(amountRial: -100000),
    );
    expect(find.text('−۱۰,۰۰۰'), findsOneWidget);
  });

  testWidgets('sub-Toman negative shows plain zero, never minus zero',
      (tester) async {
    await pumpMoney(tester, const ParadiseMoneyText(amountRial: -5));
    expect(find.text('۰'), findsOneWidget);
    expect(find.text('−۰'), findsNothing);
  });

  testWidgets('zero shows plain zero with no sign', (tester) async {
    await pumpMoney(tester, const ParadiseMoneyText(amountRial: 0));
    expect(find.text('۰'), findsOneWidget);
  });

  testWidgets('withUnit appends the unit word', (tester) async {
    await pumpMoney(
      tester,
      const ParadiseMoneyText(amountRial: 100000, withUnit: true),
    );
    expect(find.text('+۱۰,۰۰۰ تومان'), findsOneWidget);
  });

  testWidgets('balance text shows the unsigned Toman with unit',
      (tester) async {
    await pumpMoney(
      tester,
      const ParadiseBalanceText(amountRial: 21775398),
    );
    expect(find.text('۲,۱۷۷,۵۳۹ تومان'), findsOneWidget);
  });
}
