// Assets top-tab layout tests (R-252, supersedes the stacked
// R-247 layout).
//
// The Assets page is TWO SEPARATE sections switched from the top
// with a premium segmented control — "حساب‌های بانکی" and
// "دارایی‌های شخصی" — and only one section shows at a time. The
// bank tab keeps the per-bank gradient cards with ALL
// transactions below them (newest first, new ones marked "جدید",
// every row naming its bank); the personal tab shows the
// registered personal assets (or the empty state — nothing
// invented). Seeding follows test/parity_reaudit_test.dart: both
// stores use the SharedPreferences-backed JsonStore, so the
// page's own internal ledger reads the same seeded data.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_segmented_tabs.dart';
import 'package:paradise/ui/widgets/paradise_transaction_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: paradiseLightTheme(),
    // An explicit RTL Directionality: setting MaterialApp's
    // locale to fa would need localization delegates the test
    // app does not have (and AppBar requires them).
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

/// Seeds one Tejarat account with two transactions: a newer
/// withdrawal still waiting for a reason, and an older deposit.
/// Returns the Phase5 store for the page.
Future<Phase5Store> _seedBankData() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Tejarat',
      cardNumber: '5859831111222233',
      accountNumber: '0000012345',
      iban: '',
      balanceRial: 0,
      id: 'acc-tejarat',
      sender: 'tejarat',
      accountClue: '222233',
      createdAtMillis: 1000,
    ),
  ]);
  await ledger.saveDocuments([
    LedgerDocument(
      id: 'doc-new',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: -50000000,
      smsDateMillis: 3000,
      description: 'خرید',
      createdAtMillis: 3000,
    ),
    LedgerDocument(
      id: 'doc-old',
      accountId: 'acc-tejarat',
      kind: 'transaction',
      amountRial: 100000000,
      smsDateMillis: 1000,
      description: 'واریز حقوق',
      createdAtMillis: 1000,
    ),
  ]);
  await ledger.enqueuePendingReason('doc-new');
  return store;
}

Future<void> _pumpAssets(WidgetTester tester, Phase5Store store) async {
  // A tall surface: the bank tab's carousel takes 240 dp, so on
  // the default 600 dp test surface the transactions list is
  // only one row tall and ListView.builder never builds the
  // second row. A real phone is ~800 dp tall; 1400 dp here keeps
  // every seeded row built for the count assertions.
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(_wrap(AssetsPage(store: store)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Seeds TWO accounts (Tejarat with two transactions, Blu with
/// one) for the carousel tests. Returns the Phase5 store.
Future<Phase5Store> _seedTwoBankAccounts() async {
  final store = await _seedBankData();
  final ledger = LedgerStore(backend: JsonStore());
  final accounts = await ledger.loadAccounts();
  await ledger.saveAccounts([
    ...accounts,
    BankAccount(
      bankName: 'Blu',
      cardNumber: '6104331111222233',
      accountNumber: '0000099887',
      iban: '',
      balanceRial: 0,
      id: 'acc-blu',
      sender: 'blu',
      accountClue: '222233',
      createdAtMillis: 1000,
    ),
  ]);
  final docs = await ledger.loadDocuments();
  await ledger.saveDocuments([
    ...docs,
    LedgerDocument(
      id: 'doc-blu',
      accountId: 'acc-blu',
      kind: 'transaction',
      amountRial: 200000000,
      smsDateMillis: 2000,
      description: 'واریز بلو',
      createdAtMillis: 2000,
    ),
  ]);
  return store;
}

/// Switches to the personal-assets tab and lets the swap finish.
Future<void> _openPersonalTab(WidgetTester tester) async {
  await tester.tap(find.text('دارایی‌های شخصی'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  group('Assets top tabs (R-252)', () {
    testWidgets('both tabs exist and the bank tab shows first', (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      expect(find.text('حساب‌های بانکی'), findsOneWidget);
      expect(find.text('دارایی‌های شخصی'), findsOneWidget);
      // The bank tab is showing: transactions are visible.
      expect(find.byType(ParadiseTransactionRow), findsNWidgets(2));
      // The personal tab is NOT showing: its hero and its empty
      // state are absent (the sections are separate, not stacked).
      expect(find.text('مجموع دارایی‌های شخصی'), findsNothing);
      expect(find.text('هنوز دارایی ثبت نشده است'), findsNothing);
    });

    testWidgets('the first tab sits on the right in RTL', (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      final bankX = tester.getTopLeft(find.text('حساب‌های بانکی')).dx;
      final personalX = tester.getTopLeft(find.text('دارایی‌های شخصی')).dx;
      // RTL: the first tab (bank accounts) is rightmost.
      expect(bankX, greaterThan(personalX));
    });

    testWidgets('tapping the personal tab swaps the whole content',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      await _openPersonalTab(tester);

      // Personal content is showing: hero + empty state.
      expect(find.text('مجموع دارایی‌های شخصی'), findsOneWidget);
      expect(find.text('هنوز دارایی ثبت نشده است'), findsOneWidget);
      // Bank content is gone: no transaction rows, no bank card.
      expect(find.byType(ParadiseTransactionRow), findsNothing);
      expect(find.text('تراکنش‌ها'), findsNothing);

      // Tapping back restores the bank tab.
      await tester.tap(find.text('حساب‌های بانکی'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ParadiseTransactionRow), findsNWidgets(2));
      expect(find.text('مجموع دارایی‌های شخصی'), findsNothing);
    });

    testWidgets('transactions are newest-first with the pending one marked new',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      final rows = tester
          .widgetList<ParadiseTransactionRow>(
            find.byType(ParadiseTransactionRow),
          )
          .toList();
      expect(rows, hasLength(2));
      // The newer transaction is first, and it is the pending one.
      expect(rows.first.doc.id, 'doc-new');
      expect(rows.first.isNew, isTrue);
      expect(rows.last.doc.id, 'doc-old');
      expect(rows.last.isNew, isFalse);
      // R-332: every row still waiting for a reason carries the
      // «در انتظار دلیل» badge (both seeded rows lack a reason;
      // only the newer one is flagged isNew).
      expect(find.text('در انتظار دلیل'), findsNWidgets(2));
    });

    testWidgets('every transaction row shows its bank name', (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      // R-332 stage 4: both rows carry the short Persian bank
      // label only («بانک تجارت») — the masked digits live on
      // the card above, so the date always fits beside the
      // label. Scoped to the rows: the card and the
      // transactions header name the bank too.
      expect(
        find.descendant(
          of: find.byType(ParadiseTransactionRow),
          matching: find.textContaining('بانک تجارت ·'),
        ),
        findsNWidgets(2),
      );
      expect(find.textContaining('•••• ۲۲۳۳'), findsOneWidget);
    });

    testWidgets('withdrawal and deposit show signed amounts', (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      // The sign is explicit text, never colour alone: the
      // withdrawal carries a minus, the deposit a plus.
      expect(find.text('−۵٬۰۰۰٬۰۰۰'), findsOneWidget);
      expect(find.text('+۱۰٬۰۰۰٬۰۰۰'), findsOneWidget);
      // The direction marks are still there: up for money out,
      // down for money in — once in the rows, once in the
      // monthly summary bar below them (R-332 stage 4).
      expect(find.byIcon(Icons.arrow_upward_rounded), findsNWidgets(2));
      expect(find.byIcon(Icons.arrow_downward_rounded), findsNWidgets(2));
    });

    testWidgets('tapping a transaction opens the reason sheet', (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      expect(find.text('دلیل تراکنش'), findsNothing);
      await tester.tap(find.text('خرید'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('دلیل تراکنش'), findsOneWidget);
    });

    testWidgets(
        'with no personal assets the empty state shows and nothing is invented',
        (tester) async {
      final store = await _seedBankData();
      await _pumpAssets(tester, store);

      await _openPersonalTab(tester);

      expect(find.text('هنوز دارایی ثبت نشده است'), findsOneWidget);
      // No asset card exists: no edit button anywhere on the page.
      expect(find.byTooltip('ویرایش'), findsNothing);
    });
  });

  group('Assets bank carousel (R-253, R-336)', () {
    testWidgets('one card at a time, with dots and the merged rows',
        (tester) async {
      final store = await _seedTwoBankAccounts();
      await _pumpAssets(tester, store);

      // R-332 stage 4: dots only, no counter. R-336: the merged
      // list below the deck carries EVERY account's rows.
      expect(find.text('۱ از ۲'), findsNothing);
      expect(
          find.byKey(const ValueKey('assets-carousel-dot-0')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('assets-carousel-dot-1')), findsOneWidget);
      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
      expect(find.byType(ParadiseTransactionRow), findsNWidgets(3));
      expect(find.text('خرید'), findsOneWidget);
      expect(find.text('واریز حقوق'), findsOneWidget);
      expect(find.text('واریز بلو'), findsOneWidget);
    });

    testWidgets('the first card is the one showing, Persian names only',
        (tester) async {
      final store = await _seedTwoBankAccounts();
      await _pumpAssets(tester, store);

      // R-332 stage 4: the deck peeks the next card at the edge,
      // and every card carries its Persian bank name only —
      // never the Latin stored name.
      expect(find.text('بانک تجارت'), findsWidgets);
      expect(find.text('بانک بلو'), findsOneWidget);
      expect(find.text('Tejarat'), findsNothing);
      expect(find.text('Blu'), findsNothing);
    });

    testWidgets('swiping moves the deck; the merged list stays put',
        (tester) async {
      final store = await _seedTwoBankAccounts();
      await _pumpAssets(tester, store);

      // In RTL, swiping RIGHT moves to the next card (D-053:
      // Flutter's default under an RTL Directionality is
      // RTL-natural; drag-right advances).
      await tester.fling(
        find.byType(PageView),
        const Offset(400, 0),
        1000,
      );
      await tester.pumpAndSettle();

      // R-336: the rows below no longer follow the pager — every
      // account's rows stay, and the header stays merged.
      expect(find.byType(ParadiseTransactionRow), findsNWidgets(3));
      expect(find.text('واریز بلو'), findsOneWidget);
      expect(find.text('خرید'), findsOneWidget);
      expect(find.text('تراکنش‌های اخیر'), findsOneWidget);
    });

    testWidgets(
        'tapping a dot jumps to its page; a card tap opens '
        'that account history', (tester) async {
      final store = await _seedTwoBankAccounts();
      await _pumpAssets(tester, store);

      await tester.tap(find.byKey(const ValueKey('assets-carousel-dot-1')));
      await tester.pumpAndSettle();
      // The Blu card is centred now: tapping the deck opens the
      // FULL history of that one account (R-336), which loads
      // gradually while scrolling.
      final deck = tester.getRect(find.byType(PageView));
      await tester.tapAt(deck.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('سابقه حساب'), findsOneWidget);
    });
  });

  group('ParadiseSegmentedTabs (R-252)', () {
    testWidgets('tapping a tab reports its index and marks it selected',
        (tester) async {
      var selected = 0;
      await tester.pumpWidget(
        _wrap(
          ParadiseSegmentedTabs(
            tabs: const [
              ParadiseSegmentedTab(label: 'یکم', icon: Icons.home),
              ParadiseSegmentedTab(label: 'دوم', icon: Icons.star),
            ],
            selectedIndex: selected,
            onChanged: (i) => selected = i,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('دوم'));
      await tester.pump();
      expect(selected, 1);
    });

    testWidgets('the first tab is rightmost in RTL', (tester) async {
      await tester.pumpWidget(
        _wrap(
          ParadiseSegmentedTabs(
            tabs: const [
              ParadiseSegmentedTab(label: 'یکم'),
              ParadiseSegmentedTab(label: 'دوم'),
            ],
            selectedIndex: 0,
            onChanged: _noop,
          ),
        ),
      );
      await tester.pump();

      final firstX = tester.getTopLeft(find.text('یکم')).dx;
      final secondX = tester.getTopLeft(find.text('دوم')).dx;
      expect(firstX, greaterThan(secondX));
    });
  });
}

void _noop(int _) {}
