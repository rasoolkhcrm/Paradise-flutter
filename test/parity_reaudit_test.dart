// Parity re-audit fixes: widget tests for the dashboard, assets
// and navigation fixes (R-184, R-167, R-174, R-196, R-212, R-030).
//
// Seeding follows test/screenshots_test.dart: both stores use the
// SharedPreferences-backed JsonStore, so the dashboard's own
// internal ledger reads the same seeded data.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: Scaffold(body: child),
  );
}

Future<void> _pumpDashboard(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final ledger = LedgerStore(backend: JsonStore());
  final store = Phase5Store(JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Tejarat',
      cardNumber: '5859831111222233',
      accountNumber: '0000012345',
      iban: '',
      balanceRial: 1000000000,
      id: 'acc-tejarat',
      lastSmsDateMillis: DateTime.now().millisecondsSinceEpoch,
    ),
  ]);
  await ledger.saveDocuments([
    LedgerDocument(
      id: 'doc-pending',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: -50000000,
      smsDateMillis: DateTime.now().millisecondsSinceEpoch,
      description: 'خرید',
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
    ),
  ]);
  await ledger.enqueuePendingReason('doc-pending');
  // The Dashboard prunes pending reasons whose SMS predates the
  // install moment (R-248, R-256). Record the moment in the past
  // first, so this seeded transaction — dated now — is genuinely
  // post-install and survives the prune; without this, the moment
  // recorded at page load is a few ms after the seed time and the
  // seeded transaction is pruned as historical.
  await ledger.recordInstallMomentIfAbsent(
    nowMillis: DateTime.now().millisecondsSinceEpoch - 60000,
  );
  await tester.pumpWidget(
    _wrap(
      DashboardPage(
        store: store,
        onOpenTab: (_) {},
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  group('R-184 needs-action row opens the Bank SMS review page', () {
    testWidgets('BankSmsPage opens on the needs-review tab by default',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        _wrap(
          BankSmsPage(
            ledger: LedgerStore(backend: MemoryLedgerBackend()),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('تراکنشی در انتظار بررسی نیست.'), findsOneWidget);
      expect(find.text('تراکنش ردشده‌ای نیست.'), findsNothing);
    });

    testWidgets('BankSmsPage initialTab opens the rejected view',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        _wrap(
          BankSmsPage(
            ledger: LedgerStore(backend: MemoryLedgerBackend()),
            initialTab: 3,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('تراکنش ردشده‌ای نیست.'), findsOneWidget);
      expect(find.text('تراکنشی در انتظار بررسی نیست.'), findsNothing);
    });

    testWidgets('tapping the pending-reasons row opens BankSmsPage',
        (tester) async {
      await _pumpDashboard(tester);
      expect(find.textContaining('در انتظار ثبت دلیل'), findsOneWidget);
      // The taller hero pushes the banner below the 600 px test
      // fold — bring it into view before tapping.
      await tester.ensureVisible(
        find.textContaining('در انتظار ثبت دلیل'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('در انتظار ثبت دلیل'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('پیامک‌های بانکی'), findsOneWidget);
      // The needs-review tab is open and shows the pending
      // transaction, not the empty state.
      expect(find.textContaining('بررسی ('), findsOneWidget);
      expect(find.text('خرید'), findsOneWidget);
    });
  });
  group('R-213 add button (R-332 stage 6: header + and pill FAB)', () {
    testWidgets('header + opens the dialog; pill FAB names the kind',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      await store.saveObligations([
        Obligation(
          id: 'obl-1',
          kind: 'cheque',
          title: 'چک تست',
          amountRial: 10000000,
          dueDateMillis: DateTime.now().millisecondsSinceEpoch + 86400000,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(ObligationsPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The header carries a + button for the current kind…
      expect(find.byTooltip('چک جدید'), findsOneWidget);
      // …and the dark pill FAB (prototype .fab) names the kind
      // once — never a full-width add button.
      expect(find.text('چک جدید'), findsOneWidget);
      await tester.tap(find.byTooltip('چک جدید'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The tap opened the add dialog for the current tab's kind
      // (its title is the second «چک جدید» on screen).
      expect(find.text('چک جدید'), findsNWidgets(2));
    });
  });

  group('R-209/R-368 nothing floats over the assets list', () {
    testWidgets('no FAB on assets; list padding is the page padding',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      await store.saveAssets([
        PersonalAsset(
          id: 'asset-1',
          kind: 'gold',
          name: 'طلای ۱۸ عیار',
          amount: 10,
          unit: 'گرم',
          purchasePriceRial: 80000000,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(AssetsPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      // R-368: the floating add pill covered the daily-rate
      // chart, so it is gone; the personal list needs only the
      // standard page padding at the bottom.
      await tester.tap(find.text('دارایی‌های شخصی'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(FloatingActionButton), findsNothing);
      final list = tester.widget<ListView>(find.byType(ListView).first);
      final padding = list.padding!.resolve(TextDirection.rtl);
      expect(padding.bottom, ParadiseSpacing.pagePadding);
    });
  });

  group('R-004 asset purchase date is editable', () {
    testWidgets('edit sheet shows the stored purchase date and keeps it',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      final bought = DateTime(2025, 5, 17).millisecondsSinceEpoch;
      await store.saveAssets([
        PersonalAsset(
          id: 'asset-1',
          kind: 'gold',
          name: 'طلای ۱۸ عیار',
          amount: 10,
          unit: 'گرم',
          purchasePriceRial: 80000000,
          purchaseAtMillis: bought,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(AssetsPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      // The asset card sits on the personal tab (R-252), so switch
      // to it first, then scroll it into view before tapping its
      // edit button.
      await tester.tap(find.text('دارایی‌های شخصی'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byTooltip('ویرایش'),
        300,
      );
      await tester.ensureVisible(find.byTooltip('ویرایش'));
      await tester.pump();
      await tester.tap(find.byTooltip('ویرایش'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The sheet shows the stored purchase date, not today.
      // Stage 8 date card: label and value are separate texts.
      expect(find.text('تاریخ خرید'), findsOneWidget);
      expect(find.text(phase5Date(bought)), findsOneWidget);
      // The date picker opens from the sheet.
      await tester.tap(find.text('تغییر'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(DatePickerDialog), findsOneWidget);
    });
  });

  group('R-035 asset edit has a description field', () {
    testWidgets('description is saved and shown on the card', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      await store.saveAssets([
        PersonalAsset(
          id: 'asset-1',
          kind: 'gold',
          name: 'طلای ۱۸ عیار',
          amount: 10,
          unit: 'گرم',
          purchasePriceRial: 80000000,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(AssetsPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      // The asset card sits on the personal tab (R-252), so switch
      // to it first, then scroll it into view before tapping its
      // edit button.
      await tester.tap(find.text('دارایی‌های شخصی'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byTooltip('ویرایش'),
        300,
      );
      await tester.ensureVisible(find.byTooltip('ویرایش'));
      await tester.pump();
      await tester.tap(find.byTooltip('ویرایش'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(
        find.widgetWithText(ParadiseTextField, 'توضیحات'),
        'خریداری‌شده برای هدیه',
      );
      // R-368 form is taller (helpers + live preview): scroll
      // the save button into view before tapping it.
      await tester.ensureVisible(find.text('ذخیره'));
      await tester.pump();
      await tester.tap(find.text('ذخیره'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final saved = await store.loadAssets();
      expect(saved.single.description, 'خریداری‌شده برای هدیه');
      expect(find.text('خریداری‌شده برای هدیه'), findsOneWidget);
    });
  });

  group('R-119 personal real-estate asset has a property kind', () {
    test('propertyKind survives a JSON round trip', () {
      final asset = PersonalAsset(
        id: 'asset-1',
        kind: 'other',
        name: 'ملک شخصی',
        amount: 1,
        unit: '',
        propertyKind: 'apartment',
      );
      final restored = PersonalAsset.fromJson(asset.toJson());
      expect(restored.propertyKind, 'apartment');
      // Old stored rows without the field read as unset.
      final legacy = PersonalAsset.fromJson({
        'id': 'asset-2',
        'kind': 'other',
        'name': 'ملک قدیمی',
        'amount': 1,
      });
      expect(legacy.propertyKind, '');
    });

    testWidgets('edit sheet lets the owner pick the property kind',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      await store.saveAssets([
        PersonalAsset(
          id: 'asset-1',
          kind: 'other',
          name: 'ملک شخصی',
          amount: 1,
          unit: '',
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(AssetsPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      // The asset card sits on the personal tab (R-252), so switch
      // to it first, then scroll it into view before tapping its
      // edit button.
      await tester.tap(find.text('دارایی‌های شخصی'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byTooltip('ویرایش'),
        300,
      );
      await tester.ensureVisible(find.byTooltip('ویرایش'));
      await tester.pump();
      await tester.tap(find.byTooltip('ویرایش'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The property kind is a chip row low in the sheet
      // (stage 8: chips instead of dropdowns), so scroll the
      // chip into view before tapping it.
      await tester.ensureVisible(find.text('آپارتمان').last);
      await tester.pump();
      await tester.tap(find.text('آپارتمان').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('آپارتمان'), findsWidgets);
      // The sheet is taller than the 600 px test viewport with the
      // extra property-kind row, so scroll the save button into
      // view before tapping it.
      await tester.ensureVisible(find.text('ذخیره'));
      await tester.pump();
      await tester.tap(find.text('ذخیره'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final saved = await store.loadAssets();
      expect(saved.single.propertyKind, 'apartment');
      expect(find.textContaining('آپارتمان'), findsWidgets);
    });
  });

  group('R-167 due reminders count in the bell badge', () {
    test('dueBadgeCount adds due reminders to obligation alerts', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      const day = 86400000;
      final obligations = [
        Obligation(
          id: 'obl-1',
          kind: 'cheque',
          title: 'چک سررسیدگذشته',
          amountRial: 1000,
          dueDateMillis: now - day,
        ),
        Obligation(
          id: 'obl-2',
          kind: 'debt',
          title: 'بدهی دور',
          amountRial: 1000,
          dueDateMillis: now + 30 * day,
        ),
      ];
      final reminders = [
        Reminder(id: 'rem-1', title: 'سررسیده', dueDateMillis: now - day),
        Reminder(id: 'rem-2', title: 'آینده', dueDateMillis: now + day),
        Reminder(
          id: 'rem-3',
          title: 'سررسیده ولی انجام‌شده',
          dueDateMillis: now - day,
          done: true,
        ),
      ];
      // 1 overdue obligation + 1 due reminder; the future
      // reminder, the far-future debt and the done reminder
      // do not count.
      expect(dueBadgeCount(obligations, reminders, now), 2);
      expect(dueReminderCount(reminders, now), 1);
    });

    testWidgets('dashboard bell badge includes a due reminder', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.now().millisecondsSinceEpoch;
      final store = Phase5Store(JsonStore());
      await store.saveObligations([
        Obligation(
          id: 'obl-1',
          kind: 'cheque',
          title: 'چک سررسیدگذشته',
          amountRial: 10000000,
          dueDateMillis: now - 86400000,
          createdAtMillis: now,
        ),
      ]);
      await store.saveReminders([
        Reminder(id: 'rem-1', title: 'یادآوری سررسیده', dueDateMillis: now),
        Reminder(
          id: 'rem-2',
          title: 'یادآوری آینده',
          dueDateMillis: now + 86400000,
        ),
      ]);
      await tester.pumpWidget(
        _wrap(
          DashboardPage(
            store: store,
            onOpenTab: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // 1 overdue obligation + 1 due reminder = badge 2.
      final badges = tester.widgetList<ParadiseBadge>(
        find.byType(ParadiseBadge),
      );
      expect(badges.map((b) => b.count), contains(2));
    });
  });

  group('R-331/R-332 «چک جدید» replaces the SMS-scan quick action', () {
    testWidgets('bank picker sheet then the obligations add dialog',
        (tester) async {
      await _pumpDashboard(tester);
      // The old tile is gone; the new one is on the dashboard.
      expect(find.text('اسکن پیامک'), findsNothing);
      expect(find.text('چک جدید'), findsOneWidget);
      // The tile can sit below the fold of the 600 px test
      // viewport — bring it into view before tapping.
      await tester.ensureVisible(find.text('چک جدید'));
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(200, 300), const Offset(0, 60));
      await tester.pumpAndSettle();
      await tester.tap(find.text('چک جدید'));
      await tester.pumpAndSettle();
      // R-332: a bank-picker sheet first — the owner's own
      // account bank (Tejarat) leads the list.
      expect(
          find.textContaining('بانک صادرکننده را انتخاب کنید'), findsOneWidget);
      expect(find.text('بانک تجارت'), findsOneWidget);
      await tester.tap(find.text('ادامه'));
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      // The pushed page is the obligations page, and its add
      // dialog opened by itself with the picked bank filled in.
      // The empty obligations list ALSO shows its «چک جدید»
      // empty-state CTA — hence two titles.
      expect(find.text('تعهدات'), findsOneWidget);
      expect(find.text('چک جدید'), findsNWidgets(2));
      expect(find.text('بانک تجارت'), findsOneWidget);
    });
  });

  group('R-174 needs-action comes before quick actions', () {
    testWidgets('needs-action banner sits above quick actions', (tester) async {
      await _pumpDashboard(tester);
      // R-332: soft needs-action banners (no section header);
      // the pending-reason banner carries the بررسی CTA. Its
      // position must still outrank the quick action tiles.
      final needsTop =
          tester.getTopLeft(find.textContaining('در انتظار ثبت دلیل')).dy;
      final quickTop = tester.getTopLeft(find.text('معاملهٔ جدید')).dy;
      expect(needsTop, lessThan(quickTop));
    });
  });

  group('R-196 hero chips show this Jalali month income/expense', () {
    testWidgets('chips come from bank transactions, own transfers excluded',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.now().millisecondsSinceEpoch;
      final store = Phase5Store(JsonStore());
      // R-349: the hero cash flow reads bank transactions over
      // the last 30 days, not the manual journal. The own
      // transfer must not leak into either side (R-118), and
      // the 40-days-ago income belongs to the previous window,
      // so it only moves the comparison percent.
      final ledger = LedgerStore(backend: JsonStore());
      LedgerDocument tx(
        String id,
        int amountRial,
        int atMillis, {
        bool ownTransfer = false,
      }) =>
          LedgerDocument(
            id: id,
            accountId: 'acc-1',
            kind: 'transaction',
            amountRial: amountRial,
            smsDateMillis: atMillis,
            description: 'پیامک بانکی',
            createdAtMillis: atMillis,
            isOwnTransfer: ownTransfer,
          );
      await ledger.saveDocuments([
        tx('doc-in', 540000000, now),
        tx('doc-out', -50000000, now),
        tx('doc-transfer', 1000000000, now, ownTransfer: true),
        tx('doc-old', 999000000, now - 40 * 86400000),
      ]);
      await tester.pumpWidget(
        _wrap(
          DashboardPage(
            store: store,
            onOpenTab: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('درآمد ۳۰ روز گذشته'), findsOneWidget);
      expect(find.text('هزینهٔ ۳۰ روز گذشته'), findsOneWidget);
      // 540,000,000 Rial = 54,000,000 Toman; 50,000,000 Rial =
      // 5,000,000 Toman. The previous window's income and the
      // own transfer must not leak into the current totals.
      expect(find.text('۵۴٬۰۰۰٬۰۰۰'), findsOneWidget);
      expect(find.text('۵٬۰۰۰٬۰۰۰'), findsWidgets);
      expect(find.text('۹۹٬۹۰۰٬۰۰۰'), findsNothing);
      expect(find.text('بانک‌ها'), findsNothing);
      expect(find.text('دارایی‌های شخصی'), findsNothing);
    });
  });

  group('R-212c daily-rate card on the Assets page', () {
    testWidgets('assets page shows the same rate card as the dashboard',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      await recordPriceHistory(
        TgjuPrices(
          quotes: {
            'price_dollar_rl': TgjuQuote(
              rateKey: 'price_dollar_rl',
              priceRial: 10000000,
            ),
            'geram18': TgjuQuote(rateKey: 'geram18', priceRial: 50000000),
          },
          fetchedAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await store.saveAssets([
        PersonalAsset(
          id: 'asset-1',
          kind: 'gold',
          name: 'طلای ۱۸ عیار',
          amount: 10,
          unit: 'گرم',
          purchasePriceRial: 80000000,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(AssetsPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      // The rate card sits on the personal tab (R-252), so switch
      // to it first, then scroll it into view before asserting on
      // it. The card type is unique; its title text is not (the
      // section header above it shares the same words).
      await tester.tap(find.text('دارایی‌های شخصی'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.byType(ParadiseRateCard),
        300,
      );
      // The rate card is on the page: the section title, the
      // dollar market and the offline tag (the live fetch fails
      // in tests, so the seeded history shows as last known).
      expect(find.text('نرخ روز'), findsWidgets);
      expect(find.text('دلار'), findsOneWidget);
      expect(find.text('دلار آمریکا · هر دلار'), findsOneWidget);
      expect(find.text('۱٬۰۰۰٬۰۰۰'), findsWidgets);
      expect(find.text('آفلاین'), findsOneWidget);
      // Switching to gold shows the gold market in place.
      await tester.ensureVisible(
        find.byKey(const ValueKey('rate-card-gold-toggle')),
      );
      await tester.pumpAndSettle();
      // ensureVisible parks it under the page header; pull the
      // list back down so the toggle is tappable.
      await tester.dragFrom(const Offset(400, 300), const Offset(0, 120));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('rate-card-gold-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('طلای ۱۸ عیار · هر گرم'), findsOneWidget);
      expect(find.text('۵٬۰۰۰٬۰۰۰'), findsWidgets);
    });
  });

  group('R-212f tab tap scrolls the page to the top', () {
    Future<Phase5Store> seedProperties(int count) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      await store.saveProperties([
        for (var i = 0; i < count; i++)
          PropertyFile(
            id: 'prop-$i',
            code: '10000$i',
            type: 'apartment',
            purpose: 'sale',
            title: 'ملک $i',
            totalPriceRial: 1000000000,
            createdAtMillis: DateTime.now().millisecondsSinceEpoch,
          ),
      ]);
      return store;
    }

    testWidgets('properties page scrolls to top on the signal', (tester) async {
      final store = await seedProperties(20);
      final signal = ValueNotifier<int>(0);
      await tester.pumpWidget(
        _wrap(PropertiesPage(store: store, scrollToTopSignal: signal)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // R-329: the page's FIRST ListView is now the horizontal
      // filter bar — the property list is the vertical one.
      final list = find
          .byWidgetPredicate(
            (widget) =>
                widget is ListView && widget.scrollDirection == Axis.vertical,
          )
          .first;
      await tester.drag(list, const Offset(0, -600));
      await tester.pump();
      final offsetBefore =
          tester.widget<ListView>(list).controller?.offset ?? 0;
      expect(offsetBefore, greaterThan(0));
      signal.value++;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.widget<ListView>(list).controller?.offset ?? -1,
        0,
      );
    });

    testWidgets('re-tapping the current home-shell tab scrolls to top',
        (tester) async {
      await seedProperties(20);
      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('fa'),
          home: HomeShell(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('فایل‌ها').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('فایل‌های ملکی'), findsOneWidget);
      // The FILES tab's own vertical list: its controller is the
      // one the tab-tap signal resets. Targeting the list directly
      // keeps the test independent of how many rows the initial
      // viewport happens to fit (which row is built first varies
      // between Flutter SDK versions).
      final filesList = find
          .descendant(
            of: find.byType(PropertiesPage),
            matching: find.byWidgetPredicate(
              (w) => w is ListView && w.scrollDirection == Axis.vertical,
            ),
          )
          .first;
      // Scroll the files list down by dragging the list itself.
      await tester.drag(filesList, const Offset(0, -600));
      await tester.pump();
      final offsetBefore =
          tester.widget<ListView>(filesList).controller?.offset ?? 0;
      expect(offsetBefore, greaterThan(0));
      // …then re-tap the same tab: the list returns to the top.
      await tester.tap(find.text('فایل‌ها').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.widget<ListView>(filesList).controller?.offset ?? -1,
        0,
      );
    });
  });

  group('R-212e deleted-files entry, in the filter sheet', () {
    testWidgets('trash entry opens the trash page', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = Phase5Store(JsonStore());
      // R-331: the search/filter row is hidden while the page
      // is genuinely empty, so the entry needs one file to
      // exist. R-332 stage 5: no trash icon in the header — the
      // deleted-files entry lives in the filter sheet.
      await store.saveProperties([
        PropertyFile(
          id: 'prop-1',
          code: '100001',
          type: 'apartment',
          purpose: 'sale',
          title: 'ملک ۱',
          totalPriceRial: 1000000000,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(_wrap(PropertiesPage(store: store)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      await tester.tap(find.byIcon(Icons.tune_outlined));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('فایل‌های حذف‌شده'), findsOneWidget);
      await tester.tap(find.text('فایل‌های حذف‌شده'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('سطل زباله'), findsOneWidget);
    });
  });

  group('R-348 total wealth excludes client listings, per-kind summary', () {
    testWidgets(
        'hero total is bank + personal assets; summary breaks out kinds',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final ledger = LedgerStore(backend: JsonStore());
      final store = Phase5Store(JsonStore());
      await ledger.saveAccounts([
        BankAccount(
          bankName: 'Tejarat',
          cardNumber: '5859831111222233',
          accountNumber: '0000012345',
          iban: '',
          balanceRial: 1000000000,
          id: 'acc-tejarat',
        ),
      ]);
      await store.saveAssets([
        PersonalAsset(
          id: 'a-gold',
          kind: 'gold',
          name: 'طلای ۱۸ عیار',
          amount: 10,
          purchasePriceRial: 80000000,
        ),
        PersonalAsset(
          id: 'a-coin',
          kind: 'coin',
          name: 'سکهٔ بهار آزادی',
          amount: 2,
          purchasePriceRial: 950000000,
        ),
      ]);
      await store.saveProperties([
        PropertyFile(
          id: 'prop-avail',
          code: '100001',
          type: 'apartment',
          purpose: 'sale',
          title: 'آپارتمان سرعین',
          totalPriceRial: 3000000000,
          status: 'available',
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
        PropertyFile(
          id: 'prop-sold',
          code: '100002',
          type: 'land',
          purpose: 'sale',
          title: 'زمین فروخته‌شده',
          totalPriceRial: 5000000000,
          status: 'sold',
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      ]);
      await tester.pumpWidget(
        _wrap(
          DashboardPage(
            store: store,
            onOpenTab: (_) {},
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      // R-348: 1,000,000,000 bank + 800,000,000 gold +
      // 1,900,000,000 coin = 3,700,000,000 Rial = 370,000,000
      // Toman. Neither listing price (available 3,000,000,000,
      // sold 5,000,000,000) enters the owner's wealth.
      expect(find.text('۳۷۰٬۰۰۰٬۰۰۰'), findsOneWidget);
      // Scroll the summary into view (the ListView builds lazily).
      // R-329 made the page rhythm taller, so a fixed drag no
      // longer lands on the summary — scroll until it shows.
      await tester.scrollUntilVisible(
        find.text('۸۰٬۰۰۰٬۰۰۰ تومان'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Per-kind lines replace the single 'طلا و سکه و ارز' line.
      expect(find.text('طلا و سکه و ارز'), findsNothing);
      expect(find.text('۸۰٬۰۰۰٬۰۰۰ تومان'), findsOneWidget);
      expect(find.text('۱۹۰٬۰۰۰٬۰۰۰ تومان'), findsOneWidget);
      // The listing row shows counts only; no summed listing
      // value sits next to the personal-asset totals.
      expect(find.text('۲ فایل (۱ فعال)'), findsOneWidget);
      expect(find.textContaining('۳۰۰٬۰۰۰٬۰۰۰ تومان'), findsNothing);
      expect(find.textContaining('۵۰۰٬۰۰۰٬۰۰۰ تومان'), findsNothing);
    });
  });
}
