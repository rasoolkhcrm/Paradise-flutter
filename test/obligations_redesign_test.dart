// Obligations redesign tests (R-332 stage 6): the page rebuilt
// to the owner-approved prototype — pill search with live
// filtering, segmented tabs, the two-half due-summary bar, row
// cards with the circular settle tick, due badges, the dark pill
// FAB per tab, filters/sort in a sheet, and the same settlement
// flows underneath (partial settlement and history in the row
// sheet).
//
// Seeded data (amounts in Rial; 1 Toman = 10 Rial):
// - 'چک امروز': cheque due today, 500,000,000 (open)
// - 'چک عقب‌افتاده': cheque 3 days overdue, 50,000,000 (open)
// - 'چک تسویه‌شده': cheque settled in full, 50,000,000
// - 'قسط وام': installment due in 10 days, 800,000,000 with
//   400,000,000 paid (open, remaining 400,000,000)
// - 'بدهی به سارا': debt due in 30 days, 3,000,000,000 (open)
// Cheques tab summary: overdue 50,000,000 Rial (۱ مورد), due
// this week 500,000,000 Rial — today's cheque (۱ مورد).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _day = 24 * 60 * 60 * 1000;

/// Fixed seed instant (audit Low, batch 11): seeds and the
/// page clock share it, so a run crossing midnight cannot
/// flip "due today" into "overdue" mid-test.
final _seedNow = DateTime(2026, 12, 15, 12);

Future<Phase5Store> _seedFull() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final now = _seedNow.millisecondsSinceEpoch;
  final today = _seedNow;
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
      home: ObligationsPage(store: store, now: () => _seedNow),
    ),
  );
  await tester.pumpAndSettle();
}

/// One obligation row's title, scoped to its card.
Finder _rowTitle(String title) => find.descendant(
      of: find.byType(ParadiseCard),
      matching: find.text(title),
    );

/// Opens the filter sheet from the button beside the search.
Future<void> _openFilters(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('فیلترها'));
  await tester.pumpAndSettle();
  expect(find.text('فیلتر تعهدات'), findsOneWidget);
}

void main() {
  group('Obligations redesign (R-332 stage 6)', () {
    testWidgets('tabs switch content and the FAB label follows',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // The cheques tab shows first: all three cheques, and the
      // pill FAB offers a new cheque.
      expect(_rowTitle('چک امروز'), findsOneWidget);
      expect(_rowTitle('چک عقب‌افتاده'), findsOneWidget);
      expect(_rowTitle('چک تسویه‌شده'), findsOneWidget);
      expect(_rowTitle('قسط وام'), findsNothing);
      expect(find.text('چک جدید'), findsOneWidget);

      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(_rowTitle('قسط وام'), findsOneWidget);
      expect(_rowTitle('چک امروز'), findsNothing);
      expect(find.text('قسط جدید'), findsOneWidget);

      await tester.tap(find.text('بدهی‌ها'));
      await tester.pumpAndSettle();
      expect(_rowTitle('بدهی به سارا'), findsOneWidget);
      expect(_rowTitle('قسط وام'), findsNothing);
      expect(find.text('بدهی جدید'), findsOneWidget);
    });

    testWidgets('summary bar shows the tab totals and counts', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // Overdue half: the 50,000,000-Rial cheque, one unsettled.
      expect(find.text('سررسیدگذشته'), findsOneWidget);
      expect(
        find.text('۵٬۰۰۰٬۰۰۰ تومان', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('۱ مورد تسویه‌نشده'), findsOneWidget);
      // This-week half: today's 500,000,000-Rial cheque.
      expect(find.text('سررسید این هفته'), findsOneWidget);
      expect(
        find.text('۵۰٬۰۰۰٬۰۰۰ تومان', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('۱ مورد تا ۷ روز آینده'), findsOneWidget);

      // The installments tab has nothing overdue or due this
      // week: honest zeros, never invented numbers.
      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(find.text('۰ مورد تسویه‌نشده'), findsOneWidget);
      expect(find.text('۰ مورد تا ۷ روز آینده'), findsOneWidget);
    });

    testWidgets('due badges name the day distance', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      expect(find.text('۳ روز سررسید گذشته'), findsOneWidget);
      expect(find.text('امروز'), findsOneWidget);
      expect(find.text('تسویه‌شده'), findsOneWidget);

      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(find.text('۱۰ روز دیگر'), findsOneWidget);

      await tester.tap(find.text('بدهی‌ها'));
      await tester.pumpAndSettle();
      expect(find.text('۳۰ روز دیگر'), findsOneWidget);
    });

    testWidgets('settled row is dimmed, struck through and badged',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      final title = tester.widget<Text>(_rowTitle('چک تسویه‌شده'));
      expect(title.style?.decoration, TextDecoration.lineThrough);
      final opacity = tester.widget<AnimatedOpacity>(
        find
            .ancestor(
              of: _rowTitle('چک تسویه‌شده'),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      );
      expect(opacity.opacity, 0.55);
      // The settled amount is the full amount, not a zero balance:
      // 50,000,000 Rial = ۵٬۰۰۰٬۰۰۰ تومان on the row.
      expect(find.text('۵٬۰۰۰٬۰۰۰'), findsNWidgets(2));
      expect(find.text('تسویه‌شده'), findsOneWidget);
    });

    testWidgets('tick tap settles in place and reopens exactly',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // Settle the overdue cheque with one tick tap.
      await tester.tap(find.bySemanticsLabel('تسویهٔ چک عقب‌افتاده'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('چک عقب‌افتاده تسویه شد'), findsOneWidget);
      expect(find.text('تسویه‌شده'), findsNWidgets(2));
      expect(find.text('۳ روز سررسید گذشته'), findsNothing);
      var obligations = await store.loadObligations();
      var cheque = obligations.firstWhere((o) => o.id == 'obl-overdue');
      expect(cheque.isSettled, isTrue);
      expect(cheque.settlements, hasLength(1));
      // The summary bar follows: nothing overdue any more.
      expect(find.text('۰ مورد تسویه‌نشده'), findsOneWidget);

      // Let the snackbar leave, then reopen with the same tick:
      // the settlement record is undone, the balance restored.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('بازگرداندن چک عقب‌افتاده'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('چک عقب‌افتاده به حالت باز برگشت'), findsOneWidget);
      expect(find.text('۳ روز سررسید گذشته'), findsOneWidget);
      obligations = await store.loadObligations();
      cheque = obligations.firstWhere((o) => o.id == 'obl-overdue');
      expect(cheque.isSettled, isFalse);
      expect(cheque.remainingRial, 50000000);
      expect(cheque.settlements, isEmpty);
      expect(find.text('۱ مورد تسویه‌نشده'), findsOneWidget);
    });

    testWidgets('live search filters and the search-empty state clears',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // Live: typing the counterparty narrows to her cheque.
      await tester.enterText(find.byType(TextField), 'سارا');
      await tester.pumpAndSettle();
      expect(_rowTitle('چک عقب‌افتاده'), findsOneWidget);
      expect(_rowTitle('چک امروز'), findsNothing);

      await tester.enterText(find.byType(TextField), 'ناموجود');
      await tester.pumpAndSettle();
      expect(find.text('تعهدی پیدا نشد'), findsOneWidget);
      expect(find.text('پاک کردن جستجو'), findsOneWidget);

      await tester.tap(find.text('پاک کردن جستجو'));
      await tester.pumpAndSettle();
      expect(_rowTitle('چک امروز'), findsOneWidget);
      expect(find.text('تعهدی پیدا نشد'), findsNothing);
    });

    testWidgets('due-range filter in the sheet narrows the list',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await _openFilters(tester);
      await tester.tap(find.widgetWithText(ParadiseChip, 'امروز'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نمایش نتایج'));
      await tester.pumpAndSettle();
      expect(_rowTitle('چک امروز'), findsOneWidget);
      expect(_rowTitle('چک عقب‌افتاده'), findsNothing);
      expect(_rowTitle('چک تسویه‌شده'), findsNothing);
    });

    testWidgets('status filter in the sheet narrows the list', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await _openFilters(tester);
      await tester.tap(find.widgetWithText(ParadiseChip, 'تسویه‌شده'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نمایش نتایج'));
      await tester.pumpAndSettle();
      expect(_rowTitle('چک تسویه‌شده'), findsOneWidget);
      expect(_rowTitle('چک امروز'), findsNothing);
    });

    testWidgets('custom range shows the from/to pickers', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await _openFilters(tester);
      await tester.tap(find.widgetWithText(ParadiseChip, 'بازهٔ دلخواه'));
      await tester.pumpAndSettle();
      expect(find.text('از'), findsOneWidget);
      expect(find.text('تا'), findsOneWidget);
    });

    testWidgets('sort in the sheet changes the order', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      // Nearest due first: the overdue cheque (50M) above
      // today's cheque (500M).
      final overdueY = tester.getCenter(_rowTitle('چک عقب‌افتاده')).dy;
      final todayY = tester.getCenter(_rowTitle('چک امروز')).dy;
      expect(overdueY, lessThan(todayY));

      await _openFilters(tester);
      await tester.tap(find.widgetWithText(ParadiseChip, 'مانده بیشتر'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('نمایش نتایج'));
      await tester.pumpAndSettle();

      // Largest remaining first now.
      final overdueY2 = tester.getCenter(_rowTitle('چک عقب‌افتاده')).dy;
      final todayY2 = tester.getCenter(_rowTitle('چک امروز')).dy;
      expect(todayY2, lessThan(overdueY2));
    });

    testWidgets('partial settlement stays reachable from the row sheet',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await tester.tap(_rowTitle('چک امروز'));
      await tester.pumpAndSettle();
      expect(find.text('ثبت تسویهٔ جزئی'), findsOneWidget);
      await tester.tap(find.text('ثبت تسویهٔ جزئی'));
      await tester.pumpAndSettle();
      expect(find.text('مبلغ تسویه (تومان)'), findsOneWidget);
      await tester.tap(find.text('انصراف'));
      await tester.pumpAndSettle();
    });

    testWidgets('a bounced cheque reads as bounced', (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      expect(find.text('برگشت خورده'), findsNothing);
      await tester.tap(_rowTitle('چک امروز'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('برگشت خورد'));
      await tester.pumpAndSettle();
      expect(find.text('برگشت خورده'), findsOneWidget);
    });

    testWidgets('header plus opens the new-obligation flow for the tab',
        (tester) async {
      final store = await _seedFull();
      await _pump(tester, store);

      await tester.tap(find.byIcon(Icons.add).first);
      await tester.pumpAndSettle();
      expect(find.text('عنوان'), findsOneWidget);
      expect(find.text('شمارهٔ چک'), findsOneWidget);
      await tester.tap(find.text('انصراف'));
      await tester.pumpAndSettle();
    });

    testWidgets('empty state per tab guides to the right action',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = Phase5Store(JsonStore());
      final now = _seedNow.millisecondsSinceEpoch;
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

      // No cheques at all: the cheques empty state with its own
      // action, and no summary bar or FAB duplicating it.
      expect(find.text('چکی ثبت نشده است'), findsOneWidget);
      expect(find.text('چک جدید'), findsOneWidget);
      expect(find.text('سررسیدگذشته'), findsNothing);

      await tester.tap(find.text('بدهی‌ها'));
      await tester.pumpAndSettle();
      expect(find.text('بدهی ثبت نشده است'), findsOneWidget);
      expect(find.text('بدهی جدید'), findsOneWidget);

      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(_rowTitle('قسط وام'), findsOneWidget);
      expect(find.text('قسطی ثبت نشده است'), findsNothing);
      expect(find.text('قسط جدید'), findsOneWidget);
    });
  });
}
