// Widget tests for Paradise motion helpers
// (lib/ui/paradise_motion.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';

Future<void> pumpMotion(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  testWidgets('count-up money shows the final value when loading',
      (tester) async {
    await pumpMotion(
      tester,
      const ParadiseCountUpMoney(amountRial: 21775398, loading: true),
    );
    expect(find.text('۲,۱۷۷,۵۳۹'), findsOneWidget);
  });

  testWidgets('count-up money shows the final value with animations off',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: const Scaffold(
          body: Center(
            child: MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: ParadiseCountUpMoney(amountRial: 21775398),
            ),
          ),
        ),
      ),
    );
    expect(find.text('۲,۱۷۷,۵۳۹'), findsOneWidget);
  });

  testWidgets('count-up money animates to the final value',
      (tester) async {
    await pumpMotion(
      tester,
      const ParadiseCountUpMoney(amountRial: 100000),
    );
    await tester.pumpAndSettle();
    expect(find.text('۱۰,۰۰۰'), findsOneWidget);
  });

  testWidgets('staggered entrance renders its child', (tester) async {
    await pumpMotion(
      tester,
      const ParadiseStaggeredEntrance(
        index: 0,
        child: Text('مورد اول'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('مورد اول'), findsOneWidget);
  });

  testWidgets('press scale fires onTap', (tester) async {
    var tapped = false;
    await pumpMotion(
      tester,
      ParadisePressScale(
        onTap: () => tapped = true,
        child: const Text('لمس کن'),
      ),
    );
    await tester.tap(find.text('لمس کن'));
    expect(tapped, isTrue);
  });

  testWidgets('RTL page route slides the new page in', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                paradisePageRoute((_) => const Scaffold(
                  body: Center(child: Text('صفحه دوم')),
                )),
              ),
              child: const Text('رفتن'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('رفتن'));
    await tester.pumpAndSettle();
    expect(find.text('صفحه دوم'), findsOneWidget);
  });

  testWidgets('animated container renders its child', (tester) async {
    await pumpMotion(
      tester,
      const ParadiseAnimatedContainer(child: Text('جعبه')),
    );
    expect(find.text('جعبه'), findsOneWidget);
  });

  testWidgets('shimmer renders its child', (tester) async {
    await pumpMotion(
      tester,
      const ParadiseShimmer(child: Text('در حال بارگذاری')),
    );
    expect(find.text('در حال بارگذاری'), findsOneWidget);
  });
}
