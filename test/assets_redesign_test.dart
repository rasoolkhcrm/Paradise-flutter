// Assets redesign tests (R-332 stage 4, approved prototype
// 03-assets.png; R-336 merged-list round).
//
// The bank tab is the swipeable card deck (Persian bank name
// only, complete number, live balance, «مشخصات کارت» pill, peek
// of the next card, dots under the deck) with the MERGED recent
// transactions of ALL accounts below it (R-336: newest 30,
// day-grouped, each row carrying its own bank, real pending
// counts) and the monthly in/out summary bar across all
// accounts. Tapping a card opens that account's full history.
// The page carries ONE connection light — the text-free
// ParadiseConnectivityDot — and NO manual SMS-scan or refresh
// button: account discovery (R-246) runs on its own when the page
// opens and surfaces candidates inline for confirm/skip.
//
// Seeding follows test/assets_two_section_test.dart: both
// stores use the SharedPreferences-backed JsonStore, so the
// page's own internal ledger reads the same seeded data. The
// clock is pinned (2026-12-10 = 19 Azar 1405) so امروز/دیروز
// and the Azar summary are deterministic. All names, numbers
// and amounts are invented test data.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_connectivity_dot.dart';
import 'package:paradise/ui/widgets/paradise_rate_card.dart';
import 'package:paradise/ui/widgets/paradise_transaction_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

final DateTime _now = DateTime(2026, 12, 10, 12);

/// Fake SMS service: Android behaviour on the host, canned inbox
/// (same pattern as test/sms_auto_discovery_test.dart).
class _FakeSmsService extends SmsService {
  _FakeSmsService({this.inbox = const []}) : super(forAndroidOverride: true);

  final List<SmsRecord> inbox;

  @override
  Future<bool> get isPermissionGranted async => true;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async {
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

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: paradiseLightTheme(),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

Future<void> _pumpAssets(
  WidgetTester tester,
  Phase5Store store, {
  SmsService? smsService,
  int initialTab = 0,
}) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    _wrap(
      AssetsPage(
        store: store,
        initialTab: initialTab,
        smsService: smsService ?? _FakeSmsService(),
        now: () => _now,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Two accounts: Blu (3 transactions this Jalali month, 2 still
/// waiting for a reason, plus 1 last month) and Mellat (1).
Future<Phase5Store> _seedDeck() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Blu',
      cardNumber: '6219861234564821',
      accountNumber: '0000055555',
      iban: '',
      balanceRial: 245905900,
      id: 'acc-blu',
      sender: 'Blu',
      createdAtMillis: 1000,
    ),
    BankAccount(
      bankName: 'Mellat',
      cardNumber: '6104331111222233',
      accountNumber: '0000099887',
      iban: '',
      balanceRial: 90000000,
      id: 'acc-mellat',
      sender: 'Mellat',
      createdAtMillis: 1000,
    ),
  ]);
  int at(DateTime d) => d.millisecondsSinceEpoch;
  await ledger.saveDocuments([
    LedgerDocument(
      id: 'blu-today-out',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: -450000,
      smsDateMillis: at(DateTime(2026, 12, 10, 10, 30)),
      description: 'پیامک بانکی',
      createdAtMillis: at(DateTime(2026, 12, 10, 10, 30)),
    ),
    LedgerDocument(
      id: 'blu-yesterday-out',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: -125000,
      smsDateMillis: at(DateTime(2026, 12, 9, 9, 15)),
      description: 'پیامک بانکی',
      createdAtMillis: at(DateTime(2026, 12, 9, 9, 15)),
    ),
    LedgerDocument(
      id: 'blu-yesterday-in',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: 800000,
      smsDateMillis: at(DateTime(2026, 12, 9, 8)),
      description: 'واریز سود سپرده',
      createdAtMillis: at(DateTime(2026, 12, 9, 8)),
      reason: 'سود',
    ),
    // Last Jalali month (Aban): in the list, never in the
    // Azar summary.
    LedgerDocument(
      id: 'blu-last-month-in',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: 10000000,
      smsDateMillis: at(DateTime(2026, 11, 10, 8)),
      description: 'واریز قدیمی',
      createdAtMillis: at(DateTime(2026, 11, 10, 8)),
      reason: 'قدیمی',
    ),
    LedgerDocument(
      id: 'mellat-today-in',
      accountId: 'acc-mellat',
      kind: 'transaction',
      amountRial: 300000,
      smsDateMillis: at(DateTime(2026, 12, 10, 7)),
      description: 'واریز ملت',
      createdAtMillis: at(DateTime(2026, 12, 10, 7)),
      reason: 'تست',
    ),
  ]);
  await ledger.enqueuePendingReason('blu-today-out');
  await ledger.enqueuePendingReason('blu-yesterday-out');
  return store;
}

double _dotWidth(WidgetTester tester, int index) {
  final dot = find.descendant(
    of: find.byKey(ValueKey('assets-carousel-dot-$index')),
    matching: find.byType(AnimatedContainer),
  );
  return tester.widget<AnimatedContainer>(dot).constraints!.maxWidth;
}

/// Two accounts and 35 transactions spread over 35 days for the
/// merged-list cap (R-336): «هزینهٔ ۱» is the newest, alternating
/// between the two accounts, all with a recorded reason.
Future<Phase5Store> _seedDeckMany() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Blu',
      cardNumber: '6219861234564821',
      accountNumber: '0000055555',
      iban: '',
      balanceRial: 245905900,
      id: 'acc-blu',
      sender: 'Blu',
      createdAtMillis: 1000,
    ),
    BankAccount(
      bankName: 'Mellat',
      cardNumber: '6104331111222233',
      accountNumber: '0000099887',
      iban: '',
      balanceRial: 90000000,
      id: 'acc-mellat',
      sender: 'Mellat',
      createdAtMillis: 1000,
    ),
  ]);
  final base = _now.millisecondsSinceEpoch;
  final day = const Duration(days: 1).inMilliseconds;
  await ledger.saveDocuments([
    for (var i = 1; i <= 35; i++)
      LedgerDocument(
        id: 'doc-many-$i',
        accountId: i.isOdd ? 'acc-blu' : 'acc-mellat',
        kind: 'transaction',
        amountRial: -1000000 * i,
        smsDateMillis: base - day * i,
        createdAtMillis: base - day * i,
        description: 'هزینهٔ ${toFaDigits('$i')}',
        reason: 'دلیل $i',
      ),
  ]);
  return store;
}

void main() {
  group('Assets bank deck (R-332 stage 4)', () {
    testWidgets('header, connection light, deck and merged transactions',
        (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store);

      expect(find.text('دارایی‌ها'), findsOneWidget);
      // R-336: ONE text-free connection light replaces the two
      // «به‌روزرسانی لحظه‌ای» / «لحظه‌ای» pills.
      expect(find.byType(ParadiseConnectivityDot), findsOneWidget);
      expect(find.text('به‌روزرسانی لحظه‌ای'), findsNothing);
      expect(find.text('لحظه‌ای'), findsNothing);
      expect(find.text('کارت‌های بانکی'), findsOneWidget);
      // Persian bank names only, on both cards (selected + peek).
      expect(find.text('بانک بلو'), findsWidgets);
      expect(find.text('بانک ملت'), findsOneWidget);
      expect(find.text('Blu'), findsNothing);
      expect(find.text('Mellat'), findsNothing);
      expect(find.text('شمارهٔ کارت'), findsWidgets);
      expect(find.text('۶۲۱۹ ۸۶۱۲ ۳۴۵۶ ۴۸۲۱'), findsOneWidget);
      expect(find.text('مشخصات کارت'), findsWidgets);
      // R-336 merged list: every account's transactions together,
      // with real counts in the header.
      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
      expect(
        find.text('۵ تراکنش · همه حساب‌ها · ۲ در انتظار دلیل'),
        findsOneWidget,
      );
      expect(find.byType(ParadiseTransactionRow), findsNWidgets(5));
      // The OTHER account's row is right here too — no swipe
      // needed.
      expect(find.text('واریز ملت'), findsOneWidget);
      // Day groups: today, yesterday, then the Jalali date.
      expect(find.text('امروز'), findsOneWidget);
      expect(find.text('دیروز'), findsOneWidget);
      expect(find.text('۱۹ آبان'), findsOneWidget);
      // Dots reflect the shown card: first elongated, second not.
      expect(_dotWidth(tester, 0), 22);
      expect(_dotWidth(tester, 1), 7);
    });

    testWidgets('the merged list is capped at the newest 30 (R-336)',
        (tester) async {
      final store = await _seedDeckMany();
      await _pumpAssets(tester, store);

      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
      expect(find.text('۳۰ تراکنش · همه حساب‌ها'), findsOneWidget);
      // The newest row is visible without scrolling.
      expect(find.text('هزینهٔ ۱'), findsOneWidget);

      // Scroll the bank tab down to the end of the merged list:
      // the 30th row is there; the 31st never is.
      var found = false;
      for (var i = 0; i < 40 && !found; i++) {
        await tester.dragFrom(const Offset(400, 900), const Offset(0, -400));
        await tester.pump();
        found = tester.any(find.text('هزینهٔ ۳۰'));
      }
      expect(find.text('هزینهٔ ۳۰'), findsOneWidget);
      expect(find.text('هزینهٔ ۳۱'), findsNothing);
    });

    testWidgets('no scan or refresh button anywhere on the page',
        (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store);

      expect(find.byIcon(Icons.refresh_outlined), findsNothing);
      expect(find.byIcon(Icons.refresh), findsNothing);
      expect(find.byIcon(Icons.sms_outlined), findsNothing);
      expect(find.text('بررسی پیامک'), findsNothing);
      expect(find.textContaining('اسکن'), findsNothing);
      expect(find.byTooltip('به‌روزرسانی قیمت‌های زنده'), findsNothing);
      expect(find.textContaining('تخمینی'), findsNothing);
    });

    testWidgets('monthly summary totals the current Jalali month only',
        (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store);

      expect(find.text('واریز آذر'), findsOneWidget);
      expect(find.text('برداشت آذر'), findsOneWidget);
      // R-336: the summary spans ALL accounts now. In: Blu's
      // 800,000 Rial + Mellat's 300,000 Rial = 110,000 Toman,
      // 2 deposits. The Aban deposit never counts.
      expect(find.text('+۱۱۰٬۰۰۰ تومان'), findsOneWidget);
      expect(find.text('۲ واریز'), findsOneWidget);
      // Out: 450,000 + 125,000 Rial = 57,500 Toman, 2 withdrawals
      // (both Blu's — Mellat has none).
      expect(find.text('−۵۷٬۵۰۰ تومان'), findsOneWidget);
      expect(find.text('۲ برداشت'), findsOneWidget);
    });

    testWidgets('swiping moves the deck and dots, the merged list stays',
        (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store);

      // RTL: dragging right advances to the next card.
      await tester.fling(find.byType(PageView), const Offset(400, 0), 1000);
      await tester.pumpAndSettle();

      // R-336: the deck and dots move, but the merged list below
      // stays exactly as it was — it no longer follows the pager.
      expect(_dotWidth(tester, 0), 7);
      expect(_dotWidth(tester, 1), 22);
      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
      expect(find.byType(ParadiseTransactionRow), findsNWidgets(5));
      expect(find.text('واریز ملت'), findsOneWidget);
      expect(find.text('+۱۱۰٬۰۰۰ تومان'), findsOneWidget);
    });

    testWidgets('tapping the peeking card opens its history', (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store);

      // The next card peeks at the left edge; tap that strip.
      // R-336: a card tap is the deep dive — the full history of
      // THAT account opens (Mellat, the peeking one).
      final deck = tester.getRect(find.byType(PageView));
      await tester.tapAt(Offset(deck.left + 12, deck.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('سابقه حساب'), findsOneWidget);
      expect(find.text('مشخصات حساب'), findsOneWidget);
    });

    testWidgets('the details pill opens the account flow', (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store);

      await tester.tap(find.text('مشخصات کارت').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('سابقه حساب'), findsOneWidget);
      expect(find.text('مشخصات حساب'), findsOneWidget);
    });
  });

  group('discovery without a button (R-246, R-332)', () {
    const refahBody =
        'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';

    Future<Phase5Store> seedEmpty() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      return Phase5Store(JsonStore());
    }

    testWidgets('opening Assets surfaces the candidate, creates nothing',
        (tester) async {
      final store = await seedEmpty();
      await _pumpAssets(
        tester,
        store,
        smsService: _FakeSmsService(
          inbox: [
            SmsRecord(
              sender: 'RighTel',
              body: refahBody,
              dateMillis: _now.millisecondsSinceEpoch,
            ),
          ],
        ),
      );

      // No button was pressed: the candidate is already here,
      // with confirm/skip, and no account exists yet.
      expect(find.text('حساب پیدا شده'), findsOneWidget);
      expect(find.textContaining('بانک رفاه'), findsOneWidget);
      expect(find.text('افزودن حساب'), findsOneWidget);
      expect(find.text('نادیده گرفتن'), findsOneWidget);
      expect(find.text('حساب بانکی ثبت نشده است'), findsOneWidget);
      final ledger = LedgerStore(backend: JsonStore());
      expect(await ledger.loadAccounts(), isEmpty);
    });

    testWidgets('confirming the inline candidate creates the account',
        (tester) async {
      final store = await seedEmpty();
      await _pumpAssets(
        tester,
        store,
        smsService: _FakeSmsService(
          inbox: [
            SmsRecord(
              sender: 'RighTel',
              body: refahBody,
              dateMillis: _now.millisecondsSinceEpoch,
            ),
          ],
        ),
      );
      expect(find.text('افزودن حساب'), findsOneWidget);

      await tester.tap(find.text('افزودن حساب'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      // The account now exists, its card shows, the candidate
      // section is gone.
      final ledger = LedgerStore(backend: JsonStore());
      final accounts = await ledger.loadAccounts();
      expect(accounts, hasLength(1));
      expect(accounts.single.bankName, 'Refah');
      expect(find.text('بانک رفاه'), findsWidgets);
      expect(find.text('حساب پیدا شده'), findsNothing);
      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
    });

    testWidgets('skipping remembers and never re-offers on Assets',
        (tester) async {
      final store = await seedEmpty();
      final fake = _FakeSmsService(
        inbox: [
          SmsRecord(
            sender: 'RighTel',
            body: refahBody,
            dateMillis: _now.millisecondsSinceEpoch,
          ),
        ],
      );
      await _pumpAssets(tester, store, smsService: fake);
      expect(find.text('نادیده گرفتن'), findsOneWidget);

      await tester.tap(find.text('نادیده گرفتن'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('حساب پیدا شده'), findsNothing);
      final ledger = LedgerStore(backend: JsonStore());
      expect(await ledger.loadAccounts(), isEmpty);
      final stored = await AccountDiscoveryStore().load();
      expect(stored, hasLength(1));
      expect(stored.single.status, DiscoveryStatus.skipped);

      // Reopening the page does not nag: the skipped candidate
      // stays off Assets (it remains on the review page).
      await tester.pumpWidget(const SizedBox());
      await _pumpAssets(tester, store, smsService: fake);
      expect(find.text('حساب پیدا شده'), findsNothing);
      expect(find.text('افزودن حساب'), findsNothing);
      expect(await ledger.loadAccounts(), isEmpty);
    });
  });

  group('personal tab (R-332 stage 4)', () {
    testWidgets('same rate card as Home, no forbidden word', (tester) async {
      final store = await _seedDeck();
      await _pumpAssets(tester, store, initialTab: 1);

      expect(find.text('نرخ روز'), findsOneWidget);
      expect(find.byType(ParadiseRateCard), findsOneWidget);
      expect(find.text('مجموع دارایی‌های شخصی'), findsOneWidget);
      expect(find.text('هنوز دارایی ثبت نشده است'), findsOneWidget);
      expect(find.textContaining('تخمینی'), findsNothing);
      expect(find.byIcon(Icons.refresh_outlined), findsNothing);
    });
  });
}
