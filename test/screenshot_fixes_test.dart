// Regression tests for the screenshot-review V2 fixes
// (pipeline step 3): chip clipping (M-1), area format (M-2),
// rejected-row contradiction (M-3), Latin file codes (M-4),
// carousel centring (M-5/P-1), clock drift, and the polish
// items P-2, P-3, P-4, P-9, P-10, P-11.
//
// The goldens in test/screenshots_test.dart capture these
// screens; these tests assert the underlying behaviour so a
// future change cannot silently reintroduce the flaw.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_transaction_row.dart';

import 'permission_channel_mock.dart';

/// Fixed "today" for the clock-pin tests: 2026-12-10 12:00, the
/// same day the screenshot harness seeds.
final DateTime _today = DateTime(2026, 12, 10, 12, 0);
int get _now => _today.millisecondsSinceEpoch;
int get _day => const Duration(days: 1).inMilliseconds;

/// In-memory [PinStore] (same pattern as test/pin_lock_test.dart).
class _MemoryPinStore implements PinStore {
  String? record;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    record = null;
    return true;
  }
}

class _FakeSmsService extends SmsService {
  _FakeSmsService() : super(forAndroidOverride: true);

  @override
  Future<bool> get isPermissionGranted async => true;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async =>
      const [];
}

class _FakeGateSmsService extends SmsService {
  _FakeGateSmsService() : super(forAndroidOverride: true);

  @override
  Future<bool> get isPermissionGranted async => true;
}

Future<Phase5Store> _seedObligationsAndReminders() async {
  final store = Phase5Store(JsonStore());
  await store.saveObligations([
    Obligation(
      id: 'obl-1',
      kind: 'cheque',
      title: 'چک بانک تجارت — علی محمدی',
      amountRial: 2000000000,
      dueDateMillis: _now + 2 * _day,
      personName: 'علی محمدی',
      createdAtMillis: _now - 5 * _day,
    ),
    Obligation(
      id: 'obl-2',
      kind: 'cheque',
      title: 'چک سررسید گذشته',
      amountRial: 1500000000,
      dueDateMillis: _now - 3 * _day,
      personName: 'سارا کریمی',
      createdAtMillis: _now - 5 * _day,
    ),
    Obligation(
      id: 'obl-3',
      kind: 'installment',
      title: 'قسط وام مسکن',
      amountRial: 800000000,
      paidRial: 400000000,
      dueDateMillis: _now + 10 * _day,
      status: 'partial',
      createdAtMillis: _now - 5 * _day,
    ),
    Obligation(
      id: 'obl-4',
      kind: 'debt',
      title: 'بدهی به سارا کریمی',
      amountRial: 3000000000,
      dueDateMillis: _now + 30 * _day,
      personName: 'سارا کریمی',
      createdAtMillis: _now - 5 * _day,
    ),
    Obligation(
      id: 'obl-5',
      kind: 'cheque',
      title: 'چک تسویه‌شده',
      amountRial: 500000000,
      paidRial: 500000000,
      dueDateMillis: _now - _day,
      status: 'settled',
      createdAtMillis: _now - 5 * _day,
    ),
  ]);
  await store.saveReminders([
    Reminder(id: 'rem-1', title: 'تماس با علی محمدی', dueDateMillis: _now),
    Reminder(
      id: 'rem-2',
      title: 'پیگیری چک سررسید',
      dueDateMillis: _now + _day,
    ),
    Reminder(
      id: 'rem-3',
      title: 'تمدید بیمه',
      dueDateMillis: _now - _day,
      done: true,
    ),
  ]);
  return store;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(clearPermissionMock);

  group('M-2 area format', () {
    test('whole areas show with no fractional part', () {
      expect(formatAreaSqm(120), '۱۲۰');
      expect(formatAreaSqm(85), '۸۵');
      expect(formatAreaSqm(500), '۵۰۰');
    });

    test('real fractions keep only significant decimals', () {
      expect(formatAreaSqm(120.5), '۱۲۰.۵');
      expect(formatAreaSqm(120.50), '۱۲۰.۵');
      expect(formatAreaSqm(85.25), '۸۵.۲۵');
    });
  });

  group('M-3 rejected rows', () {
    testWidgets('a rejected row shows only the rejected state', (tester) async {
      final doc = LedgerDocument(
        id: 'doc-rejected',
        accountId: 'acc-melli',
        kind: 'transaction',
        amountRial: -500000000,
        statedBalanceRial: 4000000000,
        smsDateMillis: _now - 2 * _day,
        description: 'برداشت وجه',
        createdAtMillis: _now - 2 * _day,
        rejected: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: Scaffold(
            body: ParadiseTransactionRow(
              doc: doc,
              accountLabel: 'بانک ملی',
              locale: 'fa',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The detail lines render as one joined Text, so the
      // assertions use textContaining, not exact text.
      expect(find.textContaining('در انتظار دلیل'), findsNothing);
      expect(find.textContaining('رد شده'), findsOneWidget);
    });

    testWidgets('a non-rejected reason-less row still waits for a reason',
        (tester) async {
      final doc = LedgerDocument(
        id: 'doc-pending',
        accountId: 'acc-tejarat',
        kind: 'transaction',
        amountRial: -1250000000,
        smsDateMillis: _now,
        description: 'خرید سوپرمارکت',
        createdAtMillis: _now,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: Scaffold(
            body: ParadiseTransactionRow(
              doc: doc,
              accountLabel: 'بانک تجارت',
              locale: 'fa',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('در انتظار دلیل'), findsOneWidget);
      expect(find.textContaining('رد شده'), findsNothing);
    });
  });

  group('M-4 file codes are Persian digits', () {
    testWidgets('accounting reports show no Latin-digit file code',
        (tester) async {
      final store = Phase5Store(JsonStore());
      await store.saveDeals([
        Deal(
          id: 'deal-1',
          propertyId: 'prop-1',
          propertyCode: '482913',
          kind: 'sell',
          finalPriceRial: 54000000000,
          totalCommissionRial: 1080000000,
          buyerName: 'علی محمدی',
          sellerName: 'سارا کریمی',
          status: 'active',
          receipts: [
            CommissionReceipt(
              id: 'rcpt-1',
              amountRial: 540000000,
              dateMillis: _now - 2 * _day,
            ),
          ],
          createdAtMillis: _now - 5 * _day,
          updatedAtMillis: _now - 2 * _day,
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: AccountingPage(store: store, now: () => _today),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('گزارش‌ها'));
      await tester.pumpAndSettle();
      expect(find.textContaining('فایل ۴۸۲۹۱۳'), findsWidgets);
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final data = text.data ?? '';
        if (data.contains('فایل')) {
          expect(
            data.contains(RegExp('[0-9]')),
            isFalse,
            reason: 'Latin digits in file code: $data',
          );
        }
      }
    });

    testWidgets('trash titles fall back to a Persian file code',
        (tester) async {
      final store = Phase5Store(JsonStore());
      await store.saveTrash([
        TrashRecord(
          id: 'trash-1',
          kind: 'property',
          entityId: 'prop-2',
          data: {'propertyCode': '482913'},
          deletedAtMillis: _now - _day,
          reason: 'فایل تکراری',
        ),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: TrashPage(store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('۴۸۲۹۱۳'), findsOneWidget);
      expect(find.textContaining('482913'), findsNothing);
    });
  });

  group('clock drift: the pinned clock rules the goldens', () {
    testWidgets(
        'dashboard reminder count follows the pinned day, '
        'not the real clock', (tester) async {
      final store = await _seedObligationsAndReminders();
      Future<void> pump(DateTime day) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('fa'),
            theme: paradiseLightTheme(),
            home: Scaffold(
              body: DashboardPage(
                store: store,
                onOpenTab: (_) {},
                now: () => day,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // On the pinned day only rem-1 is due.
      await pump(_today);
      expect(find.text('۱ یادآوری سررسیده دارید.'), findsOneWidget);
      expect(find.text('۲ یادآوری سررسیده دارید.'), findsNothing);

      // Two days later rem-2 is due too — the same seed, the same
      // code, a different pinned day. Without the pin this flip
      // happened when the real clock passed noon on 2026-12-11.
      await pump(DateTime(2026, 12, 12, 12, 0));
      expect(find.text('۲ یادآوری سررسیده دارید.'), findsOneWidget);
      expect(find.text('۱ یادآوری سررسیده دارید.'), findsNothing);
    });

    testWidgets(
        'obligations hero hides the zero today-chip on the '
        'pinned day and shows it when a due lands today', (tester) async {
      final store = await _seedObligationsAndReminders();
      Future<void> pump(DateTime day) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('fa'),
            theme: paradiseLightTheme(),
            home: ObligationsPage(store: store, now: () => day),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pump(_today);
      // 'امروز' appears once: the due-range filter chip only —
      // the hero's zero today-chip is hidden (P-3/P-10).
      expect(find.text('امروز'), findsOneWidget);

      // 2026-12-12 is obl-1's due day.
      await pump(DateTime(2026, 12, 12, 12, 0));
      // Now twice: the filter chip plus the hero's today-chip.
      expect(find.text('امروز'), findsNWidgets(2));
    });
  });

  group('P-10 obligations hero follows the tab', () {
    testWidgets(
        'installments tab headlines the installment, '
        'not a cheque', (tester) async {
      final store = await _seedObligationsAndReminders();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: ObligationsPage(store: store, now: () => _today),
        ),
      );
      await tester.pumpAndSettle();
      // Cheques tab (default): the nearest due is a cheque.
      expect(find.text('چک سررسید گذشته'), findsWidgets);
      await tester.tap(find.text('اقساط'));
      await tester.pumpAndSettle();
      expect(find.text('قسط وام مسکن'), findsWidgets);
      expect(find.text('چک سررسید گذشته'), findsNothing);
    });
  });

  group('M-1 chips are never cut mid-word at 360 px', () {
    Future<void> pumpAt360(WidgetTester tester, Widget page) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: page,
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Wrapped rows (the Deals page still wraps): fully on screen.
    void expectWholeOnScreen(WidgetTester tester, String label) {
      final rect = tester.getRect(find.text(label));
      expect(rect.left, greaterThanOrEqualTo(0), reason: label);
      expect(rect.right, lessThanOrEqualTo(360), reason: label);
    }

    /// R-329: the filter rows are ONE horizontal scrolling bar — a
    /// chip peeking at the row's end is the scroll affordance. The
    /// M-1 intent survives: every chip can be scrolled FULLY into
    /// view and its label is never ellipsized mid-word.
    Future<void> expectScrollableWhole(
      WidgetTester tester,
      String label,
    ) async {
      final horizontal = find.byWidgetPredicate(
        (widget) => widget is Scrollable && widget.axis == Axis.horizontal,
      );
      // The filter bar is the horizontal scrollable that CAN
      // scroll (maxScrollExtent > 0); other horizontal
      // scrollables (an app-bar row) do not move.
      final bars = tester.stateList<ScrollableState>(horizontal).where(
            (state) => state.position.maxScrollExtent > 0,
          );
      final bar = bars.isEmpty ? null : bars.first;
      // RTL: the later chips sit to the LEFT; dragging the finger
      // LEFT scrolls forward and brings them into the viewport. A
      // lazily built chip appears once its slot nears the
      // viewport, so keep dragging until it is FULLY inside.
      for (var i = 0; i < 12; i++) {
        final found = find.text(label).evaluate();
        if (found.isNotEmpty) {
          final rect = tester.getRect(find.text(label));
          if (rect.left >= 0 && rect.right <= 360) break;
        }
        await tester.drag(
          find.byWidgetPredicate((widget) => widget == bar?.widget),
          const Offset(-180, 0),
        );
        await tester.pump();
      }
      expect(find.text(label), findsOneWidget, reason: label);
      final rect = tester.getRect(find.text(label));
      expect(rect.left, greaterThanOrEqualTo(0), reason: label);
      expect(rect.right, lessThanOrEqualTo(360), reason: label);
    }

    testWidgets('obligations chips scroll whole into view', (tester) async {
      await pumpAt360(
        tester,
        ObligationsPage(
          store: Phase5Store(JsonStore()),
          now: () => _today,
        ),
      );
      await expectScrollableWhole(tester, 'این ماه');
      await expectScrollableWhole(tester, 'سررسیدگذشته');
    });

    testWidgets('properties chips are whole, sheet chips too', (tester) async {
      // R-331: an empty page no longer shows the filter chips
      // (nothing to filter), so the chips test seeds one file.
      // R-332 stage 5: exactly three deal chips on the page; the
      // type/status chips moved into the filter sheet, where
      // they wrap whole.
      final store = Phase5Store(JsonStore());
      await store.saveProperties([
        PropertyFile(
          id: 'prop-1',
          code: '482913',
          type: 'land',
          purpose: 'sale',
          title: 'زمین ۵۰۰ متری، سرعین',
          address: 'جادهٔ سرعین',
          areaSqm: 500,
          totalPriceRial: 30000000000,
          createdAtMillis: _now - 5 * _day,
          updatedAtMillis: _now - 5 * _day,
        ),
      ]);
      await pumpAt360(
        tester,
        PropertiesPage(store: store),
      );
      // The deal chips are the FIRST همه/فروش/اجاره texts (the
      // card badges behind them repeat فروش/اجاره).
      for (final label in ['همه', 'فروش', 'اجاره']) {
        final rect = tester.getRect(find.text(label).first);
        expect(rect.left, greaterThanOrEqualTo(0), reason: label);
        expect(rect.right, lessThanOrEqualTo(360), reason: label);
      }
      await tester.tap(find.byIcon(Icons.tune_outlined));
      await tester.pumpAndSettle();
      // The sheet's زمین chip is the LAST زمین text (the card's
      // type spec behind the sheet is the first).
      final landChip = tester.getRect(find.text('زمین').last);
      expect(landChip.left, greaterThanOrEqualTo(0));
      expect(landChip.right, lessThanOrEqualTo(360));
      expectWholeOnScreen(tester, 'اجاره‌داده‌شده');
    });

    testWidgets('deals chips are whole', (tester) async {
      await pumpAt360(tester, DealsPage(store: Phase5Store(JsonStore())));
      expectWholeOnScreen(tester, 'لغوشده');
      expectWholeOnScreen(tester, 'تکمیل‌شده');
    });
  });

  group('P-2 keypad zero sits under 8', () {
    testWidgets('the ۰ key is centred under ۸', (tester) async {
      final store = _MemoryPinStore();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: PinLock(
            auth: PinAuth(store: store, iterations: 100, now: () => _today),
            now: () => _today,
            child: const Text('bank accounts page'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final zeroX = tester.getCenter(find.text('۰')).dx;
      final eightX = tester.getCenter(find.text('۸')).dx;
      expect((zeroX - eightX).abs(), lessThan(2));
    });
  });

  group('P-9 permission gate: granted is a check, never a number', () {
    testWidgets(
        'granted steps show a check; the current step '
        'shows its number', (tester) async {
      installPermissionMock(notificationStatus: 1, batteryStatus: 0);
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: PermissionGate(
            smsService: _FakeGateSmsService(),
            child: const Text('inside'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Notifications + SMS granted: two green checks.
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
      // No granted step shows a number: ۱ and ۲ must not appear.
      expect(find.text('۱'), findsNothing);
      expect(find.text('۲'), findsNothing);
      // The current step (battery, step 3) shows its number.
      expect(find.text('۳'), findsOneWidget);
    });
  });

  group('P-11 disabled button stays readable', () {
    testWidgets(
        'disabled label uses the readable secondary text '
        'colour, light and dark', (tester) async {
      Future<Color?> labelColor(ThemeMode mode) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('fa'),
            theme: paradiseLightTheme(),
            darkTheme: paradiseDarkTheme(),
            themeMode: mode,
            home: const Scaffold(
              body: ParadiseButton(
                label: 'تکمیل معامله و بایگانی فایل',
                onPressed: null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final text = tester.widget<Text>(
          find.text('تکمیل معامله و بایگانی فایل'),
        );
        return text.style?.color;
      }

      expect(await labelColor(ThemeMode.light), ParadiseColors.textSecondary);
      expect(
        await labelColor(ThemeMode.dark),
        ParadiseColors.darkTextSecondary,
      );
    });
  });

  group('M-5/P-1 carousel: one full centred card, no peek', () {
    testWidgets(
        'the card is centred at 1280 px with no neighbour '
        'text visible', (tester) async {
      final ledger = LedgerStore(backend: JsonStore());
      await ledger.saveAccounts([
        BankAccount(
          bankName: 'Tejarat',
          cardNumber: '5859831111222233',
          accountNumber: '0000012345',
          iban: 'IR820180000000000012345678',
          balanceRial: 12345678900,
          holderName: 'میلاد رسولی',
          id: 'acc-tejarat',
          sender: 'Tejarat',
          lastSmsDateMillis: _now,
        ),
        BankAccount(
          bankName: 'Melli',
          cardNumber: '6037991122334455',
          accountNumber: '0000098765',
          iban: 'IR120170000000000009876543',
          balanceRial: 4500000000,
          holderName: 'میلاد رسولی',
          id: 'acc-melli',
          sender: 'Melli',
          lastSmsDateMillis: _now - _day,
        ),
        BankAccount(
          bankName: 'Blu',
          cardNumber: '6219861234567890',
          accountNumber: '0000055555',
          iban: 'IR080560000000000005555555',
          balanceRial: 2500000000,
          id: 'acc-blu',
          sender: 'Blu',
          lastSmsDateMillis: _now - _day,
        ),
      ]);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: BankAccountsPage(
            smsService: _FakeSmsService(),
            phase5Store: Phase5Store(JsonStore()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final cardRect = tester.getRect(
        find.byType(ParadiseBankCard).first,
      );
      // The 560 dp pager is centred in the 1280 px window.
      expect((cardRect.center.dx - 640).abs(), lessThan(2));
      // The next card is not even built while page 1 shows, so
      // no cut-off neighbour text can appear. R-332: card names
      // are Persian only.
      expect(find.text('بانک ملی'), findsNothing);
      expect(find.text('بانک بلو'), findsNothing);
      expect(find.text('Melli'), findsNothing);
      expect(find.text('Blu'), findsNothing);
    });
  });
}
