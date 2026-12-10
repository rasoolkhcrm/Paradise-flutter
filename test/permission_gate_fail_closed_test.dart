// Permission-gate fail-closed tests (R-021).
//
// Regression tests for the fail-open bug the parity re-audit found:
// a permission check that timed out (10 seconds) or errored marked
// every step granted, so a hung platform channel silently passed
// the gate and the app started without all permissions granted —
// contradicting "the app does not start until all permissions are
// granted". The gate must now FAIL CLOSED: on a timeout or error
// the steps stay ungranted, the gate stays blocked, and a
// "try again" button re-runs the check.
//
// These tests drive the real gate with a mocked permission_handler
// platform channel (see permission_channel_mock.dart) and a fake
// SMS service, so no real permission is ever requested.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'permission_channel_mock.dart';

/// Fake SMS service: Android behaviour on the host, with a canned
/// permission result.
class FakeGateSmsService extends SmsService {
  FakeGateSmsService({this.granted = true}) : super(forAndroidOverride: true);

  final bool granted;

  @override
  Future<bool> get isPermissionGranted async => granted;
}

Future<void> _pumpGate(
  WidgetTester tester, {
  required FakeGateSmsService sms,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('fa'),
      home: PermissionGate(
        smsService: sms,
        child: const Text('inside'),
      ),
    ),
  );
}

void main() {
  group('permission gate fails closed (R-021)', () {
    setUp(() {
      // Auto-start already confirmed, so only the three real
      // permission checks decide whether the gate passes.
      SharedPreferences.setMockInitialValues(<String, Object>{
        autoStartConfirmedKey: true,
      });
    });

    tearDown(clearPermissionMock);

    testWidgets('a timing-out check does NOT pass the gate',
        (tester) async {
      // A hung platform channel: the check never returns.
      installPermissionMock(hang: true);

      await _pumpGate(tester, sms: FakeGateSmsService());

      // Still on the loading skeleton while the check runs.
      expect(find.text('inside'), findsNothing);

      // Past the 10-second timeout the gate must be BLOCKED, not
      // passed: the child stays hidden and the retry button shows.
      await tester.pump(const Duration(seconds: 11));
      await tester.pump();
      expect(find.text('inside'), findsNothing);
      expect(find.text('مجوزهای لازم'), findsOneWidget);
      expect(find.text('تلاش دوباره'), findsOneWidget);
    });

    testWidgets('a throwing check does NOT pass the gate',
        (tester) async {
      // A broken platform channel: every check throws.
      installPermissionMock(throwError: true);

      await _pumpGate(tester, sms: FakeGateSmsService());
      await tester.pumpAndSettle();

      expect(find.text('inside'), findsNothing);
      expect(find.text('مجوزهای لازم'), findsOneWidget);
      expect(find.text('تلاش دوباره'), findsOneWidget);
    });

    testWidgets('retry after a failure passes the gate once granted',
        (tester) async {
      installPermissionMock(throwError: true);

      await _pumpGate(tester, sms: FakeGateSmsService());
      await tester.pumpAndSettle();
      expect(find.text('تلاش دوباره'), findsOneWidget);

      // The platform channel recovers: every permission is granted.
      clearPermissionMock();
      installPermissionMock();

      await tester.tap(find.text('تلاش دوباره'));
      await tester.pumpAndSettle();

      expect(find.text('inside'), findsOneWidget);
      expect(find.text('مجوزهای لازم'), findsNothing);
      expect(find.text('تلاش دوباره'), findsNothing);
    });

    testWidgets('a denied notification keeps the gate blocked',
        (tester) async {
      // Notification denied, battery granted: a plain denial, not
      // a check failure, so there is no retry banner — the owner
      // grants the next permission through the normal button.
      installPermissionMock(notificationStatus: 0);

      await _pumpGate(tester, sms: FakeGateSmsService());
      await tester.pumpAndSettle();

      expect(find.text('inside'), findsNothing);
      expect(find.text('مجوزهای لازم'), findsOneWidget);
      expect(find.text('تلاش دوباره'), findsNothing);
      expect(find.text('اعطای مجوز بعدی'), findsOneWidget);
    });

    testWidgets('granted permissions pass the gate at once',
        (tester) async {
      installPermissionMock();

      await _pumpGate(tester, sms: FakeGateSmsService());
      await tester.pumpAndSettle();

      expect(find.text('inside'), findsOneWidget);
      expect(find.text('مجوزهای لازم'), findsNothing);
    });
  });
}
