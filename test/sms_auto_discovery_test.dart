// Automatic SMS discovery tests (R-029, R-030, D-016, D-017).
//
// Regression tests for the two bugs the owner reported on v0.1.1
// (2026-12-10):
//
// 1. EMPTY PAGE: the bank accounts page was empty on a fresh install
//    even though bank SMS are in the inbox. The cause was verified in
//    code: the re-scan returned early when the monitored-senders list
//    was empty, every apply refused unmonitored senders, and nothing
//    in the app ever saved a monitored sender — the DetectedSenders
//    page that used to fill the list does not exist. The fix: the
//    re-scan reads the whole inbox, detects the bank from the message
//    body alone, and creates the account from the first real bank SMS
//    it finds; the sender is recorded as discovered, never used as a
//    filter.
//
// 2. GATE ASKS AGAIN: the permission gate asked for auto-start on
//    every launch, because the confirmation lived only in memory.
//    The fix: the confirmation is persisted in SharedPreferences.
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
          (m) =>
              beforeDateMillis == null ||
              m.dateMillis <= beforeDateMillis,
        )
        .toList()
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    return rows.take(limit).toList();
  }

  @override
  void startListening({required void Function(SmsRecord) onMessage}) {
    // Live listening is best-effort; the re-scan is what these
    // tests exercise.
  }
}

void main() {
  group('automatic sender discovery (R-029, D-016)', () {
    setUp(() {
      // A fresh install: empty storage, no monitored senders.
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    testWidgets('a Refah SMS creates the account on a fresh install',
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

      // The account card is there — the page is not empty any more.
      // The card shows the stored English bank name (the Persian
      // display name lives in the transaction rows).
      expect(find.text('Refah'), findsOneWidget);
      expect(find.text('حساب بانکی ثبت نشده است'), findsNothing);
      // The scan button is visible for the next manual re-scan.
      expect(find.text('بررسی پیامک'), findsOneWidget);
    });

    testWidgets('a Mellat SMS with an empty sender creates the account',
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

      expect(find.text('Mellat'), findsOneWidget);
      expect(find.text('حساب بانکی ثبت نشده است'), findsNothing);
    });

    testWidgets('an OTP-only inbox creates no account', (tester) async {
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
      expect(find.text('بررسی پیامک'), findsOneWidget);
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
