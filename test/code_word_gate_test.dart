// Code-word device registration gate tests (R-369, D-121).
//
// First install: code word -> server registration -> PIN setup
// -> fingerprint offer -> app. Wrong code: one generic error.
// Offline: plain connection explanation. Upgrade (registered
// device): no code-word prompt ever. PIN-set but
// never-registered: asked once after the PIN unlock.

// ignore: deprecated_member_use -- matches the app-wide material import; CI info ceiling
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/auth/biometric_auth.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/supabase_service.dart';

import 'isolate_test_helpers.dart';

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

class FakeBiometrics implements BiometricAuth {
  FakeBiometrics({required this.available});

  final bool available;
  var authenticateCalls = 0;

  @override
  Future<bool> get isAvailable async => available;

  @override
  Future<bool> authenticate() async {
    authenticateCalls++;
    return true;
  }
}

void main() {
  final now = DateTime(2026, 12, 16, 12, 0, 0);

  PinAuth auth(MemoryPinStore store) =>
      PinAuth(store: store, iterations: 100, now: () => now);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const unlockedChild = Text('bank accounts page');

  Future<void> tapPin(WidgetTester tester, String digits) async {
    const fa = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
    for (var i = 0; i < digits.length; i++) {
      await tester.tap(find.text(fa[int.parse(digits[i])]));
      await tester.pump();
    }
  }

  group('codeWordRequiredFor predicate', () {
    test('registered device never needs the code word (upgrade)', () {
      expect(
        DeviceAuth.codeWordRequiredFor(registered: true, hasPrevKey: false),
        isFalse,
      );
      expect(
        DeviceAuth.codeWordRequiredFor(registered: true, hasPrevKey: true),
        isFalse,
      );
    });

    test('mid-rotation device proves itself, no code word', () {
      expect(
        DeviceAuth.codeWordRequiredFor(registered: false, hasPrevKey: true),
        isFalse,
      );
    });

    test('never-registered device needs the code word', () {
      expect(
        DeviceAuth.codeWordRequiredFor(registered: false, hasPrevKey: false),
        isTrue,
      );
    });
  });

  group('first install', () {
    testWidgets('code word first, then PIN setup, then the app',
        (tester) async {
      final store = MemoryPinStore();
      String? sentCode;
      var required = true;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: FakeBiometrics(available: false),
            now: () => now,
            codeWordRequired: () async => required,
            registerWithCodeWord: (code) async {
              sentCode = code;
              required = false;
              return CodeWordRegistrationResult.registered;
            },
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ثبت این دستگاه'), findsOneWidget);
      expect(find.text('تعیین رمز عبور'), findsNothing);
      expect(find.text('bank accounts page'), findsNothing);

      await tester.enterText(find.byType(TextField), 'my-code-word');
      await tester.tap(find.text('ثبت دستگاه'));
      await tester.pumpAndSettle();
      expect(sentCode, 'my-code-word');
      expect(find.text('تعیین رمز عبور'), findsOneWidget);

      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '1234');
          await tester.tap(find.text('ادامه'));
          await tester.pump();
          await tapPin(tester, '1234');
        },
        () => store.record != null,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
    });

    testWidgets('wrong code shows one generic error and stays', (tester) async {
      final store = MemoryPinStore();
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: FakeBiometrics(available: false),
            now: () => now,
            codeWordRequired: () async => true,
            registerWithCodeWord: (_) async =>
                CodeWordRegistrationResult.wrongCode,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'nope');
      await tester.tap(find.text('ثبت دستگاه'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('کد درست نیست'),
        findsOneWidget,
      );
      expect(find.text('ثبت این دستگاه'), findsOneWidget);
      expect(find.text('تعیین رمز عبور'), findsNothing);
      expect(store.record, isNull);
    });

    testWidgets('offline first run explains the connection need',
        (tester) async {
      final store = MemoryPinStore();
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: FakeBiometrics(available: false),
            now: () => now,
            codeWordRequired: () async => true,
            registerWithCodeWord: (_) async =>
                CodeWordRegistrationResult.unavailable,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The explanation is on the screen before any attempt.
      expect(
        find.textContaining('یک بار به اینترنت نیاز دارد'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'my-code-word');
      await tester.tap(find.text('ثبت دستگاه'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('اتصال اینترنت لازم است'),
        findsOneWidget,
      );
      expect(find.text('bank accounts page'), findsNothing);
    });

    testWidgets('fingerprint is offered once after PIN setup', (tester) async {
      final store = MemoryPinStore();
      final biometrics = FakeBiometrics(available: true);
      var required = true;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: biometrics,
            now: () => now,
            codeWordRequired: () async => required,
            registerWithCodeWord: (_) async {
              required = false;
              return CodeWordRegistrationResult.registered;
            },
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'my-code-word');
      await tester.tap(find.text('ثبت دستگاه'));
      await tester.pumpAndSettle();
      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '1234');
          await tester.tap(find.text('ادامه'));
          await tester.pump();
          await tapPin(tester, '1234');
        },
        () => store.record != null,
      );
      expect(find.text('ورود با اثر انگشت'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
      await tester.tap(find.text('فعال‌کردن اثر انگشت'));
      await tester.pumpAndSettle();
      expect(biometrics.authenticateCalls, 1);
      expect(find.text('bank accounts page'), findsOneWidget);
    });
  });

  group('upgrade and existing devices', () {
    testWidgets('registered device with no PIN goes straight to setup',
        (tester) async {
      final store = MemoryPinStore();
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: FakeBiometrics(available: false),
            now: () => now,
            codeWordRequired: () async => false,
            registerWithCodeWord: (_) async =>
                throw StateError('must not be called'),
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('تعیین رمز عبور'), findsOneWidget);
      expect(find.text('ثبت این دستگاه'), findsNothing);
    });

    testWidgets('registered device unlocks with PIN, no code prompt',
        (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: FakeBiometrics(available: false),
            now: () => now,
            codeWordRequired: () async => false,
            registerWithCodeWord: (_) async =>
                throw StateError('must not be called'),
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ورود به پارادایس'), findsOneWidget);
      expect(find.text('ثبت این دستگاه'), findsNothing);
      await runIsolateInteraction(
        tester,
        () => tapPin(tester, '1234'),
        () async => find.text('bank accounts page').evaluate().isNotEmpty,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
      expect(find.text('ثبت این دستگاه'), findsNothing);
    });

    testWidgets(
        'PIN-set but never-registered install is asked once after unlock',
        (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            biometrics: FakeBiometrics(available: false),
            now: () => now,
            codeWordRequired: () async => true,
            registerWithCodeWord: (_) async =>
                CodeWordRegistrationResult.registered,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ورود به پارادایس'), findsOneWidget);
      await runIsolateInteraction(
        tester,
        () => tapPin(tester, '1234'),
        () async => find.text('ثبت این دستگاه').evaluate().isNotEmpty,
      );
      expect(find.text('ثبت این دستگاه'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
      await tester.enterText(find.byType(TextField), 'my-code-word');
      await tester.tap(find.text('ثبت دستگاه'));
      await tester.pumpAndSettle();
      expect(find.text('bank accounts page'), findsOneWidget);
    });
  });
}
