// Bank-card pager swipe direction (R-212b, owner decision
// 2026-12-10): RIGHT TO LEFT, the Persian RTL standard.
//
// The probe that decided this (a scratch PageView test, since
// deleted) showed Flutter's two cases under an RTL Directionality:
// - reverse: false (the default): the next page sits to the LEFT of
//   the first page, and dragging RIGHT advances to it.
// - reverse: true (what this page used to do): the next page sits
//   to the RIGHT and dragging LEFT advances — LTR behaviour inside
//   a Persian page, the "reversed swipe" the owner reported.
// So the pager must use the default (no `reverse`): first card on
// the right, next card on the left, drag-right advances. These
// tests pump the real page with three seeded accounts and prove
// the order and both drag directions in a Persian (fa) environment.
// The cards themselves stay minimal (R-175): bank/name, balance
// and last update only — this test does not add anything to them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fake SMS service: Android behaviour on the host, empty inbox,
// so the page loads only the seeded accounts and never scans.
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

Future<void> _seedThreeAccounts() async {
  final ledger = LedgerStore(backend: JsonStore());
  await ledger.saveAccounts([
    BankAccount(
      bankName: 'Tejarat',
      cardNumber: '5859831111222233',
      accountNumber: '0000012345',
      iban: 'IR820180000000000012345678',
      balanceRial: 12345678900,
      id: 'acc-tejarat',
      sender: 'Tejarat',
    ),
    BankAccount(
      bankName: 'Melli',
      cardNumber: '6037991122334455',
      accountNumber: '0000098765',
      iban: 'IR120170000000000009876543',
      balanceRial: 4500000000,
      id: 'acc-melli',
      sender: 'Melli',
    ),
    BankAccount(
      bankName: 'Blu',
      cardNumber: '6219861234567890',
      accountNumber: '0000055555',
      iban: 'IR080560000000000005555555',
      balanceRial: 2500000000,
      id: 'acc-blu',
      sender: 'Blu',
    ),
  ]);
}

Future<void> _pumpPage(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(home: BankAccountsPage(smsService: _FakeSmsService())),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('bank-card pager RTL swipe (R-212b)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    testWidgets('page 1 shows only the first card, no neighbour peek',
        (tester) async {
      await _seedThreeAccounts();
      await _pumpPage(tester);

      // M-5/P-1 (screenshot review V2): viewportFraction is 1.0
      // on THIS page, so the next card is not even built while
      // page 1 shows — no peek strip, no cut-off neighbour text.
      // R-332: the card name is Persian only. The dots agree:
      // page 1 of 3, in Persian digits.
      expect(find.text('بانک تجارت'), findsOneWidget);
      expect(find.text('بانک ملی'), findsNothing);
      expect(find.text('بانک بلو'), findsNothing);
      expect(find.text('Tejarat'), findsNothing);
      expect(find.text('۱ / ۳'), findsOneWidget);
    });

    testWidgets('dragging right advances to the next card', (tester) async {
      await _seedThreeAccounts();
      await _pumpPage(tester);

      await tester.drag(find.byType(PageView), const Offset(400, 0));
      await tester.pumpAndSettle();

      expect(find.text('۲ / ۳'), findsOneWidget);
      expect(find.text('بانک ملی'), findsOneWidget);
    });

    testWidgets('dragging left from the first card goes nowhere',
        (tester) async {
      await _seedThreeAccounts();
      await _pumpPage(tester);

      await tester.drag(find.byType(PageView), const Offset(-400, 0));
      await tester.pumpAndSettle();

      // Still on the first card: a left drag is "backwards" in RTL.
      expect(find.text('۱ / ۳'), findsOneWidget);
    });
  });
}
