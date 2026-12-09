// Phase 5 home-shell widget tests (old R-201): the bottom
// navigation has five tabs — Home / Assets / Files / Obligations /
// More — and the Files tab opens the properties page.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('home shell shows five tabs and opens Files', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('fa'),
        home: HomeShell(),
      ),
    );
    await tester.pump();
    expect(find.text('خانه'), findsWidgets);
    expect(find.text('دارایی‌ها'), findsWidgets);
    expect(find.text('فایل‌ها'), findsWidgets);
    expect(find.text('تعهدات'), findsWidgets);
    expect(find.text('بیشتر'), findsWidgets);
    await tester.tap(find.text('فایل‌ها').first);
    await tester.pump();
    expect(find.text('فایل‌های ملکی'), findsOneWidget);
    await tester.tap(find.text('تعهدات').first);
    await tester.pump();
    expect(find.text('چک‌ها'), findsOneWidget);
    await tester.tap(find.text('بیشتر').first);
    await tester.pump();
    expect(find.text('سطل زباله'), findsWidgets);
  });
}
