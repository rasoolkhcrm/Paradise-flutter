// R-337 full-app realistic simulation: every app section pumped
// with ONE coherent, realistically shaped dataset — six Iranian
// bank accounts, 150 transactions over ~10 months (100 fresh
// across all banks plus 50 older ones on one bank), personal
// assets, property files, deals, obligations and journal entries —
// all invented data, written ONLY to the mocked local store (never
// the live Supabase). The suite cross-checks the pages' numbers
// against independent recomputations from the raw seed, so a wrong
// total, a wrong month filter or a wrong list order fails here
// even when the pixels look right.
//
// Determinism discipline (same as the existing green suites):
// assertions run on price-independent values, or on purchase-price
// fallbacks while the live TGJU fetch is still in flight; no
// golden is captured; the clock is pinned (2026-12-12 = 21 Azar
// 1405).
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_connectivity_dot.dart';
import 'package:paradise/ui/widgets/paradise_rate_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime _now = DateTime(2026, 12, 12, 12);

/// A no-SMS host service (same pattern as the other suites): on
/// the test host the discovery sweep never runs, so the pages show
/// exactly the seeded store data.
class _HostSmsService extends SmsService {
  @override
  bool get supportsSms => false;
}

// ---------------------------------------------------------------------------
// The simulated world. Every value below is invented test data in
// a realistic shape: real Iranian bank card prefixes, plausible
// Toman amounts, Persian holder names, descriptions and reasons.
// ---------------------------------------------------------------------------

const _holder = 'رسول کریم‌زاده';

final List<BankAccount> _banks = [
  BankAccount(
    bankName: 'Tejarat',
    cardNumber: '6037991122334455',
    accountNumber: '0123456789',
    iban: 'IR5805400000000123456789',
    balanceRial: 18450000000,
    holderName: _holder,
    expiry: '08/27',
    id: 'acc-tejarat',
    sender: 'Tejarat',
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
  BankAccount(
    bankName: 'Mellat',
    cardNumber: '6104335566778899',
    accountNumber: '0987654321',
    iban: 'IR12012000000000987654321',
    balanceRial: 92750000000,
    holderName: _holder,
    expiry: '03/28',
    id: 'acc-mellat',
    sender: 'Mellat',
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
  BankAccount(
    bankName: 'Saderat',
    cardNumber: '6276489988776655',
    accountNumber: '0111222333',
    iban: 'IR1905600000000111222333',
    balanceRial: 7230000000,
    holderName: _holder,
    expiry: '11/26',
    id: 'acc-saderat',
    sender: 'Saderat',
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
  BankAccount(
    bankName: 'Melli',
    cardNumber: '6173530011223344',
    accountNumber: '0222333444',
    iban: 'IR017000000000022233344',
    balanceRial: 26880000000,
    holderName: _holder,
    expiry: '06/29',
    id: 'acc-melli',
    sender: 'Melli',
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
  BankAccount(
    bankName: 'Pasargad',
    cardNumber: '6221061122334455',
    accountNumber: '0333444555',
    iban: 'IR540570028011001122334455',
    balanceRial: 155900000000,
    holderName: _holder,
    expiry: '01/29',
    id: 'acc-pasargad',
    sender: 'Pasargad',
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
  BankAccount(
    bankName: 'Blu',
    cardNumber: '6219861234564821',
    accountNumber: '0555666777',
    iban: '',
    balanceRial: 2459059000,
    holderName: _holder,
    expiry: '05/28',
    id: 'acc-blu',
    sender: 'Blu',
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
];

/// Two realistic movements a day for 50 days, round-robin over the
/// six banks: a withdrawal in the morning and a deposit in the
/// afternoon, with distinct amounts and Persian descriptions. The
/// [i] pair (0-based, newest = 0) sits [i] days before "today".
final List<({String desc, String reason, int amountRial})> _outPattern = [
  (desc: 'خرید سوپرمارکت', reason: 'خواربار', amountRial: -1850000),
  (desc: 'بنزین پمپ بنزین جلو', reason: 'سوخت', amountRial: -900000),
  (desc: 'اجارهٔ دفتر املاک', reason: 'اجاره', amountRial: -25000000),
  (desc: 'قبض آب و برق', reason: 'قبض', amountRial: -3400000),
  (desc: 'شارژ اینترنت همراه', reason: 'اینترنت', amountRial: -1250000),
  (desc: 'ناهار رستوران ترنج', reason: 'مهمانی', amountRial: -2600000),
];

final List<({String desc, String reason, int amountRial})> _inPattern = [
  (
    desc: 'واریز کمیسیون معاملهٔ سرعین',
    reason: 'کمیسیون',
    amountRial: 46000000
  ),
  (desc: 'واریز حقوق پیمانکار', reason: 'درآمد', amountRial: 88000000),
  (desc: 'سود سپردهٔ کوتاه‌مدت', reason: 'سود', amountRial: 1120000),
  (desc: 'انتقال از مشتری', reason: 'معامله', amountRial: 15500000),
  (desc: 'فروش خودروی پژو ۲۰۷', reason: 'فروش', amountRial: 980000000),
  (desc: 'واریز سود اوراق', reason: 'سود', amountRial: 7800000),
];

final List<LedgerDocument> _documents = () {
  final day = const Duration(days: 1);
  final base = _now.millisecondsSinceEpoch;
  final docs = <LedgerDocument>[];
  var n = 0;
  // 100 fresh documents: 2 per day for 50 days, round-robin.
  for (var i = 0; i < 50; i++) {
    for (var slot = 0; slot < 2; slot++) {
      final bank = _banks[(i * 2 + slot) % _banks.length];
      final pattern = slot == 0 ? _outPattern : _inPattern;
      final p = pattern[i % pattern.length];
      n++;
      final millis = base -
          day.inMilliseconds * i +
          (slot == 0 ? 10 * 3600000 : 17 * 3600000);
      docs.add(LedgerDocument(
        id: 'doc-$n',
        accountId: bank.id,
        kind: 'transaction',
        amountRial: p.amountRial + (i % 7) * 10000,
        smsDateMillis: millis,
        createdAtMillis: millis,
        description: '${p.desc} ${toFaDigits('$n')}',
        reason: p.reason,
      ));
    }
  }
  // 50 older Tejarat documents (months back), one per 2 days.
  for (var i = 0; i < 50; i++) {
    n++;
    final millis = base -
        (50 + 2 * i) * day.inMilliseconds -
        30 * 3600000; // ~100..150 days back
    docs.add(LedgerDocument(
      id: 'doc-$n',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: -300000 - i * 10000,
      smsDateMillis: millis,
      createdAtMillis: millis,
      description: 'خرید قدیمی ${toFaDigits('$n')}',
      reason: 'قدیمی',
    ));
  }
  return docs;
}();

final List<LedgerDocument> _freshDocuments = _documents
    .where((d) => !d.description.startsWith('خرید قدیمی'))
    .toList()
  ..sort((a, b) => (b.smsDateMillis ?? 0).compareTo(a.smsDateMillis ?? 0));

final List<PersonalAsset> _assets = [
  PersonalAsset(
    id: 'as-gold',
    kind: 'gold',
    name: 'شمش طلای آزاد',
    amount: 120.5,
    unit: 'گرم',
    purchasePriceRial: 412000000,
    purchaseAtMillis: DateTime(2026, 6, 15).millisecondsSinceEpoch,
    // rateKey deliberately '' for the test: the value then prices
    // at the purchase price no matter when the live TGJU fetch
    // lands, which keeps this suite deterministic.
    rateKey: '',
    createdAtMillis: DateTime(2026, 6, 15).millisecondsSinceEpoch,
  ),
  PersonalAsset(
    id: 'as-coin',
    kind: 'coin',
    name: 'سکهٔ امادی',
    amount: 3,
    unit: 'عدد',
    purchasePriceRial: 215000000,
    purchaseAtMillis: DateTime(2026, 7, 2).millisecondsSinceEpoch,
    rateKey: '',
    createdAtMillis: DateTime(2026, 7, 2).millisecondsSinceEpoch,
  ),
  PersonalAsset(
    id: 'as-usd',
    kind: 'dollar',
    name: 'دلار آمریکا',
    amount: 2500,
    unit: 'دلار',
    purchasePriceRial: 1050000,
    purchaseAtMillis: DateTime(2026, 8, 9).millisecondsSinceEpoch,
    rateKey: '',
    createdAtMillis: DateTime(2026, 8, 9).millisecondsSinceEpoch,
  ),
  PersonalAsset(
    id: 'as-btc',
    kind: 'cryptocurrency',
    name: 'بیت‌کوین',
    amount: 0.15,
    unit: 'BTC',
    purchasePriceRial: 78000000000,
    purchaseAtMillis: DateTime(2026, 9, 1).millisecondsSinceEpoch,
    rateKey: '',
    createdAtMillis: DateTime(2026, 9, 1).millisecondsSinceEpoch,
  ),
  PersonalAsset(
    id: 'as-cash',
    kind: 'cash',
    name: 'پول نقد خانگی',
    amount: 85000000,
    unit: 'تومان',
    // Cash: one Toman = 10 Rial.
    purchasePriceRial: 10,
    purchaseAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
    createdAtMillis: DateTime(2026, 2, 1).millisecondsSinceEpoch,
  ),
  PersonalAsset(
    id: 'as-garden',
    kind: 'other',
    name: 'باغ سرعین',
    amount: 2,
    unit: 'هکتار',
    purchasePriceRial: 85000000000,
    purchaseAtMillis: DateTime(2025, 5, 4).millisecondsSinceEpoch,
    propertyKind: 'garden',
    estimatedSalePriceRial: 110000000000,
    createdAtMillis: DateTime(2025, 5, 4).millisecondsSinceEpoch,
  ),
];

final List<PropertyFile> _properties = [
  PropertyFile(
    id: 'pr-apartment',
    code: '458102',
    type: 'apartment',
    purpose: 'sale',
    title: 'آپارتمان مرکز سرعین',
    address: 'خیابان اصلی، نبش کوچهٔ گل‌ها',
    areaSqm: 105,
    rooms: 2,
    floor: 3,
    totalFloors: 5,
    yearBuilt: 1398,
    totalPriceRial: 42000000000,
    ownerName: 'آقای احمدی',
    ownerPhone: '09141234567',
    createdAtMillis: DateTime(2026, 10, 1).millisecondsSinceEpoch,
  ),
  PropertyFile(
    id: 'pr-shop',
    code: '977301',
    type: 'shop',
    purpose: 'rent',
    title: 'مغازهٔ بازار روز',
    address: 'بازار روز سرعین',
    areaSqm: 60,
    rentDepositRial: 1500000000,
    monthlyRentRial: 350000000,
    ownerName: 'خانم رضایی',
    createdAtMillis: DateTime(2026, 10, 5).millisecondsSinceEpoch,
  ),
  PropertyFile(
    id: 'pr-land',
    code: '390715',
    type: 'land',
    purpose: 'sale',
    title: 'زمین کوتاکت',
    address: 'جادهٔ کوتاکت',
    areaSqm: 800,
    totalPriceRial: 18000000000,
    status: 'sold',
    ownerName: 'آقای نوری',
    createdAtMillis: DateTime(2026, 10, 9).millisecondsSinceEpoch,
  ),
];

final List<Deal> _deals = [
  Deal(
    id: 'dl-1',
    propertyId: 'pr-apartment',
    propertyCode: '458102',
    kind: 'sell',
    finalPriceRial: 42000000000,
    totalCommissionRial: 840000000,
    buyerName: 'خانم صالحی',
    sellerName: 'آقای احمدی',
    status: 'active',
    createdAtMillis: DateTime(2026, 11, 28).millisecondsSinceEpoch,
  ),
  Deal(
    id: 'dl-2',
    propertyId: 'pr-land',
    propertyCode: '390715',
    kind: 'buy',
    finalPriceRial: 18000000000,
    totalCommissionRial: 360000000,
    buyerName: 'آقای نوری',
    sellerName: 'خانم جعفری',
    status: 'completed',
    completedAtMillis: DateTime(2026, 11, 10).millisecondsSinceEpoch,
    createdAtMillis: DateTime(2026, 11, 2).millisecondsSinceEpoch,
  ),
  Deal(
    id: 'dl-3',
    propertyId: 'pr-shop',
    propertyCode: '977301',
    kind: 'rent',
    finalPriceRial: 350000000,
    totalCommissionRial: 70000000,
    buyerName: 'آقای قاسمی',
    sellerName: 'خانم رضایی',
    status: 'active',
    createdAtMillis: DateTime(2026, 12, 5).millisecondsSinceEpoch,
  ),
];

final List<Obligation> _obligations = [
  Obligation(
    id: 'ob-cheque-in',
    kind: 'cheque',
    title: 'چک وصولی کمیسیون سرعین',
    amountRial: 460000000,
    dueDateMillis:
        DateTime(2026, 12, 22).millisecondsSinceEpoch, // future: not due
    personName: 'خانم صالحی',
    chequeNumber: '845120',
    bankName: 'Tejarat',
    createdAtMillis: DateTime(2026, 11, 28).millisecondsSinceEpoch,
  ),
  Obligation(
    id: 'ob-cheque-overdue',
    kind: 'cheque',
    title: 'چک پرداختی تعمیرات',
    amountRial: 28000000,
    dueDateMillis:
        DateTime(2026, 12, 5).millisecondsSinceEpoch, // overdue 7 days
    personName: 'آقای موحدی',
    chequeNumber: '743910',
    bankName: 'Mellat',
    status: 'pending',
    createdAtMillis: DateTime(2026, 11, 1).millisecondsSinceEpoch,
  ),
  Obligation(
    id: 'ob-cheque-bounced',
    kind: 'cheque',
    title: 'چک برگشتی مشتری',
    amountRial: 90000000,
    dueDateMillis: DateTime(2026, 11, 20).millisecondsSinceEpoch,
    personName: 'آقای کاظمی',
    chequeNumber: '119002',
    bankName: 'Saderat',
    status: 'bounced',
    createdAtMillis: DateTime(2026, 10, 1).millisecondsSinceEpoch,
  ),
  Obligation(
    id: 'ob-installment',
    kind: 'installment',
    title: 'قسط وام پوشش دفتر',
    amountRial: 1200000000,
    paidRial: 480000000, // partial
    dueDateMillis: DateTime(2027, 1, 5).millisecondsSinceEpoch,
    personName: 'بانک پاسارگاد',
    installmentCount: 30,
    status: 'partial',
    createdAtMillis: DateTime(2026, 3, 1).millisecondsSinceEpoch,
  ),
  Obligation(
    id: 'ob-debt-settled',
    kind: 'debt',
    title: 'قرض آقای رحیمی',
    amountRial: 300000000,
    paidRial: 300000000,
    dueDateMillis: DateTime(2026, 11, 1).millisecondsSinceEpoch,
    personName: 'آقای رحیمی',
    status: 'settled',
    createdAtMillis: DateTime(2026, 5, 1).millisecondsSinceEpoch,
  ),
];

// Journal: previous Jalali month (Aban) 210M Toman in / 145M out;
// current month (Azar) 480M in / 260M out.
final List<JournalEntry> _journal = [
  JournalEntry.income(
    id: 'jr-aban-1',
    dateMillis: DateTime(2026, 11, 5).millisecondsSinceEpoch,
    description: 'کمیسیون فروش زمین',
    amountRial: 1900000000,
    toAccount: 'بانک تجارت',
  ),
  JournalEntry.income(
    id: 'jr-aban-2',
    dateMillis: DateTime(2026, 11, 18).millisecondsSinceEpoch,
    description: 'اجارهٔ مغازه',
    amountRial: 200000000,
    toAccount: 'بانک ملت',
  ),
  JournalEntry.expense(
    id: 'jr-aban-3',
    dateMillis: DateTime(2026, 11, 12).millisecondsSinceEpoch,
    description: 'هزینهٔ تبلیغات',
    amountRial: 950000000,
    fromAccount: 'بانک تجارت',
  ),
  JournalEntry.expense(
    id: 'jr-aban-4',
    dateMillis: DateTime(2026, 11, 25).millisecondsSinceEpoch,
    description: 'حقوق پیمانکار',
    amountRial: 500000000,
    fromAccount: 'بانک ملی',
  ),
  JournalEntry.income(
    id: 'jr-azar-1',
    dateMillis: DateTime(2026, 12, 1).millisecondsSinceEpoch,
    description: 'کمیسیون معاملهٔ آپارتمان',
    amountRial: 840000000,
    toAccount: 'بانک تجارت',
  ),
  JournalEntry.income(
    id: 'jr-azar-2',
    dateMillis: DateTime(2026, 12, 6).millisecondsSinceEpoch,
    description: 'کمیسیون اجارهٔ مغازه',
    amountRial: 70000000,
    toAccount: 'بانک ملت',
  ),
  JournalEntry.income(
    id: 'jr-azar-3',
    dateMillis: DateTime(2026, 12, 9).millisecondsSinceEpoch,
    description: 'سود سپرده',
    amountRial: 180000000,
    toAccount: 'بانک پاسارگاد',
  ),
  JournalEntry.expense(
    id: 'jr-azar-4',
    dateMillis: DateTime(2026, 12, 3).millisecondsSinceEpoch,
    description: 'تعمیرات دفتر',
    amountRial: 1150000000,
    fromAccount: 'بانک ملی',
  ),
  JournalEntry.expense(
    id: 'jr-azar-5',
    dateMillis: DateTime(2026, 12, 10).millisecondsSinceEpoch,
    description: 'هزینهٔ سوخت خودرو',
    amountRial: 230000000,
    fromAccount: 'بانک صادرات',
  ),
];

/// Seeds the whole world into the mocked local store once.
Future<Phase5Store> _seedWorld() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts(_banks);
  await ledger.saveDocuments(_documents);
  await ledger.recordInstallMomentIfAbsent(
    nowMillis: _now.millisecondsSinceEpoch - 1000,
  );
  await store.saveAssets(_assets);
  await store.saveProperties(_properties);
  await store.saveDeals(_deals);
  await store.saveObligations(_obligations);
  await store.saveJournal(_journal);
  return store;
}

/// Expected monthly in/out across ALL accounts for the current
/// Jalali month, recomputed independently from the raw seed (the
/// same rule the page states: smsDate inside the Jalali month of
/// "now").
({int sumIn, int sumOut, int countIn, int countOut})
    _expectedCurrentMonthFlow() {
  final nowJalali = jalaliFromMillis(_now.millisecondsSinceEpoch);
  final range = jalaliMonthRange(nowJalali.jy, nowJalali.jm);
  var sumIn = 0, sumOut = 0, countIn = 0, countOut = 0;
  for (final doc in _documents) {
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    if (millis < range.startMillis || millis >= range.endMillis) continue;
    if (doc.amountRial > 0) {
      sumIn += doc.amountRial;
      countIn++;
    } else if (doc.amountRial < 0) {
      sumOut += doc.amountRial;
      countOut++;
    }
  }
  return (sumIn: sumIn, sumOut: sumOut, countIn: countIn, countOut: countOut);
}

/// Expected offline total wealth (R-348): bank balances +
/// personal assets at purchase price. Client property files
/// never count — they are listings, not the owner's wealth.
int _expectedTotalWealthRial() {
  final bankTotal = _banks.fold(0, (sum, a) => sum + a.balanceRial);
  final assetTotal = _assets.fold(
    0,
    (sum, a) => sum + (a.purchaseValueRial() ?? 0),
  );
  return bankTotal + assetTotal;
}

/// Expected current-Jalali-month journal flow (the dashboard split
/// rule): income entries' amounts, expense entries' amounts.
/// Expected hero cash flow (R-349): bank transactions over the
/// last 30 days ending at the pinned today, own transfers out.
({int incomeRial, int expenseRial}) _expectedLast30DaysFlow() {
  final start =
      DateTime(_now.year, _now.month, _now.day - 29).millisecondsSinceEpoch;
  final end =
      DateTime(_now.year, _now.month, _now.day + 1).millisecondsSinceEpoch;
  var income = 0, expense = 0;
  for (final doc in _documents) {
    if (doc.kind != 'transaction' || doc.isOwnTransfer) continue;
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    if (millis < start || millis >= end) continue;
    if (doc.amountRial > 0) {
      income += doc.amountRial;
    } else if (doc.amountRial < 0) {
      expense += -doc.amountRial;
    }
  }
  return (incomeRial: income, expenseRial: expense);
}

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    supportedLocales: const [Locale('fa')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    theme: paradiseLightTheme(),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(_wrap(child));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

int _childCount(WidgetTester tester) {
  final list = tester.widget<ListView>(find.byType(ListView));
  final delegate = list.childrenDelegate as SliverChildBuilderDelegate;
  return delegate.childCount!;
}

Future<void> _scrollNearTheEnd(WidgetTester tester) async {
  final scrollable =
      tester.state<ScrollableState>(find.byType(Scrollable).first);
  scrollable.position.jumpTo(
    (scrollable.position.maxScrollExtent - 300)
        .clamp(0.0, scrollable.position.maxScrollExtent),
  );
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  group('money math on the seeded world (deterministic, model level)', () {
    test('Rial -> Toman truncation never rounds', () {
      expect(formatToman(85123456789), '۸٬۵۱۲٬۳۴۵٬۶۷۸');
      // The fa-IR negative prefix: LRM + U+2212 minus.
      expect(formatToman(-9999999), '\u200e\u2212۹۹۹٬۹۹۹');
    });

    test('every personal asset prices at its purchase value offline', () {
      final gold = _assets.singleWhere((a) => a.id == 'as-gold');
      expect(gold.currentValueRial(null), (120.5 * 412000000).round());
      final cash = _assets.singleWhere((a) => a.id == 'as-cash');
      expect(cash.currentValueRial(null), 850000000);
      // The total equals the purchase-value sum used in the
      // expected-wealth figure below, so the two never disagree.
      expect(
        _assets.fold(0, (sum, a) => sum + (a.currentValueRial(null) ?? 0)),
        _assets.fold(0, (sum, a) => sum + (a.purchaseValueRial() ?? 0)),
      );
    });

    test('the expected month flow and wealth are non-trivial', () {
      final flow = _expectedCurrentMonthFlow();
      expect(flow.countIn, greaterThan(0));
      expect(flow.countOut, greaterThan(0));
      // ~53.7 billion Toman of simulated wealth (listings out).
      expect(_expectedTotalWealthRial(), greaterThan(400000000000));
    });
  });

  group('Assets — merged feed of all six accounts (R-336 on real-shaped data)',
      () {
    testWidgets(
        'the merged feed is the newest 30 across ALL accounts, mixed banks',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        AssetsPage(
          store: store,
          smsService: _HostSmsService(),
          now: () => _now,
        ),
      );

      // Header: capped at 30 of the 100 fresh movements, scope
      // note «همه حساب‌ها» because there are six accounts.
      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
      expect(find.text('۳۰ تراکنش · همه حساب‌ها'), findsOneWidget);

      // The GLOBAL newest movement is on top without scrolling:
      // doc-1 is the morning withdrawal of today on Tejarat.
      final newest = _freshDocuments.first;
      expect(find.text(newest.description), findsOneWidget);

      // Mixed banks without any swipe: the first two rows are
      // Tejarat and Mellat under the FIRST card. The list is lazy,
      // so the Saderat row (third) is confirmed after a small
      // scroll — no swipe ever happened. (A merged row's bank reads
      // «بانک ... · date, time» in one text, so textContaining.)
      expect(find.text('بانک تجارت'), findsWidgets);
      expect(find.text('بانک ملت'), findsWidgets);
      for (var i = 0; i < 3; i++) {
        await tester.dragFrom(const Offset(400, 900), const Offset(0, -300));
        await tester.pump();
      }
      expect(find.textContaining('بانک صادرات · '), findsWidgets);

      // 30 rows capped; the 31st is checked after scrolling below.
      final oldestShown = _freshDocuments[29];
      final neverShown = _freshDocuments[30];
      var foundNever = false;
      for (var i = 0; i < 40; i++) {
        await tester.dragFrom(const Offset(400, 900), const Offset(0, -400));
        await tester.pump();
        if (tester.any(find.text(neverShown.description))) {
          foundNever = true;
          break;
        }
      }
      expect(foundNever, isFalse);
      expect(find.text(oldestShown.description), findsOneWidget);
    });

    testWidgets(
        'monthly summary sums the current Jalali month over all accounts',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        AssetsPage(
          store: store,
          smsService: _HostSmsService(),
          now: () => _now,
        ),
      );

      final flow = _expectedCurrentMonthFlow();
      final monthName = jalaliMonthNamesFa[
          jalaliFromMillis(_now.millisecondsSinceEpoch).jm - 1];
      // The summary sits below the 30-row list: scroll all the way
      // down first so it is actually built.
      for (var i = 0; i < 14; i++) {
        await tester.dragFrom(const Offset(400, 1000), const Offset(0, -400));
        await tester.pump();
      }
      expect(find.text('واریز $monthName'), findsOneWidget);
      expect(find.text('برداشت $monthName'), findsOneWidget);
      expect(find.text('+${formatToman(flow.sumIn)} تومان'), findsOneWidget);
      expect(find.text('−${formatToman(-flow.sumOut)} تومان'), findsOneWidget);
      expect(
          find.text('${toFaDigits('${flow.countIn}')} واریز'), findsOneWidget);
      expect(find.text('${toFaDigits('${flow.countOut}')} برداشت'),
          findsOneWidget);
    });

    testWidgets('deck, dots, balance and the one connection light',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        AssetsPage(
          store: store,
          smsService: _HostSmsService(),
          now: () => _now,
        ),
      );

      // Six dots, the first elongated.
      expect(_dotWidth(tester, 0), 22);
      expect(_dotWidth(tester, 5), 7);

      // Six cards: the selected card is Tejarat with its real
      // balance; the peeking neighbour (Mellat) is also visible.
      // (The label and balance appear on the selected card AND the
      // pre-built neighbour — findsWidgets, never findsOne.)
      expect(find.text('بانک تجارت'), findsWidgets);
      expect(find.text('بانک ملت'), findsWidgets);
      expect(find.text('موجودی فعلی'), findsWidgets);
      expect(find.text(formatTomanWithUnit(_banks[0].balanceRial)),
          findsOneWidget);
      // ONE text-free connection light, no text pills anywhere.
      expect(find.byType(ParadiseConnectivityDot), findsOneWidget);
      expect(find.text('به‌روزرسانی لحظه‌ای'), findsNothing);
      expect(find.text('لحظه‌ای'), findsNothing);

      // Swiping moves the deck and the dots, and the merged list
      // stays exactly as it was (R-336: no whole-page rebuild).
      await tester.fling(find.byType(PageView), const Offset(400, 0), 1000);
      await tester.pumpAndSettle(const Duration(milliseconds: 300));
      expect(_dotWidth(tester, 0), 7);
      expect(_dotWidth(tester, 1), 22);
      expect(find.text('۳۰ تراکنش · همه حساب‌ها'), findsOneWidget);
      expect(find.text(formatTomanWithUnit(_banks[1].balanceRial)),
          findsOneWidget);
    });
  });

  group('per-account history — the full Tejarat history, lazily (R-336)', () {
    testWidgets('tapping the first card opens the full history in steps',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        AssetsPage(
          store: store,
          smsService: _HostSmsService(),
          now: () => _now,
        ),
      );

      // Tap the SELECTED card's «مشخصات کارت» pill: the full
      // Tejarat history opens (17 fresh + 50 old = 67 documents,
      // recomputed from the seed itself below).
      final tejaratDocs = _documents
          .where((d) => d.accountId == 'acc-tejarat')
          .toList()
        ..sort(
            (a, b) => (b.smsDateMillis ?? 0).compareTo(a.smsDateMillis ?? 0));
      final tejaratTotal = tejaratDocs.length;
      expect(tejaratTotal, greaterThan(60));

      await tester.tap(find.text('مشخصات کارت').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('سابقه حساب'), findsOneWidget);
      // First page: 3 fixed rows + 30 documents + the loading
      // footer. NEVER the whole history at once.
      expect(_childCount(tester), 3 + 30 + 1);
      expect(find.text(tejaratDocs[0].description), findsOneWidget);
      expect(find.text(tejaratDocs[30].description), findsNothing);

      // Scroll: the delegate grows to 60 + footer (the reveal is
      // structural — the appended rows sit below the fold).
      await _scrollNearTheEnd(tester);
      expect(_childCount(tester), 3 + 60 + 1);

      // Scroll again: everything is revealed, footer gone.
      await _scrollNearTheEnd(tester);
      expect(_childCount(tester), 3 + tejaratTotal);

      // Jump to the exact bottom so the LAST rows build, then read
      // the very last movement of the full history.
      final scrollable =
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
          find.text(tejaratDocs[tejaratTotal - 1].description), findsOneWidget);
    });
  });

  group('dashboard — the whole world in one number (R-337)', () {
    testWidgets('hero total wealth and the 30-day transaction split',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        DashboardPage(
          store: store,
          onOpenTab: (_) {},
          now: () => _now,
        ),
      );

      // The count-up settles after ParadiseMotion.slow; give it a
      // generous extra pump before reading the final digits.
      await tester.pump(const Duration(milliseconds: 900));

      final expected = _expectedTotalWealthRial();
      expect(find.text(formatToman(expected)), findsOneWidget);
      expect(find.text('تومان'), findsWidgets);

      // Income/expense split for the last 30 days, recomputed
      // from the bank transactions.
      final flow = _expectedLast30DaysFlow();
      expect(find.text(formatToman(flow.incomeRial)), findsOneWidget);
      expect(find.text(formatToman(flow.expenseRial)), findsOneWidget);

      // The rate card is present (offline shows its honest empty
      // state; never the word «تخمینی»).
      expect(find.byType(ParadiseRateCard), findsOneWidget);
      expect(find.textContaining('تخمینی'), findsNothing);
    });
  });

  group('the remaining sections on the same world (R-337)', () {
    testWidgets('bank accounts management page walks all six cards',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        BankAccountsPage(
          phase5Store: store,
          smsService: _HostSmsService(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      // This deck is a full-viewport pager (no neighbour peek),
      // so the cards are verified one swipe at a time — six in
      // a row, each with its Persian name.
      expect(find.text('بانک تجارت'), findsOneWidget);
      for (var i = 1; i < 6; i++) {
        await tester.fling(find.byType(PageView), const Offset(400, 0), 1000);
        await tester.pumpAndSettle(const Duration(milliseconds: 300));
        expect(
          find.text(bankDisplayName(_banks[i].bankName, 'fa')),
          findsOneWidget,
        );
      }
    });

    testWidgets('accounting page lists the journal entries', (tester) async {
      final store = await _seedWorld();
      await _pump(tester, AccountingPage(store: store, now: () => _now));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('کمیسیون معاملهٔ آپارتمان'), findsOneWidget);
      expect(find.text('تعمیرات دفتر'), findsOneWidget);
      expect(find.text('هزینهٔ سوخت خودرو'), findsOneWidget);
    });

    testWidgets('deals page shows the three deals with their kinds',
        (tester) async {
      final store = await _seedWorld();
      await _pump(tester, DealsPage(store: store));
      await tester.pump(const Duration(milliseconds: 500));

      // The kind chips and the first deal's row title are on screen
      // right away ('فروش — فایل 458102', the code in Persian digits).
      expect(find.text('فروش'), findsWidgets);
      expect(find.text('خرید'), findsWidgets);
      expect(find.text('اجاره'), findsWidgets);
      // The rest of the list is lazy: scroll through to the bottom
      // and verify the other two deals' row titles are there too.
      for (var i = 0; i < 8; i++) {
        await tester.dragFrom(const Offset(400, 900), const Offset(0, -400));
        await tester.pump();
      }
      expect(find.text('فروش — فایل ۴۵۸۱۰۲'), findsOneWidget);
      expect(find.text('خرید — فایل ۳۹۰۷۱۵'), findsOneWidget);
      expect(find.text('اجاره — فایل ۹۷۷۳۰۱'), findsOneWidget);
    });

    testWidgets('obligations page shows statuses and the overdue cheque',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        ObligationsPage(store: store, now: () => _now),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('چک وصولی کمیسیون سرعین'), findsOneWidget);
      // The overdue cheque lands in the «سررسیدگذشته» summary half
      // (due 7 days before the pinned today); the bounced cheque
      // is below the fold — scroll through.
      expect(find.text('سررسیدگذشته'), findsOneWidget);
      // Both the overdue cheque AND the bounced one count as
      // unsettled past-due items in the summary half.
      expect(find.text('۲ مورد تسویه‌نشده'), findsOneWidget);
      for (var i = 0; i < 8; i++) {
        await tester.dragFrom(const Offset(400, 900), const Offset(0, -400));
        await tester.pump();
      }
      expect(find.textContaining('برگشت خورده'), findsWidgets);
      // The installment lives on its own «اقساط» tab.
      await tester.tap(find.text('اقساط'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('قسط وام پوشش دفتر'), findsOneWidget);
    });

    testWidgets('properties page lists the three files', (tester) async {
      final store = await _seedWorld();
      await _pump(tester, PropertiesPage(store: store));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('آپارتمان مرکز سرعین'), findsOneWidget);
      for (var i = 0; i < 8; i++) {
        await tester.dragFrom(const Offset(400, 900), const Offset(0, -400));
        await tester.pump();
      }
      expect(find.text('مغازهٔ بازار روز'), findsOneWidget);
      expect(find.text('زمین کوتاکت'), findsOneWidget);
    });

    testWidgets('personal tab lists the six assets with their quantities',
        (tester) async {
      final store = await _seedWorld();
      await _pump(
        tester,
        AssetsPage(
          store: store,
          initialTab: 1,
          smsService: _HostSmsService(),
          now: () => _now,
        ),
      );

      expect(find.text('مجموع دارایی‌های شخصی'), findsOneWidget);
      for (final name in [
        'شمش طلای آزاد',
        'سکهٔ امادی',
        'دلار آمریکا',
        'بیت‌کوین',
        'پول نقد خانگی',
        'باغ سرعین',
      ]) {
        expect(find.text(name), findsOneWidget);
      }
      // Quantity + unit caption of the gold row reads exactly
      // ('طلا • ۱۲۰٫۵ گرم' — R-368 quantity formatting: Persian
      // decimal separator, no trailing .0), and the garden
      // carries its property kind ('سایر • باغ • ۲ هکتار').
      expect(find.textContaining('طلا • ۱۲۰٫۵'), findsOneWidget);
      expect(find.textContaining('سایر • باغ • ۲ هکتار'), findsOneWidget);
    });
  });
}

double _dotWidth(WidgetTester tester, int index) {
  final dot = find.descendant(
    of: find.byKey(ValueKey('assets-carousel-dot-$index')),
    matching: find.byType(AnimatedContainer),
  );
  return tester.widget<AnimatedContainer>(dot).constraints!.maxWidth;
}
