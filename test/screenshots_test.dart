// Screenshot harness — second-pass UI/UX review (docs/SCREENSHOT_REVIEW.md).
//
// Pumps every redesigned screen in light + dark themes at phone
// sizes (360x800 and 412x915 portrait) and at a Windows-ish size
// (1280x800) where the layout differs, and captures REAL rendered
// pixels with matchesGoldenFile into test/goldens/.
//
// Run: flutter test test/screenshots_test.dart --update-goldens
// (first run, or after a visual change). Afterwards plain
// `flutter test` compares against the committed goldens, so the
// harness is a lasting visual-regression asset. The goldens were
// generated on this VM (Flutter 3.50.2, Vazirmatn bundled); a
// different machine may render sub-pixel differences.
//
// Patterns reused from the existing widget tests: SharedPreferences
// mocks, the FakeSmsService from sms_auto_discovery_test.dart, the
// MemoryPinStore from pin_lock_test.dart, Phase5Store/LedgerStore
// seeded through JsonStore. No new app logic, no backend: screens
// that need a server (share links, live TGJU prices, map tiles)
// render their offline/error states, which is what is captured.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'isolate_test_helpers.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/biometric_auth.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/pages/account_discovery_page.dart';
import 'package:paradise/pages/account_history_page.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/data_wipe_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/home_shell.dart';
import 'package:paradise/pages/map_picker_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/photo_cleanup_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/pages/share_page.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Fake SMS service: Android behaviour on the host, with a canned
/// inbox (same pattern as test/sms_auto_discovery_test.dart).

/// Fake enrolled fingerprint for the PIN goldens: available, but
/// never actually authenticates (the goldens only show the
/// button, nobody taps it).
class _AvailableBiometrics implements BiometricAuth {
  @override
  Future<bool> get isAvailable async => true;

  @override
  Future<bool> authenticate() async => false;
}

class FakeSmsService extends SmsService {
  FakeSmsService({required this.inbox, this.granted = true})
      : super(forAndroidOverride: true);

  final List<SmsRecord> inbox;
  final bool granted;

  @override
  Future<bool> get isPermissionGranted async => granted;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async {
    // Same paging contract as the real service (R-123): newest
    // first, at most [limit] rows, capped at [beforeDateMillis].
    final rows = inbox
        .where(
          (m) => beforeDateMillis == null || m.dateMillis <= beforeDateMillis,
        )
        .toList()
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    return rows.take(limit).toList();
  }

  @override
  Future<bool> startListening(
          {required void Function(SmsRecord) onMessage}) async =>
      true;
}

/// In-memory [PinStore] (same pattern as test/pin_lock_test.dart).
class MemoryPinStore implements PinStore {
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

const Size _phone360 = Size(360, 800);
const Size _phone412 = Size(412, 915);
const Size _windows = Size(1280, 800);

/// Fixed "today" for every seeded date, so the goldens are stable.
final DateTime _today = DateTime(2026, 12, 10, 12, 0);
int get _now => _today.millisecondsSinceEpoch;
int get _day => const Duration(days: 1).inMilliseconds;

/// The capture target: everything under it is one RepaintBoundary,
/// so matchesGoldenFile captures the whole screen.
const Key _shotKey = Key('screenshot-shot');

/// Pumps [screen] at [size] in [mode] and waits for animations
/// (count-up money, staggered entrances) to settle. A never-settling
/// frame source (live map tiles, a slow network fetch) must not fail
/// the screenshot: the timeout is caught and whatever rendered is
/// captured.
///
/// The localization delegates are the same as the real app entry
/// point (lib/main.dart): without them the ambient Directionality
/// is LTR even with locale 'fa', and every screenshot would show
/// the wrong layout direction. Golden capture is always 1x logical
/// pixels, so the device pixel ratio is pinned to 1.0 and the view
/// size is the logical size directly (the test view defaults to a
/// 3.0 ratio, which would shrink the layout to a third of the
/// intended width).
Future<void> _pumpScreen(
  WidgetTester tester,
  Widget screen, {
  required Size size,
  required ThemeMode mode,
  double textScale = 1.0,
  bool allowUnsettled = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      theme: paradiseLightTheme(),
      darkTheme: paradiseDarkTheme(),
      themeMode: mode,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: RepaintBoundary(key: _shotKey, child: screen),
    ),
  );
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );
  } on FlutterError {
    // A never-settling screen must not be masked by the harness
    // (audit F-42): only the live-tile map may stay unsettled.
    if (!allowUnsettled) rethrow;
  }
  // pumpAndSettle stops as soon as no frame is scheduled, which can
  // be before a stagger Timer fires (the timer itself schedules no
  // frame). Advance fake time explicitly so every delayed entrance
  // (max 120 ms + 250 ms) and count-up (400 ms) finishes.
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
  // Real async I/O (dart:io, e.g. the photo-cleanup directory scan)
  // does not advance on the fake clock, so pumpAndSettle can return
  // before it finishes and the screen is captured still loading.
  // Give real time a chance to complete, then rebuild once.
  await tester.runAsync(
    () => Future.delayed(const Duration(milliseconds: 300)),
  );
  await tester.pump();
  // A load that only finished during the real-time wait above
  // builds its staggered entrances after the 500 ms pumps already
  // ran, so they would be captured at opacity 0. Advance fake
  // time once more so anything that just appeared finishes.
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

Future<void> _shot(WidgetTester tester, String name) async {
  await expectLater(
    find.byKey(_shotKey),
    matchesGoldenFile('goldens/$name.png'),
  );
}

/// One screen under test: how to build it from seeded data, which
/// sizes/themes to capture, and whether the Windows size applies.
class _ScreenSpec {
  const _ScreenSpec(
    this.name,
    this.build, {
    this.withData = true,
    this.phone412 = true,
    this.windows = false,
    this.withDashboardHistory = false,
  });

  final String name;
  final FutureOr<Widget> Function(_Seed seed) build;
  final bool withData;
  final bool phone412;
  final bool windows;

  /// Dashboard goldens also seed last month's journal and 21
  /// days of TGJU history, so the hero percent lines and the
  /// rate card render their real-data states.
  final bool withDashboardHistory;
}

class _Seed {
  _Seed({required this.store, required this.ledger});

  final Phase5Store store;
  final LedgerStore ledger;
}

/// Seeds realistic local data through the real stores (ledger +
/// Phase 5). Amounts are Rial; the screens display truncated Toman.
/// Dates are relative to the fixed [_today] so Jalali labels are
/// stable. Nothing here is the owner's real data: names, numbers
/// and amounts are invented.
Future<_Seed> _seedScreenshotData({
  bool withData = true,
  bool withDashboardHistory = false,
}) async {
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  if (!withData) return _Seed(store: store, ledger: ledger);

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
  // The three seeded accounts were discovered from their banks'
  // SMS senders (automatic sender discovery, R-029), so the
  // monitored-senders counter in Settings shows them.
  await ledger.saveMonitoredSenders(['Tejarat', 'Melli', 'Blu']);
  await ledger.saveDocuments([
    LedgerDocument(
      id: 'doc-in-salary',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: 5000000000,
      statedBalanceRial: 12345678900,
      smsDateMillis: _now - 3600000 * 2,
      description: 'واریز حقوق',
      createdAtMillis: _now - 3600000 * 2,
      reason: 'حقوق',
    ),
    LedgerDocument(
      id: 'doc-out-market',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: -1250000000,
      statedBalanceRial: 7345678900,
      smsDateMillis: _now - 3600000 * 3,
      description: 'خرید سوپرمارکت',
      createdAtMillis: _now - 3600000 * 3,
    ),
    LedgerDocument(
      id: 'doc-out-rent',
      accountId: 'acc-melli',
      kind: 'transaction',
      amountRial: -750000000,
      statedBalanceRial: 4500000000,
      smsDateMillis: _now - _day,
      description: 'برداشت وجه',
      createdAtMillis: _now - _day,
      reason: 'اجاره',
    ),
    LedgerDocument(
      id: 'doc-in-blu',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: 2000000000,
      statedBalanceRial: 2500000000,
      smsDateMillis: _now - _day - 3600000,
      description: 'واریز',
      createdAtMillis: _now - _day - 3600000,
    ),
    // Odd Rial amount: 9,999,999.9 Toman must display truncated
    // as ۹٬۹۹۹٬۹۹۹, never rounded up.
    LedgerDocument(
      id: 'doc-out-odd',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: -99999999,
      statedBalanceRial: 7245678901,
      smsDateMillis: _now - 3 * _day,
      description: 'خرید آنلاین',
      createdAtMillis: _now - 3 * _day,
      reason: 'خرید',
    ),
    LedgerDocument(
      id: 'doc-rejected',
      accountId: 'acc-melli',
      kind: 'transaction',
      amountRial: -500000000,
      statedBalanceRial: 4000000000,
      smsDateMillis: _now - 2 * _day,
      description: 'برداشت وجه',
      createdAtMillis: _now - 2 * _day,
      rejected: true,
    ),
  ]);

  final properties = [
    PropertyFile(
      id: 'prop-1',
      code: '482913',
      type: 'apartment',
      purpose: 'sale',
      title: 'آپارتمان ۱۲۰ متری، سرعین',
      address: 'خیابان اصلی، پلاک ۱۲',
      areaSqm: 120,
      rooms: 3,
      floor: 2,
      totalFloors: 5,
      pricePerMetreRial: 450000000,
      totalPriceRial: 54000000000,
      ownerName: 'علی محمدی',
      ownerPhone: '09123456789',
      createdAtMillis: _now - 5 * _day,
      updatedAtMillis: _now - 5 * _day,
    ),
    PropertyFile(
      id: 'prop-2',
      code: '482914',
      type: 'land',
      purpose: 'sale',
      title:
          'زمین ۵۰۰ متری با سند تک‌برگ در اردبیل با چشم‌انداز کوهستان و دسترسی آسفالت',
      address: 'جادهٔ سرعین',
      areaSqm: 500,
      totalPriceRial: 30000000000,
      ownerName: 'سارا کریمی',
      ownerPhone: '09129876543',
      createdAtMillis: _now - 4 * _day,
      updatedAtMillis: _now - 4 * _day,
    ),
    PropertyFile(
      id: 'prop-3',
      code: '482915',
      type: 'apartment',
      purpose: 'rent',
      title: 'آپارتمان ۸۵ متری، سرعین',
      address: 'میدان مرکزی',
      areaSqm: 85,
      rooms: 2,
      floor: 1,
      totalFloors: 3,
      rentDepositRial: 5000000000,
      monthlyRentRial: 300000000,
      ownerName: 'رضا احمدی',
      ownerPhone: '09120001122',
      status: 'rented',
      createdAtMillis: _now - 3 * _day,
      updatedAtMillis: _now - 3 * _day,
    ),
  ];
  await store.saveProperties(properties);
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
    Deal(
      id: 'deal-2',
      propertyId: 'prop-3',
      propertyCode: '482915',
      kind: 'rent',
      finalPriceRial: 5000000000,
      totalCommissionRial: 150000000,
      buyerName: 'رضا احمدی',
      sellerName: 'علی محمدی',
      status: 'completed',
      receipts: [
        CommissionReceipt(
          id: 'rcpt-2',
          amountRial: 150000000,
          dateMillis: _now - _day,
        ),
      ],
      createdAtMillis: _now - 3 * _day,
      updatedAtMillis: _now - _day,
      completedAtMillis: _now - _day,
    ),
  ]);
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
  await store.saveAssets([
    PersonalAsset(
      id: 'asset-1',
      kind: 'gold',
      name: 'طلای ۱۸ عیار',
      amount: 12.5,
      unit: 'گرم',
      purchasePriceRial: 85000000,
      rateKey: 'geram18',
      createdAtMillis: _now - 30 * _day,
    ),
    PersonalAsset(
      id: 'asset-2',
      kind: 'coin',
      name: 'سکهٔ بهار آزادی',
      amount: 5,
      unit: 'عدد',
      purchasePriceRial: 950000000,
      rateKey: 'sekeb',
      createdAtMillis: _now - 30 * _day,
    ),
    PersonalAsset(
      id: 'asset-3',
      kind: 'dollar',
      name: 'دلار آمریکا',
      amount: 1000,
      unit: 'دلار',
      purchasePriceRial: 1150000,
      rateKey: 'price_dollar_rl',
      createdAtMillis: _now - 30 * _day,
    ),
    PersonalAsset(
      id: 'asset-4',
      kind: 'cash',
      name: 'پول نقد',
      amount: 25000000,
      unit: 'تومان',
      // Cash is entered in Toman: one unit is one Toman, worth
      // 10 Rial — the same value the asset form stores, so the
      // row shows its real value instead of ۰.
      purchasePriceRial: 10,
      createdAtMillis: _now - 30 * _day,
    ),
  ]);
  await store.saveJournal([
    if (withDashboardHistory) ...[
      // Previous Jalali month (Aban): the hero's percent lines
      // compare against these.
      JournalEntry.income(
        id: 'jr-prev-in',
        dateMillis: _now - 30 * _day,
        description: 'دریافت کمیسیون ماه قبل',
        amountRial: 450000000,
        toAccount: 'بانک تجارت',
      ),
      JournalEntry.expense(
        id: 'jr-prev-out',
        dateMillis: _now - 28 * _day,
        description: 'هزینهٔ ماه قبل',
        amountRial: 60000000,
        fromAccount: 'بانک ملی',
      ),
    ],
    JournalEntry(
      id: 'jr-1',
      dateMillis: _now - 2 * _day,
      description: 'دریافت کمیسیون معاملهٔ ۴۸۲۹۱۳',
      kind: 'income',
      lines: [
        JournalLine(account: 'بانک تجارت', debitRial: 540000000),
        JournalLine(account: 'کمیسیون', creditRial: 540000000),
      ],
      dealId: 'deal-1',
    ),
    JournalEntry(
      id: 'jr-2',
      dateMillis: _now - _day,
      description: 'هزینهٔ آگهی',
      kind: 'expense',
      lines: [
        JournalLine(account: 'هزینهٔ تبلیغات', debitRial: 50000000),
        JournalLine(account: 'بانک ملی', creditRial: 50000000),
      ],
    ),
    JournalEntry(
      id: 'jr-3',
      dateMillis: _now,
      description: 'انتقال بین حساب‌ها',
      kind: 'transfer',
      lines: [
        JournalLine(account: 'بانک ملی', debitRial: 1000000000),
        JournalLine(account: 'بانک تجارت', creditRial: 1000000000),
      ],
    ),
  ]);
  await store.saveReminders([
    Reminder(
      id: 'rem-1',
      title: 'تماس با علی محمدی',
      dueDateMillis: _now,
    ),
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
  await store.saveTrash([
    TrashRecord(
      id: 'trash-1',
      kind: 'property',
      entityId: 'prop-2',
      data: properties[1].toJson(),
      deletedAtMillis: _now - _day,
      reason: 'فایل تکراری',
    ),
  ]);
  // Pending reasons (R-088): the two reason-less transactions are
  // enqueued exactly as the SMS apply path does, so the Bank SMS
  // "needs review" tab shows them.
  await ledger.enqueuePendingReason('doc-out-market');
  await ledger.enqueuePendingReason('doc-in-blu');
  if (withDashboardHistory) {
    // 21 daily TGJU points ending today (newest first), so the
    // rate card draws its real trend/stats. Invented fixture
    // prices, like every other amount in this seed.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      tgjuHistoryKey,
      jsonEncode([
        for (var back = 0; back < 21; back++)
          {
            'fetchedAtMillis': _now - back * _day,
            'quotes': {
              'price_dollar_rl': 12100000 - back * 30000 + (back % 3) * 20000,
              'geram18': 124000000 - back * 400000 + (back % 4) * 150000,
            },
          },
      ]),
    );
  }
  return _Seed(store: store, ledger: ledger);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // Fixed sample version (audit F-42): a version bump must
    // not invalidate every golden and train regenerate-and-
    // bless. The version line renders, masked to 1.0.0+1.
    PackageInfo.setMockInitialValues(
      appName: 'Paradise',
      packageName: 'com.paradise.paradise',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    // The outbox is a process-wide singleton: entries enqueued by
    // an earlier test's seed would otherwise leak into later
    // tests, and the Settings diagnostics golden shows the pending
    // count (it read 9 in a full-suite run, 0 in isolation).
    PersistentOutbox.resetForTest();
    // Photo cleanup reads the app documents directory; give it a
    // harmless path so the page renders its (empty) state instead
    // of throwing a missing-plugin error.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory' ||
            call.method == 'getTemporaryDirectory' ||
            call.method == 'getApplicationCacheDirectory') {
          return '/tmp/paradise-screenshots';
        }
        return null;
      },
    );
    // The data-wipe page (with its default wipe) reads the PIN
    // record from secure storage (P-03): the real channel has
    // no implementation under widget tests, so a read would
    // never answer and the page would stay on its loading
    // spinner. Answer "no record" here, like an unset PIN.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      ),
      (MethodCall call) async {
        if (call.method == 'read') {
          return null;
        }
        if (call.method == 'containsKey') {
          return false;
        }
        if (call.method == 'readAll') {
          return <String, String>{};
        }
        return null;
      },
    );
  });

  Future<Widget> settingsPage(_Seed seed) async {
    final store = MemoryPinStore();
    final pin = PinAuth(store: store, iterations: 100, now: () => _today);
    // setPin hashes on a worker isolate (P-09): real isolate
    // work never completes inside a testWidgets body, only
    // inside runAsync. This builder is called by the generic
    // screenshot loop with no tester in scope, so it uses the
    // test binding directly (it only ever runs inside a
    // testWidgets body).
    await TestWidgetsFlutterBinding.instance
        .runAsync(() => pin.setPin('1234', '1234'));
    // P-3: the seeded ledger, so the counters show the real
    // numbers instead of all-zero from a fresh store.
    // showScreenshotBlock: the harness runs on the host, but the
    // golden must show the row the owner sees on Android (R-339).
    return SettingsPage(
      auth: pin,
      store: seed.store,
      ledger: seed.ledger,
      showScreenshotBlock: true,
    );
  }

  Future<Widget> accountHistoryPage(_Seed seed) async {
    final accounts = await seed.ledger.loadAccounts();
    final tejarat = accounts.firstWhere((a) => a.id == 'acc-tejarat');
    return AccountHistoryPage(account: tejarat, ledgerStore: seed.ledger);
  }

  Future<Widget> propertyDetailPage(_Seed seed) async {
    final files = await seed.store.loadProperties();
    return PropertyDetailPage(store: seed.store, file: files.first);
  }

  Future<Widget> dealFormPage(_Seed seed) async {
    final files = await seed.store.loadProperties();
    // now pinned (R-336 round): the form's default date is "today",
    // so the golden must render the SAME today every run — the
    // date card used to follow the real clock and the 4 goldens
    // went stale the day it rolled past their capture date (CI
    // 2026-12-13).
    return DealFormPage(
        store: seed.store, properties: files, now: () => _today);
  }

  Future<Widget> dealDetailPage(_Seed seed) async {
    final deals = await seed.store.loadDeals();
    return DealDetailPage(store: seed.store, deal: deals.first);
  }

  Future<Widget> sharePage(_Seed seed) async {
    final files = await seed.store.loadProperties();
    return SharePage(file: files.first);
  }

  final specs = <_ScreenSpec>[
    _ScreenSpec(
      'dashboard_data',
      // DashboardPage is a tab: in the real app it always sits
      // inside HomeShell's Scaffold, which supplies the page
      // background and the inherited text style. Pumping it bare
      // renders the page on a black background with every
      // unstyled Text as red tofu (screenshot-pass finding F-009).
      // Clock drift fix: the page reads the pinned "today", never
      // the real clock, so the seeded due dates cannot shift the
      // badge when the real day rolls over.
      (seed) => Scaffold(
        body: DashboardPage(
          store: seed.store,
          onOpenTab: (_) {},
          now: () => _today,
        ),
      ),
      windows: true,
      withDashboardHistory: true,
    ),
    _ScreenSpec(
      'dashboard_empty',
      (seed) => Scaffold(
        body: DashboardPage(
          store: seed.store,
          onOpenTab: (_) {},
          now: () => _today,
        ),
      ),
      withData: false,
    ),
    _ScreenSpec(
      'bank_accounts_data',
      (seed) => BankAccountsPage(
        smsService: FakeSmsService(inbox: const []),
        phase5Store: seed.store,
      ),
      windows: true,
    ),
    _ScreenSpec(
      'bank_accounts_empty',
      (seed) => BankAccountsPage(
        smsService: FakeSmsService(inbox: const []),
        phase5Store: seed.store,
      ),
      withData: false,
    ),
    _ScreenSpec('account_history', accountHistoryPage),
    _ScreenSpec(
      'bank_sms',
      (seed) => BankSmsPage(ledger: seed.ledger, phase5Store: seed.store),
    ),
    _ScreenSpec(
      'properties_list',
      (seed) => PropertiesPage(store: seed.store),
      windows: true,
    ),
    // R-331: the genuinely-empty files page — the state the
    // owner's phone is in. It must show ONLY the clean empty state
    // (no search/filter/sort strip, no duplicate bottom CTA).
    _ScreenSpec(
      'properties_empty',
      (seed) => PropertiesPage(store: seed.store),
      withData: false,
    ),
    _ScreenSpec('property_detail', propertyDetailPage),
    _ScreenSpec(
      'property_form',
      (seed) => PropertyFormPage(store: seed.store),
    ),
    _ScreenSpec(
      'map_picker',
      (_) => const MapPickerPage(
        initialLatitude: 38.15,
        initialLongitude: 48.07,
      ),
      // The map needs the network for tiles; the wider phone only
      // shows more empty tile area.
      phone412: false,
    ),
    _ScreenSpec('deals_list', (seed) => DealsPage(store: seed.store)),
    _ScreenSpec('deal_form', dealFormPage),
    _ScreenSpec('deal_detail', dealDetailPage),
    _ScreenSpec(
      'obligations',
      (seed) => ObligationsPage(store: seed.store, now: () => _today),
    ),
    _ScreenSpec(
      'accounting',
      (seed) => AccountingPage(store: seed.store, now: () => _today),
      windows: true,
    ),
    // R-332 stage 4: the Assets redesign — bank deck with peek,
    // day-grouped transactions, monthly summary. The clock is
    // pinned so امروز/دیروز and the Azar summary are stable;
    // the fake SMS service keeps the on-open discovery sweep
    // deterministic (empty inbox, no candidates).
    _ScreenSpec(
      'assets',
      (seed) => AssetsPage(
        store: seed.store,
        smsService: FakeSmsService(inbox: const []),
        now: () => _today,
      ),
    ),
    _ScreenSpec(
      'assets_personal',
      (seed) => AssetsPage(
        store: seed.store,
        initialTab: 1,
        smsService: FakeSmsService(inbox: const []),
        now: () => _today,
      ),
    ),
    _ScreenSpec(
      'assets_empty',
      (seed) => AssetsPage(
        store: seed.store,
        smsService: FakeSmsService(inbox: const []),
        now: () => _today,
      ),
      withData: false,
    ),
    _ScreenSpec('settings', settingsPage, windows: true),
    _ScreenSpec('more', (seed) => MorePage(store: seed.store)),
    _ScreenSpec('trash', (seed) => TrashPage(store: seed.store)),
    // Coverage gap (screenshot review V2): the data-wipe page
    // had no golden at all — only its entry card in "More".
    _ScreenSpec('data_wipe', (_) => const DataWipePage()),
    _ScreenSpec(
      'home_shell',
      (_) => HomeShell(now: () => _today),
      windows: true,
      withDashboardHistory: true,
    ),
    _ScreenSpec(
      'photo_cleanup',
      // The page scans the photos dir with Directory.list(), and
      // that stream never completes in a widget test (verified by
      // experiment: exists() completes, list() stalls even for an
      // empty dir, inside runAsync with real delays). So the dir is
      // removed before pumping and the page takes its empty path:
      // the empty state is captured. The orphan-list state cannot
      // be rendered in this harness; it is recorded as such in
      // docs/SCREENSHOT_REVIEW.md rather than faked.
      (seed) {
        final dir = Directory(
          '/tmp/paradise-screenshots/paradise_photos',
        );
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        return PhotoCleanupPage(store: seed.store);
      },
    ),
    _ScreenSpec('share', sharePage),
    // R-332 stage 8: the discovery review page had no golden.
    // Two invented candidates (one pending, one skipped) are
    // seeded through the real discovery store.
    _ScreenSpec(
      'account_discovery',
      (seed) async {
        final discovery = AccountDiscoveryStore();
        await discovery.upsert(
          DiscoveredAccount(
            key: 'Refah|6789',
            bankName: 'Refah',
            clue: '6789',
            cardNumber: '',
            accountNumber: '000006789',
            sender: 'RighTel',
            lastBalanceRial: 20000000,
            firstSmsDateMillis: _now - _day,
            lastSmsDateMillis: _now,
            messageCount: 3,
            status: DiscoveryStatus.pending,
            messages: const [],
          ),
        );
        await discovery.upsert(
          DiscoveredAccount(
            key: 'Mellat|2223',
            bankName: 'Mellat',
            clue: '2223',
            cardNumber: '',
            accountNumber: '0000002223',
            sender: '',
            lastBalanceRial: null,
            firstSmsDateMillis: _now - 2 * _day,
            lastSmsDateMillis: _now - _day,
            messageCount: 1,
            status: DiscoveryStatus.skipped,
            messages: const [],
          ),
        );
        return const AccountDiscoveryPage();
      },
    ),
  ];

  String fileName(String name, ThemeMode mode, Size size) =>
      '${name}_${mode.name}_${size.width.toInt()}x${size.height.toInt()}';

  for (final spec in specs) {
    group(spec.name, () {
      for (final size in [_phone360, if (spec.phone412) _phone412]) {
        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          testWidgets(
            '${size.width.toInt()}x${size.height.toInt()} ${mode.name}',
            (tester) async {
              final seed = await _seedScreenshotData(
                withData: spec.withData,
                withDashboardHistory: spec.withDashboardHistory,
              );
              final screen = await spec.build(seed);
              await _pumpScreen(
                tester,
                screen,
                size: size,
                mode: mode,
                allowUnsettled:
                    spec.name == 'map_picker' || spec.name == 'photo_cleanup',
              );
              await _shot(tester, fileName(spec.name, mode, size));
            },
          );
        }
      }
      if (spec.windows) {
        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          testWidgets('1280x800 ${mode.name}', (tester) async {
            final seed = await _seedScreenshotData(
              withData: spec.withData,
              withDashboardHistory: spec.withDashboardHistory,
            );
            final screen = await spec.build(seed);
            await _pumpScreen(
              tester,
              screen,
              size: _windows,
              mode: mode,
            );
            await _shot(tester, '${spec.name}_${mode.name}_1280x800');
          });
        }
        testWidgets('800x600 light (intermediate)', (tester) async {
          final seed = await _seedScreenshotData(
            withData: spec.withData,
            withDashboardHistory: spec.withDashboardHistory,
          );
          final screen = await spec.build(seed);
          await _pumpScreen(
            tester,
            screen,
            size: const Size(800, 600),
            mode: ThemeMode.light,
          );
          await _shot(tester, '${spec.name}_light_800x600');
        });
      }
    });
  }

  group('permission_gate', () {
    for (final size in [_phone360, _phone412]) {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        testWidgets(
          '${size.width.toInt()}x${size.height.toInt()} ${mode.name}',
          (tester) async {
            await _pumpScreen(
              tester,
              PermissionGate(
                smsService: FakeSmsService(inbox: const []),
                child: const Text('inside'),
              ),
              size: size,
              mode: mode,
            );
            await _shot(
              tester,
              fileName('permission_gate', mode, size),
            );
          },
        );
      }
    }
  });

  group('pin_setup', () {
    for (final size in [_phone360, _phone412]) {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        testWidgets(
          '${size.width.toInt()}x${size.height.toInt()} ${mode.name}',
          (tester) async {
            final store = MemoryPinStore();
            await _pumpScreen(
              tester,
              PinLock(
                auth: PinAuth(
                  store: store,
                  iterations: 100,
                  now: () => _today,
                ),
                now: () => _today,
                // R-369: a registered device goes straight to
                // PIN setup; the code-word screen has its own
                // tests (test/code_word_gate_test.dart).
                codeWordRequired: () async => false,
                child: const Text('bank accounts page'),
              ),
              size: size,
              mode: mode,
            );
            await _shot(tester, fileName('pin_setup', mode, size));
          },
        );
      }
    }
  });

  group('pin_unlock', () {
    for (final size in [_phone360, _phone412]) {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        testWidgets(
          '${size.width.toInt()}x${size.height.toInt()} ${mode.name}',
          (tester) async {
            final store = MemoryPinStore();
            final auth = PinAuth(
              store: store,
              iterations: 100,
              now: () => _today,
            );
            await runIsolateWork(tester, () => auth.setPin('1234', '1234'));
            await _pumpScreen(
              tester,
              PinLock(
                auth: auth,
                // A fake enrolled fingerprint, so the golden
                // shows the fingerprint button as the owner sees
                // it (the real sensor does not exist in tests).
                biometrics: _AvailableBiometrics(),
                now: () => _today,
                child: const Text('bank accounts page'),
              ),
              size: size,
              mode: mode,
            );
            await _shot(tester, fileName('pin_unlock', mode, size));
          },
        );
      }
    }
  });

  group('pin_lockout', () {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('360x800 ${mode.name} after 5 wrong PINs', (tester) async {
        final store = MemoryPinStore();
        final auth = PinAuth(
          store: store,
          iterations: 100,
          now: () => _today,
        );
        await runIsolateWork(tester, () => auth.setPin('1234', '1234'));
        await _pumpScreen(
          tester,
          PinLock(
            auth: auth,
            now: () => _today,
            child: const Text('bank accounts page'),
          ),
          size: _phone360,
          mode: mode,
        );
        // Five wrong PINs trigger the 30-second lockout. Each
        // verify runs on a worker isolate (P-09) and the next
        // submit is dropped while one is busy, so every attempt
        // waits for its failed attempt to land before the next.
        for (var i = 0; i < 5; i++) {
          final before = store.record;
          await runIsolateInteraction(
            tester,
            () async {
              // No text field on the login screen: tap ۰ four
              // times on the keypad (auto-submits).
              for (var tap = 0; tap < 4; tap++) {
                await tester.tap(find.text('۰'));
                await tester.pump();
              }
            },
            () => store.record != before,
          );
        }
        await _shot(tester, 'pin_lockout_${mode.name}_360x800');
      });
    }
  });

  group('bank_sms_tabs', () {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('recorded tab 360x800 ${mode.name}', (tester) async {
        final seed = await _seedScreenshotData();
        await _pumpScreen(
          tester,
          BankSmsPage(ledger: seed.ledger, phase5Store: seed.store),
          size: _phone360,
          mode: mode,
        );
        await tester.tap(find.textContaining('ثبت‌شده'));
        await tester.pumpAndSettle();
        await _shot(tester, 'bank_sms_recorded_${mode.name}_360x800');
      });
      testWidgets('rejected tab 360x800 ${mode.name}', (tester) async {
        final seed = await _seedScreenshotData();
        await _pumpScreen(
          tester,
          BankSmsPage(ledger: seed.ledger, phase5Store: seed.store),
          size: _phone360,
          mode: mode,
        );
        await tester.tap(find.textContaining('ردشده'));
        await tester.pumpAndSettle();
        await _shot(tester, 'bank_sms_rejected_${mode.name}_360x800');
      });
    }
  });

  group('obligations_tabs', () {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('installments tab 360x800 ${mode.name}', (tester) async {
        final seed = await _seedScreenshotData();
        await _pumpScreen(
          tester,
          ObligationsPage(store: seed.store, now: () => _today),
          size: _phone360,
          mode: mode,
        );
        await tester.tap(find.text('اقساط'));
        await tester.pumpAndSettle();
        await _shot(
          tester,
          'obligations_installments_${mode.name}_360x800',
        );
      });
      testWidgets('debts tab 360x800 ${mode.name}', (tester) async {
        final seed = await _seedScreenshotData();
        await _pumpScreen(
          tester,
          ObligationsPage(store: seed.store, now: () => _today),
          size: _phone360,
          mode: mode,
        );
        await tester.tap(find.text('بدهی‌ها'));
        await tester.pumpAndSettle();
        await _shot(tester, 'obligations_debts_${mode.name}_360x800');
      });
    }
  });

  group('accounting_reports', () {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('reports tab 360x800 ${mode.name}', (tester) async {
        final seed = await _seedScreenshotData();
        await _pumpScreen(
          tester,
          AccountingPage(store: seed.store, now: () => _today),
          size: _phone360,
          mode: mode,
        );
        await tester.tap(find.text('گزارش‌ها'));
        await tester.pumpAndSettle();
        await _shot(tester, 'accounting_reports_${mode.name}_360x800');
      });
    }
  });

  group('dashboard_rate_card', () {
    // Coverage gap (screenshot review V2): the rate card sits
    // below the fold in every dashboard golden, so it was never
    // verified. Scroll it into view and capture it on its own.
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('rate card scrolled into view 360x800 ${mode.name}',
          (tester) async {
        final seed = await _seedScreenshotData(withDashboardHistory: true);
        await _pumpScreen(
          tester,
          Scaffold(
            body: DashboardPage(
              store: seed.store,
              onOpenTab: (_) {},
              now: () => _today,
            ),
          ),
          size: _phone360,
          mode: mode,
        );
        await tester.scrollUntilVisible(find.text('نرخ روز'), 200);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 500));
        await _shot(tester, 'dashboard_rate_card_${mode.name}_360x800');
      });
    }
  });

  group('settings_diagnostics', () {
    // Coverage gap (screenshot review V2): the connection
    // diagnostics (R-268) sit below "Data & security" in every
    // settings golden, so they were never verified. Scroll them
    // into view and capture them on their own.
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('diagnostics scrolled into view 360x800 ${mode.name}',
          (tester) async {
        final seed = await _seedScreenshotData();
        final screen = await settingsPage(seed);
        await _pumpScreen(
          tester,
          screen,
          size: _phone360,
          mode: mode,
        );
        // scrollUntilVisible defaults to find.byType(Scrollable),
        // which matches more than one scrollable on this page, so
        // name the page's own scroll view explicitly. The finder
        // must match a Scrollable widget, not the
        // SingleChildScrollView that builds it; the page's scroll
        // view is the first Scrollable in the tree.
        await tester.scrollUntilVisible(
          find.text('وضعیت اتصال'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 500));
        await _shot(
          tester,
          'settings_diagnostics_${mode.name}_360x800',
        );
      });
    }
  });

  group('reason_sheet', () {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('open over Bank SMS 360x800 ${mode.name}', (tester) async {
        final seed = await _seedScreenshotData();
        await _pumpScreen(
          tester,
          BankSmsPage(ledger: seed.ledger, phase5Store: seed.store),
          size: _phone360,
          mode: mode,
        );
        // The pending "خرید سوپرمارکت" row opens the reason sheet.
        await tester.tap(find.text('خرید سوپرمارکت'));
        await tester.pumpAndSettle();
        // Capture the whole app, not the sheet's title finder: a
        // finder capture only grabs the sheet's inner scroll
        // boundary and renders its surface as black (the sheet's
        // background is painted by the ParadiseSheet Container
        // outside that boundary). The app capture shows the real
        // sheet: surface background over the dimmed page.
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/reason_sheet_${mode.name}_360x800.png',
          ),
        );
      });
    }
  });

  group('audit F-42 variants', () {
    testWidgets('dashboard text-scale 1.3 light 360x800', (tester) async {
      final seed = await _seedScreenshotData(withDashboardHistory: true);
      await _pumpScreen(
        tester,
        Scaffold(
          body: DashboardPage(
            store: seed.store,
            onOpenTab: (_) {},
            now: () => _today,
          ),
        ),
        size: _phone360,
        mode: ThemeMode.light,
        textScale: 1.3,
      );
      await _shot(tester, 'dashboard_data_light_360x800_textscale13');
    });

    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('loading/error/empty states ${mode.name}', (tester) async {
        await _pumpScreen(
          tester,
          const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
              child: Column(
                children: [
                  ParadiseSkeletonList(itemCount: 2),
                  SizedBox(height: ParadiseSpacing.lg),
                  ParadiseErrorState(
                    message: 'خطا در خواندن اطلاعات ذخیره‌شده',
                  ),
                  SizedBox(height: ParadiseSpacing.lg),
                  ParadiseEmptyState(
                    icon: Icons.inbox_outlined,
                    title: 'موردی نیست',
                    message: 'هنوز چیزی ثبت نشده است.',
                  ),
                ],
              ),
            ),
          ),
          size: _phone360,
          mode: mode,
          allowUnsettled: true,
        );
        await _shot(tester, 'states_${mode.name}_360x800');
      });
    }
  });
}
