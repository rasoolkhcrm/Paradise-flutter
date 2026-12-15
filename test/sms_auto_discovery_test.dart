// Confirm-first SMS discovery tests (R-246, D-046).
//
// The owner tested v1.1.0 and reported that the app identified and
// saved ALL his bank accounts by itself, which he did not want.
// Accounts are no longer created automatically from SMS: the inbox
// scan only DETECTS candidate accounts from message bodies, shows
// them to the owner on the discovery review page, and creates an
// account only when he confirms that candidate. Skipped candidates
// stay remembered under "discovered, not added" and are never
// re-offered as pending.
//
// The SMS bodies below are SYNTHETIC (invented numbers in the same
// format as the real messages, copied from the R-062 test samples),
// never the owner's real data.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_connectivity_dot.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'permission_channel_mock.dart';

/// Fake SMS service: Android behaviour on the host, with a canned
/// inbox. The sender is the gateway name, not the bank, exactly like
/// the real messages.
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
  Future<bool> startListening({
    required void Function(SmsRecord) onMessage,
  }) async {
    // Live listening is best-effort; the re-scan is what these
    // tests exercise.
    return true;
  }
}

void main() {
  group('confirm-first discovery (R-246, D-046)', () {
    setUp(() {
      // A fresh install: empty storage, no monitored senders.
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    testWidgets('a Refah SMS is discovered but creates no account',
        (tester) async {
      const body =
          'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';
      final fake = FakeSmsService(
        inbox: [
          SmsRecord(
            sender: 'RighTel',
            body: body,
            dateMillis: 1760000000000,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(home: BankAccountsPage(smsService: fake)),
      );
      await tester.pumpAndSettle();

      // The scan found the account — the banner says so — but no
      // account card exists: nothing is created without confirm.
      expect(find.text('Refah'), findsNothing);
      expect(find.text('حساب بانکی ثبت نشده است'), findsOneWidget);
      expect(
        find.textContaining('حساب بانکی جدید پیدا شد'),
        findsOneWidget,
      );
      // Stage 8: NO manual scan button anywhere — discovery is
      // automatic and the banner is the only entry.
      expect(find.text('بررسی پیامک'), findsNothing);
      // R-336: the ONE text-free connection light replaces the
      // pill.
      expect(find.byType(ParadiseConnectivityDot), findsOneWidget);
      expect(find.text('به‌روزرسانی لحظه‌ای'), findsNothing);
    });

    testWidgets('confirming one candidate creates only that one',
        (tester) async {
      const refahBody =
          'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';
      const mellatBody =
          'حساب 0000002223\nبرداشت 3,000,000,700\nمانده 20,221,016,250\n05/09/18-21:21';
      final fake = FakeSmsService(
        inbox: [
          SmsRecord(
            sender: 'RighTel',
            body: refahBody,
            dateMillis: 1760000000000,
          ),
          SmsRecord(
            sender: '',
            body: mellatBody,
            dateMillis: 1760000000001,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(home: BankAccountsPage(smsService: fake)),
      );
      await tester.pumpAndSettle();

      // Two candidates were found, none created.
      expect(find.textContaining('حساب بانکی جدید پیدا شد'), findsOneWidget);
      expect(find.text('Refah'), findsNothing);
      expect(find.text('Mellat'), findsNothing);

      // The review page lists both candidates (the title is both
      // the app bar and the pending section header). It opens
      // from the automatic-discovery banner — no scan button.
      expect(find.text('بررسی پیامک'), findsNothing);
      await tester.tap(find.text('مشاهده'));
      await tester.pumpAndSettle();
      expect(find.text('حساب‌های پیدا شده'), findsWidgets);
      expect(find.textContaining('بانک رفاه'), findsOneWidget);
      expect(find.textContaining('بانک ملت'), findsOneWidget);

      // Confirm only the Refah candidate: tap the add button on
      // its own card, not the other candidate's.
      final refahCard = find.ancestor(
        of: find.textContaining('بانک رفاه'),
        matching: find.byType(ParadiseCard),
      );
      await tester.tap(
        find.descendant(
          of: refahCard,
          matching: find.text('افزودن حساب'),
        ),
      );
      await tester.pumpAndSettle();

      // Refah is gone from the review list; Mellat is still
      // pending there, still uncreated, its complete account
      // number shown unmasked (R-353).
      expect(find.textContaining('۰۰۰۰ ۰۶۷۸ ۹'), findsNothing);
      expect(find.text('بانک ملت • \u2066۰۰۰۰ ۰۰۲۲ ۲۳\u2069'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // Back on the accounts page, only the confirmed account
      // exists. R-332: its card carries the Persian name only.
      expect(find.text('بانک رفاه'), findsOneWidget);
      expect(find.text('Refah'), findsNothing);
      expect(find.text('بانک ملت'), findsNothing);
    });

    testWidgets('skipping a candidate remembers the skip across re-scans',
        (tester) async {
      const body =
          'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';
      final fake = FakeSmsService(
        inbox: [
          SmsRecord(
            sender: 'RighTel',
            body: body,
            dateMillis: 1760000000000,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(home: BankAccountsPage(smsService: fake)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('مشاهده'));
      await tester.pumpAndSettle();
      expect(find.text('حساب‌های پیدا شده'), findsWidgets);

      await tester.tap(find.text('نادیده گرفتن'));
      await tester.pumpAndSettle();

      // The candidate moved to the skipped section and is no
      // longer pending — the select-all row is gone — and no
      // account was created.
      expect(find.text('کشف‌شده، اضافه‌نشده'), findsOneWidget);
      expect(find.textContaining('بانک رفاه'), findsOneWidget);
      expect(find.textContaining('انتخاب همه'), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Refah'), findsNothing);
      expect(find.text('حساب بانکی ثبت نشده است'), findsOneWidget);

      // The skipped candidate stays reachable from its banner
      // (stage 8: no scan button), and a re-scan does not
      // re-offer it as pending.
      expect(find.text('بررسی پیامک'), findsNothing);
      expect(
        find.textContaining('حساب کشف‌شده اضافه نشده است'),
        findsOneWidget,
      );
      await tester.tap(find.text('مشاهده'));
      await tester.pumpAndSettle();
      expect(find.textContaining('انتخاب همه'), findsNothing);
      expect(find.text('کشف‌شده، اضافه‌نشده'), findsOneWidget);
      expect(find.textContaining('بانک رفاه'), findsOneWidget);
    });

    testWidgets(
        'a Mellat SMS with an empty sender is discovered, then confirmed',
        (tester) async {
      // Mellat's old bare format names no bank anywhere and comes
      // with no sender: the body alone must be enough.
      const body =
          'حساب 0000002223\nبرداشت 3,000,000,700\nمانده 20,221,016,250\n05/09/18-21:21';
      final fake = FakeSmsService(
        inbox: [
          SmsRecord(sender: '', body: body, dateMillis: 1760000000000),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(home: BankAccountsPage(smsService: fake)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mellat'), findsNothing);
      expect(
        find.textContaining('حساب بانکی جدید پیدا شد'),
        findsOneWidget,
      );

      await tester.tap(find.text('مشاهده'));
      await tester.pumpAndSettle();
      expect(find.textContaining('بانک ملت'), findsOneWidget);

      await tester.tap(find.text('افزودن حساب'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('بانک ملت'), findsOneWidget);
      expect(find.text('Mellat'), findsNothing);
      expect(find.text('حساب بانکی ثبت نشده است'), findsNothing);
    });

    testWidgets('an OTP-only inbox creates nothing and discovers nothing',
        (tester) async {
      const body = 'رمز پویا: 123456\nمبلغ خرید: 100,000 تومان';
      final fake = FakeSmsService(
        inbox: [
          SmsRecord(sender: 'Blu', body: body, dateMillis: 1760000000000),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(home: BankAccountsPage(smsService: fake)),
      );
      await tester.pumpAndSettle();

      expect(find.text('حساب بانکی ثبت نشده است'), findsOneWidget);
      expect(
        find.textContaining('حساب بانکی جدید پیدا شد'),
        findsNothing,
      );
      // No scan button and no discovery banner: nothing was
      // found, so there is nothing to review.
      expect(find.text('بررسی پیامک'), findsNothing);
      expect(find.text('مشاهده'), findsNothing);
    });
  });

  group('auto-start confirmation persists (R-030, D-017)', () {
    setUp(() {
      // The gate checks the notification and battery permissions
      // through the real platform channel: mock it as granted, so
      // only the auto-start confirmation decides the outcome.
      // (The gate fails CLOSED since R-021, so an unmocked channel
      // would block the gate even with auto-start confirmed.)
      installPermissionMock();
    });

    tearDown(clearPermissionMock);

    testWidgets('a confirmed auto-start opens the app at once', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        autoStartConfirmedKey: true,
      });
      final fake = FakeSmsService(inbox: const <SmsRecord>[]);

      await tester.pumpWidget(
        MaterialApp(
          home: PermissionGate(
            smsService: fake,
            child: const Text('inside'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('inside'), findsOneWidget);
      expect(find.text('مجوزهای لازم'), findsNothing);
    });

    testWidgets('an unconfirmed auto-start still shows the gate',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final fake = FakeSmsService(inbox: const <SmsRecord>[]);

      await tester.pumpWidget(
        MaterialApp(
          home: PermissionGate(
            smsService: fake,
            child: const Text('inside'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('inside'), findsNothing);
      expect(find.text('مجوزهای لازم'), findsOneWidget);
      expect(find.text('شروع خودکار'), findsOneWidget);
    });
  });
}
