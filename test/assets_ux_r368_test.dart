// Assets UI/UX review tests (R-368, owner 2026-12-16): the
// allocation chart shows amount AND share percent, no floating
// add button covers the rate chart, and the asset form fixes
// the unit per kind with a live purchase-total preview.
// ignore: deprecated_member_use -- matches the app-wide material import; CI info ceiling
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: paradiseLightTheme(),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

Future<Phase5Store> _seedAssets() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  // 10 g gold bought at 1,000,000 Toman/g = 10,000,000 Toman;
  // 100 dollars bought at 100,000 Toman = 10,000,000 Toman.
  // No live prices in tests: purchase value prices both, so the
  // shares are exactly 50/50.
  await store.upsertAsset(
    PersonalAsset(
      id: 'asset-gold',
      kind: 'gold',
      name: 'طلای من',
      amount: 10,
      unit: 'گرم',
      purchasePriceRial: 10000000,
      rateKey: 'geram18',
    ),
  );
  await store.upsertAsset(
    PersonalAsset(
      id: 'asset-dollar',
      kind: 'dollar',
      name: 'دلار من',
      amount: 100,
      unit: 'دلار',
      purchasePriceRial: 1000000,
      rateKey: 'price_dollar_rl',
    ),
  );
  return store;
}

Future<void> _pumpPersonal(WidgetTester tester, Phase5Store store) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    _wrap(AssetsPage(store: store, initialTab: 1)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('allocation shows amount and share percent, no FAB',
      (tester) async {
    final store = await _seedAssets();
    await _pumpPersonal(tester, store);

    expect(find.text('ترکیب دارایی‌ها'), findsOneWidget);
    // Both kinds at exactly half of the total.
    expect(find.text('۵۰٪'), findsNWidgets(2));
    expect(find.text('۱۰٬۰۰۰٬۰۰۰'), findsWidgets);
    // R-368: nothing floats over the chart or content.
    expect(find.byType(FloatingActionButton), findsNothing);
    // The add action lives in the section header instead.
    expect(find.text('دارایی جدید'), findsWidgets);
  });

  testWidgets('tapping a legend row isolates that kind', (tester) async {
    final store = await _seedAssets();
    await _pumpPersonal(tester, store);

    await tester.tap(find.byKey(const ValueKey('allocation-row-gold')));
    await tester.pump(const Duration(milliseconds: 300));
    final dollarOpacity = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(const ValueKey('allocation-row-dollar')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(dollarOpacity.opacity, lessThan(1));

    await tester.tap(find.byKey(const ValueKey('allocation-row-gold')));
    await tester.pump(const Duration(milliseconds: 300));
    final restored = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(const ValueKey('allocation-row-dollar')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(restored.opacity, 1);
  });

  testWidgets('asset form fixes the unit and previews the total',
      (tester) async {
    final store = await _seedAssets();
    await _pumpPersonal(tester, store);

    await tester.tap(find.text('دارایی جدید').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // Gold is the default kind: unit shown fixed, never asked.
    expect(find.text('واحد: گرم'), findsOneWidget);
    expect(find.text('مقدار طلا (گرم)'), findsOneWidget);
    expect(find.text('قیمت خرید هر گرم (تومان)'), findsOneWidget);

    final fields = find.byType(TextField);
    // name, amount, price, description
    await tester.enterText(fields.at(1), '10');
    await tester.pump();
    await tester.enterText(fields.at(2), '1000000');
    await tester.pump();
    // Live preview: 10 g x 1,000,000 Toman.
    expect(find.text('مجموع خرید'), findsOneWidget);
    expect(find.text('۱۰٬۰۰۰٬۰۰۰ تومان'), findsWidgets);
  });
}
