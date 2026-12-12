// Property files redesign tests (R-332 stage 5, approved
// prototype 04-files.png).
//
// The page head is the title with the live file count under it
// and NO trash icon (the deleted-files entry lives in the
// filter sheet). Search sits beside the filter button; exactly
// three deal chips (همه / فروش / اجاره) stay on the page and
// every other filter (type, status, sort) lives in the sheet.
// Each file is a large photo card: status badge on the start
// side of the photo, deal badge on the end side, title and
// city/district + code on the gradient, specs and the compact
// price under the photo. The «+ فایل جدید» pill FAB floats at
// the bottom. All names, codes and amounts are invented test
// data (money in Rial, as stored).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

final int _now = DateTime(2026, 12, 10, 12).millisecondsSinceEpoch;
const int _day = 24 * 60 * 60 * 1000;

List<PropertyFile> _files() => [
      PropertyFile(
        id: 'prop-sale',
        code: '104201',
        type: 'apartment',
        purpose: 'sale',
        title: 'آپارتمان ۱۱۰ متری، نورگیر جنوبی',
        city: 'اردبیل',
        address: 'شهرک آزادی',
        areaSqm: 110,
        rooms: 2,
        // 3.85 billion Toman total, 35 million Toman per metre.
        totalPriceRial: 38500000000,
        pricePerMetreRial: 350000000,
        createdAtMillis: _now - _day,
        updatedAtMillis: _now - _day,
      ),
      PropertyFile(
        id: 'prop-rent',
        code: '104202',
        type: 'apartment',
        purpose: 'rent',
        title: 'آپارتمان ۸۵ متری نزدیک دانشگاه',
        city: 'اردبیل',
        address: 'خیابان دانشگاه',
        areaSqm: 85,
        rooms: 2,
        // 300 million Toman deposit, 18 million Toman a month.
        rentDepositRial: 3000000000,
        monthlyRentRial: 180000000,
        createdAtMillis: _now - 2 * _day,
        updatedAtMillis: _now - 2 * _day,
      ),
      PropertyFile(
        id: 'prop-sold',
        code: '104203',
        type: 'land',
        purpose: 'sale',
        title: 'زمین مسکونی ۲۵۰ متری، دو بر',
        city: 'نمین',
        address: 'ورودی شهر',
        areaSqm: 250,
        totalPriceRial: 21000000000,
        status: 'sold',
        createdAtMillis: _now - 3 * _day,
        updatedAtMillis: _now - 3 * _day,
      ),
    ];

Future<Phase5Store> _seededStore() async {
  SharedPreferences.setMockInitialValues({});
  final store = Phase5Store(JsonStore());
  await store.saveProperties(_files());
  return store;
}

Future<void> _pumpPage(WidgetTester tester, Phase5Store store) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      theme: paradiseLightTheme(),
      home: PropertiesPage(key: UniqueKey(), store: store),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('R-332 stage 5 property files page', () {
    testWidgets(
        'header count, three chips, no trash icon, photo-card '
        'badges and compact prices', (tester) async {
      await _pumpPage(tester, await _seededStore());

      // Header: title + live count, no trash icon anywhere.
      expect(find.text('فایل‌های ملکی'), findsOneWidget);
      expect(find.text('۳ فایل'), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline), findsNothing);

      // Exactly three deal chips on the page — no chip wall.
      expect(find.byType(ParadiseChip), findsNWidgets(3));
      for (final label in ['همه', 'فروش', 'اجاره']) {
        expect(
          find.descendant(
            of: find.byType(ParadiseChip),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: label,
        );
      }

      // Search field with the prototype placeholder.
      expect(find.text('جست‌وجو: عنوان، کد، شهر…'), findsOneWidget);

      // Card badges: deal on one side, status on the other.
      // (فروش/اجاره also name the chips, so badges are counted
      // beyond the chip labels.)
      expect(find.text('فروش'), findsWidgets);
      expect(find.text('اجاره'), findsWidgets);
      expect(find.text('فعال'), findsWidgets);
      expect(find.text('فروخته‌شده'), findsOneWidget);

      // Compact prices, truncated, unit after the amount.
      expect(find.text('۳٫۸۵ میلیارد تومان'), findsOneWidget);
      expect(find.text('متری ۳۵ میلیون تومان'), findsOneWidget);
      expect(find.text('۱۸ میلیون تومان / ماه'), findsOneWidget);
      expect(find.text('ودیعه ۳۰۰ میلیون تومان'), findsOneWidget);

      // One-line specs with the real values.
      expect(find.textContaining('۱۱۰ متر'), findsWidgets);
      expect(find.textContaining('۲ خواب'), findsWidgets);
      expect(find.textContaining('آپارتمان'), findsWidgets);

      // The centred «+ فایل جدید» pill FAB.
      expect(find.text('فایل جدید'), findsOneWidget);
      expect(find.byIcon(Icons.add), findsOneWidget);
    });

    testWidgets('search filters live and the count follows', (tester) async {
      await _pumpPage(tester, await _seededStore());
      await tester.enterText(find.byType(TextField).first, 'زمین');
      await tester.pumpAndSettle();
      expect(find.text('۱ فایل'), findsOneWidget);
      expect(find.text('زمین مسکونی ۲۵۰ متری، دو بر'), findsOneWidget);
      expect(find.text('آپارتمان ۱۱۰ متری، نورگیر جنوبی'), findsNothing);

      await tester.enterText(find.byType(TextField).first, '');
      await tester.pumpAndSettle();
      expect(find.text('۳ فایل'), findsOneWidget);
    });

    testWidgets('deal chip اجاره keeps only the rent file', (tester) async {
      await _pumpPage(tester, await _seededStore());
      await tester.tap(
        find.descendant(
          of: find.byType(ParadiseChip),
          matching: find.text('اجاره'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('۱ فایل'), findsOneWidget);
      expect(find.text('آپارتمان ۸۵ متری نزدیک دانشگاه'), findsOneWidget);
      expect(find.text('آپارتمان ۱۱۰ متری، نورگیر جنوبی'), findsNothing);
    });

    testWidgets(
        'filter sheet opens, applies a type filter, badge counts '
        'it, clearing restores', (tester) async {
      await _pumpPage(tester, await _seededStore());
      await tester.tap(find.byIcon(Icons.tune_outlined));
      await tester.pumpAndSettle();

      // The sheet carries type, status, sort and the trash entry.
      expect(find.text('فیلتر فایل‌ها'), findsOneWidget);
      expect(find.text('نوع ملک'), findsOneWidget);
      expect(find.text('وضعیت'), findsOneWidget);
      expect(find.text('مرتب‌سازی'), findsOneWidget);
      expect(find.text('فایل‌های حذف‌شده'), findsOneWidget);

      // Pick زمین (the sheet chip is the last زمین text; the
      // card spec behind the sheet is the first), then show.
      await tester.tap(find.text('زمین').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('نمایش نتایج'));
      await tester.pumpAndSettle();
      expect(find.text('۱ فایل'), findsOneWidget);
      expect(find.text('زمین مسکونی ۲۵۰ متری، دو بر'), findsOneWidget);
      // The filter button carries the active-filter count.
      expect(find.text('۱'), findsOneWidget);

      // Clearing from the sheet restores the full list.
      await tester.tap(find.byIcon(Icons.tune_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('حذف فیلترها'));
      await tester.pumpAndSettle();
      expect(find.text('۳ فایل'), findsOneWidget);
      expect(find.text('۱'), findsNothing);
    });

    testWidgets('tapping a card opens the property detail', (tester) async {
      await _pumpPage(tester, await _seededStore());
      await tester.tap(find.text('آپارتمان ۱۱۰ متری، نورگیر جنوبی'));
      await tester.pumpAndSettle();
      expect(find.byType(PropertyDetailPage), findsOneWidget);
    });

    testWidgets('genuinely empty and filtered-empty are distinct states',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await _pumpPage(tester, Phase5Store(JsonStore()));
      // Genuinely empty: clean empty state, one CTA, no search,
      // no chips, no FAB.
      expect(find.text('۰ فایل'), findsOneWidget);
      expect(find.text('فایلی نیست'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(ParadiseChip), findsNothing);
      expect(find.text('فایل جدید'), findsOneWidget);

      // Filtered-empty: search stays, no-results copy, and
      // clearing brings the cards back.
      await _pumpPage(tester, await _seededStore());
      await tester.enterText(find.byType(TextField).first, 'ناموجود');
      await tester.pumpAndSettle();
      expect(find.text('فایلی پیدا نشد'), findsOneWidget);
      expect(find.text('فایلی نیست'), findsNothing);
      await tester.tap(find.text('برداشتن فیلترها'));
      await tester.pumpAndSettle();
      expect(find.text('۳ فایل'), findsOneWidget);
      expect(find.text('آپارتمان ۱۱۰ متری، نورگیر جنوبی'), findsOneWidget);
    });
  });
}
