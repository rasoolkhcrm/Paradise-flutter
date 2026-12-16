// PIN lock screen and settings widget tests (R-014, D-022).
//
// The lock screen must show the setup screen on first launch, the
// lock screen afterwards, and the app itself only after the correct
// PIN. Coming back from the background after the timeout must ask
// for the PIN again. PIN change in settings requires the old PIN.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/supabase/device_auth.dart';

import 'isolate_test_helpers.dart';

/// In-memory [PinStore] so the widget tests never touch the device.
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

void main() {
  var now = DateTime(2026, 12, 10, 12, 0, 0);

  PinAuth auth(MemoryPinStore store) => PinAuth(
        store: store,
        iterations: 100,
        now: () => now,
      );

  setUp(() {
    now = DateTime(2026, 12, 10, 12, 0, 0);
    // The lock screen stores the derived device sync key (D-033)
    // and the settings page reads package info and counts at
    // unlock time, so the plugin storage must exist in tests.
    // R-369: an already-registered device — no code-word prompt.
    SharedPreferences.setMockInitialValues({'sync_key_registered': true});
  });

  /// The app behind the lock: visible only after an unlock.
  const unlockedChild = Text('bank accounts page');

  /// Taps PIN digits on the on-screen keypad (Persian digits;
  /// there is no text field on the login screen anymore).
  Future<void> tapPin(WidgetTester tester, String digits) async {
    const fa = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
    for (var i = 0; i < digits.length; i++) {
      await tester.tap(find.text(fa[int.parse(digits[i])]));
      await tester.pump();
    }
  }

  /// Setup flow: first entry, «ادامه», confirmation (auto-submits).
  Future<void> setupPin(
    WidgetTester tester,
    String first,
    String confirm,
  ) async {
    await tapPin(tester, first);
    await tester.tap(find.text('ادامه'));
    await tester.pump();
    await tapPin(tester, confirm);
  }

  group('PinLock setup', () {
    testWidgets('first launch shows the PIN setup screen, not the app',
        (tester) async {
      final store = MemoryPinStore();
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('تعیین رمز عبور'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
    });

    testWidgets('mismatched confirmation shows an error and stays locked',
        (tester) async {
      final store = MemoryPinStore();
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      await setupPin(tester, '1234', '4321');
      // Auto-submit: the full confirmation submits by itself.
      await tester.pumpAndSettle();
      expect(find.text('دو رمز واردشده یکی نیست؛ دوباره وارد کنید.'),
          findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
      expect(store.record, isNull);
    });

    testWidgets('matching PINs set the PIN and open the app', (tester) async {
      final store = MemoryPinStore();
      var unlocked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            onUnlocked: () => unlocked = true,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Auto-submit: the full confirmation submits by itself.
      // setPin hashes on a worker isolate (P-09), so the submit
      // must run inside runAsync and wait for the record to
      // land — pumpAndSettle alone never waits for an isolate.
      await runIsolateInteraction(
        tester,
        () => setupPin(tester, '1234', '1234'),
        () => store.record != null,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
      expect(unlocked, isTrue);
      expect(store.record, isNotNull);
    });
  });

  group('PinLock unlock', () {
    testWidgets('a set PIN shows the lock screen, not the app', (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ورود به پارادایس'), findsOneWidget);
      expect(find.text('رمز چهاررقمی خود را وارد کنید'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
    });

    testWidgets('a wrong PIN shows an error and stays locked', (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // A wrong verify writes the failed attempt back to the
      // record, so the record changing is the signal that the
      // isolate work landed.
      final before = store.record;
      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '0000');
        },
        () => store.record != before,
      );
      // Auto-submit: the full PIN submits by itself.
      expect(find.textContaining('رمز اشتباه است'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
    });

    testWidgets('the correct PIN opens the app', (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      var unlocked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            onUnlocked: () => unlocked = true,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '1234');
        },
        () => unlocked,
      );
      // Auto-submit: the full PIN submits by itself.
      expect(find.text('bank accounts page'), findsOneWidget);
    });
  });

  group('PinLock re-lock on resume', () {
    testWidgets('resume after the timeout asks for the PIN again',
        (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      var unlocked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            // A 1-second timeout so the test can fast-forward it.
            lockTimeout: const Duration(seconds: 1),
            onUnlocked: () => unlocked = true,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '1234');
        },
        () => unlocked,
      );
      // Auto-submit: the full PIN submits by itself.
      expect(find.text('bank accounts page'), findsOneWidget);
      // Background, then forward the clock past the timeout.
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      now = now.add(const Duration(seconds: 2));
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pumpAndSettle();
      expect(find.text('ورود به پارادایس'), findsOneWidget);
      expect(find.text('رمز چهاررقمی خود را وارد کنید'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
    });

    testWidgets('resume within the timeout does not re-lock', (tester) async {
      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      var unlocked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            lockTimeout: const Duration(minutes: 5),
            onUnlocked: () => unlocked = true,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '1234');
        },
        () => unlocked,
      );
      // Auto-submit: the full PIN submits by itself.
      expect(find.text('bank accounts page'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      now = now.add(const Duration(seconds: 30));
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pumpAndSettle();
      expect(find.text('bank accounts page'), findsOneWidget);
    });

    testWidgets(
        'resume while unlocked re-asserts the foreground service (R-338)',
        (tester) async {
      // If the system stopped the service at a foreground-service
      // time limit while backgrounded, foregrounding the app
      // (still unlocked) must start it again — and so must the
      // unlock after a re-lock. The native start is idempotent.
      const channel = MethodChannel('paradise/android/background');
      final starts = <MethodCall>[];
      BackgroundService.androidOverride = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startForegroundService') {
          starts.add(call);
        }
        return true;
      });
      addTearDown(() {
        BackgroundService.androidOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final store = MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      var unlocked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            now: () => now,
            lockTimeout: const Duration(minutes: 5),
            onUnlocked: () => unlocked = true,
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(starts, isEmpty, reason: 'no service before the PIN');
      await runIsolateInteraction(
        tester,
        () async {
          await tapPin(tester, '1234');
        },
        () => unlocked,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
      expect(starts, hasLength(1), reason: 'unlock starts the service');

      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      now = now.add(const Duration(seconds: 30));
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pumpAndSettle();
      expect(find.text('bank accounts page'), findsOneWidget);
      expect(
        starts,
        hasLength(2),
        reason: 'a resume that stays unlocked restarts a '
            'timeout-stopped service',
      );
    });
  });

  group('SettingsPage PIN change', () {
    testWidgets('change with the wrong old PIN shows an error', (tester) async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await runIsolateWork(tester, () => pin.setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(home: SettingsPage(auth: pin)),
      );
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '0000');
      await tester.enterText(fields.at(1), '5678');
      await tester.enterText(fields.at(2), '5678');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'تغییر رمز عبور'),
      );
      // A wrong old PIN writes the failed attempt back, so the
      // record changing is the signal the isolate work landed.
      final before = store.record;
      await runIsolateInteraction(
        tester,
        () async {
          await tester.tap(find.widgetWithText(FilledButton, 'تغییر رمز عبور'));
        },
        () => store.record != before,
      );
      expect(find.text('رمز قبلی اشتباه است.'), findsOneWidget);
      expect(
        (await runIsolateWork(tester, () => pin.verify('1234'))).result,
        PinVerifyResult.ok,
      );
    });

    testWidgets('change with the correct old PIN succeeds', (tester) async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await runIsolateWork(tester, () => pin.setPin('1234', '1234'));
      await tester.pumpWidget(
        MaterialApp(home: SettingsPage(auth: pin)),
      );
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '1234');
      await tester.enterText(fields.at(1), '5678');
      await tester.enterText(fields.at(2), '5678');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'تغییر رمز عبور'),
      );
      // The success message is set only after the device key
      // is re-derived on a worker isolate (P-09, D-033): the
      // record alone changes too early (it is written before
      // the key rotation), so wait for the new key itself to
      // land in preferences.
      await runIsolateInteraction(
        tester,
        () async {
          await tester.tap(find.widgetWithText(FilledButton, 'تغییر رمز عبور'));
        },
        () async {
          final prefs = await SharedPreferences.getInstance();
          return prefs.getString(syncKeyHexKey) != null;
        },
      );
      expect(
        find.text('رمز عبور با موفقیت تغییر کرد.'),
        findsOneWidget,
      );
      expect(
        (await runIsolateWork(tester, () => pin.verify('5678'))).result,
        PinVerifyResult.ok,
      );
    });
  });
}
