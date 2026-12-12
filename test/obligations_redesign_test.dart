// Obligations redesign tests (R-273): the page rebuilt from
// scratch — premium segmented tabs on top, the summary hero with
// the nearest due at a glance, one-tap filter chips, the sort
// sheet, per-tab empty states, and the same cards with the same
// settlement flows underneath.
//
// Seeded data (amounts in Rial; 1 Toman = 10 Rial):
// - 'چک امروز': cheque due today, 500,000,000 (open)
// - 'چک عقب‌افتاده': cheque 3 days overdue, 50,000,000 (open)
// - 'چک تسویه‌شده': cheque settled in full, 50,000,000
// - 'قسط وام': installment due in 10 days, 800,000,000 with
//   400,000,000 paid (open, remaining 400,000,000)
// - 'بدهی به سارا': debt due in 30 days, 3,000,000,000 (open)
// Open remaining total: 3,950,000,000 Rial. Needs-attention
// (bell) count: 2 — the overdue cheque and today's cheque;
// the installment and the debt are more than 7 days out.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_chip.dart';
import 'package:paradise/ui/widgets/paradise_stat_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _day = 24 * 60 * 60 * 1000;

Future<Phase5Store> _seedFull() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final now = DateTime.now().millisecondsSinceEpoch;
  final today = DateTime.now();
  // Due at the end of today, so the cheque is due today but not
  // overdue yet whatever time the test runs (a noon due would
  // already be overdue by the evening).
  final todayLate = DateTime(today.year, today.month, today.day, 23, 59)
      .millisecondsSinceEpoch;
  await store.saveObligations([
    Obligation(
      id: 'obl-today',
      kind: 'cheque',
      title: 'چک امروز',
      amountRial: 500000000,
      dueDateMillis: todayLate,
      personName: 'علی محمدی',
      createdAtMillis: now,
    ),
    Obligation(
      id: 'obl-overdue',
      kind: 'cheque',
      title: 'چک عقب‌افتاده',
      amountRial: 50000000,
      dueDateMillis: now - 3 * _day,
      personName: 'سارا کریمی',
      createdAtMillis: now,
    ),
    Obligation(
      id: 'obl-settled',
      kind: 'cheque',
      title: 'چک تسویه‌شده',
      amountRial: 50000000,
      paidRial: 50000000,
      dueDateMillis: now - _day,
      status: 'settled',
      createdAtMillis: now,
    ),
    Obligation(
      id: 'obl-inst',
      kind: 'installment',
      title: 'قسط وام',
      amountRial: 800000000,
      paidRial: 400000000,
      dueDateMillis: now + 10 * _day,
      status: 'partial',
      createdAtMillis: now,
    ),
    Obligation(
      id: 'obl-debt',
      kind: 'debt',
      title: 'بدهی به سارا',
      amountRial: 3000000000,
      dueDateMillis: now + 30 * _day,
      personName: 'سارا کریمی',
      createdAtMillis: now,
    ),
  ]);
  return store;
}

Future<void> _pump(WidgetTester tester, Phase5Store store) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: ObligationsPage(store: store),
    ),
  );
  await tester.pumpAndSettle();
}

/// The value of one summary stat chip, by its label.
String _statValue(WidgetTester tester, String label) {
  final chip = tester.widget<ParadiseStatChip>(
    find.widgetWithText(ParadiseStatChip, label),
  );
  return chip.value;
}

/// One obligation card's title. Scoped to ParadiseCard: the hero
/// also shows the nearest due's title, so an unscoped text finder
/// would count it twice.
Finder _cardTitle(String title) => find.descendant(
      of: find.byType(ParadiseCard),
      matching: find.text(title),
    );

void main() {
  group('Obligations redesign (R-273)', () {
    testWidgets('tabs switch content', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // The cheques tab shows first: all three cheques.
      expect(_cardTitle('چک امروز'), findsOneWidget);
      expect(_cardTitle('چک عقب‌افتاده'), findsOneWidget);
      expect(_cardTitle('چک تسویه‌شده'), findsOneWidget);
      expect(_cardTitle('قسط وام'), findsNothing);

      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(_cardTitle('قسط وام'), findsOneWidget);
      expect(_cardTitle('چک امروز'), findsNothing);

      await tester.tap(find.text('بدهی‌ها'));
      await tester.pumpAndSettle();
      expect(_cardTitle('بدهی به سارا'), findsOneWidget);
      expect(_cardTitle('قسط وام'), findsNothing);
    });

    testWidgets('summary shows the right totals and the nearest due',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      expect(find.text('ماندهٔ کل سررسیدها'), findsOneWidget);
      // Total open remaining: 3,950,000,000 Rial.
      final countUp = tester.widget<ParadiseCountUpMoney>(
        find.byType(ParadiseCountUpMoney),
      );
      expect(countUp.amountRial, 3950000000);
      // The nearest due is the overdue cheque: what, how much,
      // when — in the hero, with its relative day text.
      final hero = find.byType(ParadiseHeroCard);
      expect(
        find.descendant(
          of: hero,
          matching: find.text('چک عقب‌افتاده'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: hero,
          matching: find.textContaining('۳ روز گذشته'),
        ),
        findsOneWidget,
      );
      // The bell count: only the two cheques need attention.
      expect(_statValue(tester, 'نیازمند توجه'), '۲');
      expect(_statValue(tester, 'امروز'), '۱');
      expect(_statValue(tester, 'سررسیدگذشته'), '۱');
      expect(_statValue(tester, 'در راه'), '۴');
      expect(_statValue(tester, 'تسویه‌شده'), '۱');
      // Monthly total comes from the same helper the model tests
      // cover; the hero must show exactly that value.
      final now = DateTime.now().millisecondsSinceEpoch;
      final obligations = await store.loadObligations();
      expect(
        _statValue(tester, 'ماندهٔ این ماه'),
        formatTomanWithUnit(
          monthlyObligationsRemaining(obligations, now),
        ),
      );
    });

    testWidgets('due-range chips filter the list', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await tester.tap(find.widgetWithText(ParadiseChip, 'امروز'));
      await tester.pumpAndSettle();
      expect(_cardTitle('چک امروز'), findsOneWidget);
      expect(_cardTitle('چک عقب‌افتاده'), findsNothing);
      expect(_cardTitle('چک تسویه‌شده'), findsNothing);
    });

    testWidgets('status chips filter the list', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // The filter bar scrolls horizontally (R-332 chips are
      // wider); bring the chip on screen before tapping it.
      await tester.ensureVisible(
        find.widgetWithText(ParadiseChip, 'تسویه‌شده'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ParadiseChip, 'تسویه‌شده'));
      await tester.pumpAndSettle();
      expect(_cardTitle('چک تسویه‌شده'), findsOneWidget);
      expect(_cardTitle('چک امروز'), findsNothing);
    });

    testWidgets(
        'search filters and the filtered empty state '
        'clears the filters', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await tester.enterText(find.byType(TextField), 'ناموجود');
      await tester.pumpAndSettle();
      expect(find.text('با این فیلترها موردی نیست'), findsOneWidget);
      expect(find.text('پاک کردن فیلترها'), findsOneWidget);

      await tester.tap(find.text('پاک کردن فیلترها'));
      await tester.pumpAndSettle();
      expect(find.text('چک امروز'), findsOneWidget);
      expect(find.text('با این فیلترها موردی نیست'), findsNothing);
    });

    testWidgets('custom range shows the from/to pickers', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await tester.tap(find.widgetWithText(ParadiseChip, 'بازهٔ دلخواه'));
      await tester.pumpAndSettle();
      expect(find.text('از'), findsOneWidget);
      expect(find.text('تا'), findsOneWidget);
    });

    testWidgets('sort sheet changes the order', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // Nearest due first: the overdue cheque (50M) above
      // today's cheque (500M).
      final overdueY = tester.getCenter(_cardTitle('چک عقب‌افتاده')).dy;
      final todayY = tester.getCenter(_cardTitle('چک امروز')).dy;
      expect(overdueY, lessThan(todayY));

      await tester.tap(find.byIcon(Icons.sort));
      await tester.pumpAndSettle();
      await tester.tap(find.text('مانده بیشتر'));
      await tester.pumpAndSettle();

      // Largest remaining first now: today's cheque above the
      // overdue one, and the sort button names the new order.
      final overdueY2 = tester.getCenter(_cardTitle('چک عقب‌افتاده')).dy;
      final todayY2 = tester.getCenter(_cardTitle('چک امروز')).dy;
      expect(todayY2, lessThan(overdueY2));
      expect(find.text('مانده بیشتر'), findsOneWidget);
    });

    testWidgets(
        'settlement entry point is present on open cards '
        'only', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // Two open cheques carry a settle button; the settled one
      // does not. The first tap opens the settle dialog.
      expect(find.widgetWithText(ParadiseButton, 'تسویه'), findsNWidgets(2));
      await tester.tap(find.widgetWithText(ParadiseButton, 'تسویه').first);
      await tester.pumpAndSettle();
      expect(find.text('مبلغ تسویه (تومان)'), findsOneWidget);
      await tester.tap(find.text('انصراف'));
      await tester.pumpAndSettle();
    });

    testWidgets('a bounced cheque reads as bounced', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      expect(find.text('برگشت خورده'), findsNothing);
      await tester.tap(find.text('برگشت خورد').first);
      await tester.pumpAndSettle();
      expect(find.text('برگشت خورده'), findsOneWidget);
    });

    testWidgets('empty state per tab guides to the right action',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = Phase5Store(JsonStore());
      final now = DateTime.now().millisecondsSinceEpoch;
      await store.saveObligations([
        Obligation(
          id: 'obl-only',
          kind: 'installment',
          title: 'قسط وام',
          amountRial: 800000000,
          dueDateMillis: now + 10 * _day,
          createdAtMillis: now,
        ),
      ]);
      await _pump(tester, store);

      // No cheques at all: the cheques empty state, with its own
      // action.
      expect(find.text('چکی ثبت نشده است'), findsOneWidget);
      expect(find.text('چک جدید'), findsOneWidget);

      await tester.tap(find.text('بدهی‌ها'));
      await tester.pumpAndSettle();
      expect(find.text('بدهی ثبت نشده است'), findsOneWidget);
      expect(find.text('بدهی جدید'), findsOneWidget);

      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(_cardTitle('قسط وام'), findsOneWidget);
      expect(find.text('قسطی ثبت نشده است'), findsNothing);
    });
  });
}
