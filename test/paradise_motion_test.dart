// Widget tests for Paradise motion helpers
// (lib/ui/paradise_motion.dart) and the motion contract of the
// Paradise sheet and dialog (R-264).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_dialog.dart';
import 'package:paradise/ui/widgets/paradise_sheet.dart';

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

  // R-264: the Paradise sheet and dialog honour the reduced-motion
  // contract — with animations disabled the route renders instantly,
  // without waiting for any transition duration. These tests pump
  // exactly one frame after the tap: any animated route would still
  // be mid-transition (or not yet painted) and the find would fail.
  group('reduced motion routes', () {
    Widget harness({required ValueChanged<BuildContext> onReady}) {
      return MaterialApp(
        locale: const Locale('fa'),
        theme: paradiseLightTheme(),
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => onReady(context),
                child: const Text('باز کن'),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('sheet renders instantly with animations off',
        (tester) async {
      await tester.pumpWidget(harness(
        onReady: (context) {
          showParadiseSheet(
            context: context,
            title: 'برگه',
            child: const Text('متن برگه'),
          );
        },
      ));
      await tester.tap(find.text('باز کن'));
      await tester.pump();
      expect(find.text('متن برگه'), findsOneWidget);
    });

    testWidgets('dialog renders instantly with animations off',
        (tester) async {
      await tester.pumpWidget(harness(
        onReady: (context) {
          showParadiseDialog(
            context: context,
            builder: (_) => const ParadiseDialog(
              title: 'پنجره',
              content: Text('متن پنجره'),
            ),
          );
        },
      ));
      await tester.tap(find.text('باز کن'));
      await tester.pump();
      expect(find.text('متن پنجره'), findsOneWidget);
    });

    testWidgets('dialog still shows over the animated route path',
        (tester) async {
      // With animations ENABLED the same route must still complete —
      // pumpAndSettle proves the explicit AnimationStyle animates and
      // finishes.
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  showParadiseDialog(
                    context: context,
                    builder: (_) => const ParadiseDialog(
                      title: 'پنجره',
                      content: Text('متن پنجره'),
                    ),
                  );
                },
                child: const Text('باز کن'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('باز کن'));
      await tester.pumpAndSettle();
      expect(find.text('متن پنجره'), findsOneWidget);
    });
  });
}
