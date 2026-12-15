// Carousel page indicator (R-272): the shared
// ParadisePagerIndicator on the Assets bank tab and on the Bank
// Accounts page.
//
// The owner's v1.3.1 screenshot showed the old indicator drawn
// wrong: the counter sat at the far LEFT end of the row while the
// wide green pill sat at the far RIGHT end, so the two statements
// of the same fact (page 1 of 4) never read as one group; the
// pill's extra width put its centre 24 dp from its neighbour
// against a 16 dp dot pitch, so it read as a detached bar; and
// because the dot widths changed, the whole row shifted when the
// page changed. These tests pump the REAL pages with four seeded
// accounts and prove the fixed geometry: in RTL the counter sits
// first in reading order beside the dots, the first card's dot is
// the rightmost and is the pill, swiping moves the pill exactly
// one slot left, the counter always agrees with the highlighted
// dot, every dot centre is one fixed slot apart (no shift on
// swipe), the pill shares the dots' vertical centre, and the row
// is centred under the carousel.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: paradiseLightTheme(),
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );
}

Future<Phase5Store> _seedFourAccounts() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final store = Phase5Store(JsonStore());
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    for (var i = 0; i < 4; i++)
      BankAccount(
        bankName: ['Blu', 'Tejarat', 'Melli', 'Sepah'][i],
        cardNumber: '60379911112222${i}0',
        accountNumber: '000001234$i',
        iban: '',
        balanceRial: 1000000000,
        id: 'acc-$i',
        sender: 'x',
        accountClue: '222$i',
        createdAtMillis: 1000 + i,
      ),
  ]);
  return store;
}

Future<void> _pumpAssets(WidgetTester tester, Phase5Store store) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(_wrap(AssetsPage(store: store)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

/// The rendered width of one indicator dot (the AnimatedContainer
/// inside the dot's GestureDetector): R-332 prototype geometry —
/// 22 dp for the active pill, 7 dp for an inactive dot, inside a
/// fixed 44 dp slot (audit F-41 touch target).
double _dotWidth(WidgetTester tester, String key) {
  final containers = find.descendant(
    of: find.byKey(ValueKey(key)),
    matching: find.byType(AnimatedContainer),
  );
  return tester.getSize(containers).width;
}

Offset _dotCenter(WidgetTester tester, String key) =>
    tester.getCenter(find.byKey(ValueKey(key)));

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

  @override
  Future<bool> startListening(
          {required void Function(SmsRecord) onMessage}) async =>
      true;
}

Future<void> _pumpBankAccounts(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  await _seedFourAccounts();
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(home: BankAccountsPage(smsService: _FakeSmsService())),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('carousel indicator RTL geometry (R-272)', () {
    testWidgets(
        'Assets: page 1 highlights the rightmost dot, '
        'dots only, row centred', (tester) async {
      final store = await _seedFourAccounts();
      await _pumpAssets(tester, store);

      // R-332 stage 4: dots only on Assets — no counter.
      expect(find.text('۱ از ۴'), findsNothing);
      // The pill is the rightmost dot: dot 0 is 22 dp wide, the
      // rest are 7 dp, and the centres run right to left.
      expect(_dotWidth(tester, 'assets-carousel-dot-0'), 22);
      for (var i = 1; i < 4; i++) {
        expect(_dotWidth(tester, 'assets-carousel-dot-$i'), 7);
      }
      final centers = [
        for (var i = 0; i < 4; i++)
          _dotCenter(tester, 'assets-carousel-dot-$i'),
      ];
      expect(centers[0].dx, greaterThan(centers[1].dx));
      expect(centers[1].dx, greaterThan(centers[2].dx));
      expect(centers[2].dx, greaterThan(centers[3].dx));
      // One fixed slot apart: every pitch is exactly 44 dp, so
      // the pill is in step with the dots, not a detached bar.
      for (var i = 0; i < 3; i++) {
        expect(
          centers[i].dx - centers[i + 1].dx,
          moreOrLessEquals(44, epsilon: 0.5),
        );
      }
      // Pill and dots share one vertical centre.
      for (final c in centers) {
        expect(c.dy, moreOrLessEquals(centers[0].dy, epsilon: 1));
      }
      // The whole group is centred under the carousel.
      final left = tester
          .getTopLeft(find.byKey(const ValueKey('assets-carousel-dot-3')))
          .dx;
      final right = tester
          .getTopRight(find.byKey(const ValueKey('assets-carousel-dot-0')))
          .dx;
      final screenW = tester.view.physicalSize.width;
      expect(
        (left + right) / 2,
        moreOrLessEquals(screenW / 2, epsilon: 1),
      );
    });

    testWidgets(
        'Assets: swiping moves the pill exactly one slot '
        'left and the dots never shift', (tester) async {
      final store = await _seedFourAccounts();
      await _pumpAssets(tester, store);

      final before = [
        for (var i = 0; i < 4; i++)
          _dotCenter(tester, 'assets-carousel-dot-$i'),
      ];
      await tester.fling(
        find.byType(PageView),
        const Offset(400, 0),
        1000,
      );
      await tester.pumpAndSettle();

      // The highlighted dot follows the page; still no counter.
      expect(find.text('۲ از ۴'), findsNothing);
      expect(_dotWidth(tester, 'assets-carousel-dot-0'), 7);
      expect(_dotWidth(tester, 'assets-carousel-dot-1'), 22);
      expect(_dotWidth(tester, 'assets-carousel-dot-2'), 7);
      expect(_dotWidth(tester, 'assets-carousel-dot-3'), 7);
      // Fixed slots: the dots never move relative to each other
      // when the page changes — only the pill's own width
      // animates, in place.
      final after = [
        for (var i = 0; i < 4; i++)
          _dotCenter(tester, 'assets-carousel-dot-$i'),
      ];
      for (var i = 0; i < 3; i++) {
        expect(
          after[i].dx - after[i + 1].dx,
          moreOrLessEquals(44, epsilon: 0.5),
        );
        expect(
          after[i].dx - after[i + 1].dx,
          moreOrLessEquals(before[i].dx - before[i + 1].dx, epsilon: 0.5),
        );
      }
    });

    testWidgets(
        'Assets: tapping a dot jumps to its page and the '
        'pill follows', (tester) async {
      final store = await _seedFourAccounts();
      await _pumpAssets(tester, store);

      await tester.tap(
        find.byKey(const ValueKey('assets-carousel-dot-3')),
      );
      await tester.pumpAndSettle();
      expect(find.text('۴ از ۴'), findsNothing);
      expect(_dotWidth(tester, 'assets-carousel-dot-3'), 22);
    });

    testWidgets(
        'Assets: the management entry opens the full '
        'account list', (tester) async {
      final store = await _seedFourAccounts();
      await _pumpAssets(tester, store);

      // R-332 stage 4: no counter to tap; the quiet management
      // entry under the summary opens the full list instead.
      await tester.tap(find.text('مدیریت حساب‌های بانکی'));
      await tester.pumpAndSettle();
      // The full list opened: its own counter format ("۱ / ۴",
      // with a slash) is showing.
      expect(find.text('۱ / ۴'), findsOneWidget);
    });

    testWidgets(
        'Bank Accounts: same RTL indicator — pill '
        'rightmost on page 1, one slot left on page 2', (tester) async {
      await _pumpBankAccounts(tester);

      expect(find.text('۱ / ۴'), findsOneWidget);
      expect(_dotWidth(tester, 'bank-accounts-dot-0'), 22);
      for (var i = 1; i < 4; i++) {
        expect(_dotWidth(tester, 'bank-accounts-dot-$i'), 7);
      }
      final counterX = tester.getCenter(find.text('۱ / ۴')).dx;
      expect(
        counterX,
        greaterThan(_dotCenter(tester, 'bank-accounts-dot-0').dx),
      );

      await tester.fling(
        find.byType(PageView),
        const Offset(400, 0),
        1000,
      );
      await tester.pumpAndSettle();

      expect(find.text('۲ / ۴'), findsOneWidget);
      expect(_dotWidth(tester, 'bank-accounts-dot-1'), 22);
      expect(_dotWidth(tester, 'bank-accounts-dot-0'), 7);
    });
  });
}
