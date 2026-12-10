// Home shell notification deep-link test (R-244, D-043).
//
// When the app is launched from a notification tap, the shell
// opens the Bank SMS review page on top of the home tab instead
// of landing on the dashboard.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
