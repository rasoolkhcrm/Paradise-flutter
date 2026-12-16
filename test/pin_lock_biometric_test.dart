// PIN lock screen: dialer keypad order, auto-submit without a
// confirm button, and fingerprint unlock (R-252).
//
// The owner's screenshot showed the keypad digits reversed
// (3-2-1 on the top row) because a plain RTL Row mirrors the
// dialer. The keypad must always read 1-2-3, 4-5-6, 7-8-9, 0
// left-to-right, like the phone's own lock screen, with bigger
// keys. The "باز کردن" button is gone: a complete PIN unlocks
// by itself. Fingerprint unlock opens the app exactly like a
// correct PIN, but only when a device sync key is already stored
// from an earlier PIN unlock.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/auth/biometric_auth.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/ui/paradise_tokens.dart';

import 'isolate_test_helpers.dart';

/// In-memory [PinStore] so the widget tests never touch the device.
class _MemoryPinStore implements PinStore {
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

/// Fake fingerprint sensor: the test controls availability and
/// the authentication result.
class _FakeBiometrics implements BiometricAuth {
  _FakeBiometrics({this.available = true, this.result = true});

  bool available;
  bool result;
  int authenticateCalls = 0;

  @override
  Future<bool> get isAvailable async => available;

  @override
  Future<bool> authenticate() async {
    authenticateCalls++;
    return result;
  }
}

void main() {
  var now = DateTime(2026, 12, 10, 12, 0, 0);

  PinAuth auth(_MemoryPinStore store) => PinAuth(
        store: store,
        iterations: 100,
        now: () => now,
      );

  setUp(() {
    now = DateTime(2026, 12, 10, 12, 0, 0);
    // R-369: an already-registered device — no code-word prompt.
    SharedPreferences.setMockInitialValues({'sync_key_registered': true});
    // F-37: a new device stores its random sync key in secure
    // storage at first PIN unlock; mock the channel in memory.
    final secureValues = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (MethodCall call) async {
        final args = (call.arguments as Map?) ?? {};
        switch (call.method) {
          case 'write':
            secureValues[args['key'] as String] = args['value'] as String;
            return null;
          case 'read':
            return secureValues[args['key']];
          case 'delete':
            secureValues.remove(args['key']);
            return null;
          case 'containsKey':
            return secureValues.containsKey(args['key']);
          case 'readAll':
            return secureValues;
          default:
            return null;
        }
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        null,
      );
    });
  });

  const unlockedChild = Text('bank accounts page');

  Future<void> pumpLocked(
    WidgetTester tester,
    _MemoryPinStore store, {
    BiometricAuth? biometrics,
    Duration lockTimeout = const Duration(minutes: 5),
    VoidCallback? onUnlocked,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PinLock(
          auth: auth(store),
          biometrics: biometrics,
          lockTimeout: lockTimeout,
          now: () => now,
          onUnlocked: onUnlocked,
          // R-369: a registered device — PIN/fingerprint only.
          codeWordRequired: () async => false,
          child: unlockedChild,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Taps the on-screen keypad digits in order. The keypad shows
  /// Persian digits.
  Future<void> tapKeypad(WidgetTester tester, String digits) async {
    const fa = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
    for (var i = 0; i < digits.length; i++) {
      final digit = fa[int.parse(digits[i])];
      await tester.tap(find.text(digit));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  group('keypad order and size', () {
    testWidgets('the dialer reads 1-2-3 left to right, never mirrored',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await pumpLocked(tester, store);
      // Persian digits, left to right: 1 is left of 2, 2 left
      // of 3, 7 left of 9. In the old RTL Row this was reversed.
      final x1 = tester.getCenter(find.text('۱')).dx;
      final x2 = tester.getCenter(find.text('۲')).dx;
      final x3 = tester.getCenter(find.text('۳')).dx;
      final x7 = tester.getCenter(find.text('۷')).dx;
      final x9 = tester.getCenter(find.text('۹')).dx;
      expect(x1, lessThan(x2));
      expect(x2, lessThan(x3));
      expect(x7, lessThan(x9));
      // 0 sits in the middle of the bottom row.
      final x0 = tester.getCenter(find.text('۰')).dx;
      expect(x0, closeTo((x1 + x3) / 2, 1.0));
    });

    testWidgets('keys are 68 dp borderless circles (prototype .key)',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await pumpLocked(tester, store);
      // 10 digit keys + 1 backspace key, all 68 dp circles.
      // AnimatedContainer stores width/height as tight
      // BoxConstraints on its inner Container.
      final keys = find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.constraints?.maxWidth == 68 &&
            w.constraints?.maxHeight == 68,
      );
      expect(keys, findsNWidgets(11));
      expect(tester.getSize(keys.first), const Size(68, 68));
      expect(ParadiseKeypad.keySize, 68);
      // The three columns spread across the padded content width
      // (430 max width, 30 dp padding each side): neighbouring
      // key centres are one column apart.
      final x5 = tester.getCenter(find.text('۵')).dx;
      final x6 = tester.getCenter(find.text('۶')).dx;
      expect(x6 - x5, closeTo((430 - 60) / 3, 1.0));
      // Fingerprint slot is bottom-left, backspace bottom-right:
      // the backspace sits right of 0 on the bottom row.
      final x0 = tester.getCenter(find.text('۰')).dx;
      final xBack = tester.getCenter(find.byIcon(Icons.backspace_outlined)).dx;
      expect(xBack, greaterThan(x0));
    });
  });

  group('auto-submit without a confirm button', () {
    testWidgets('there is no unlock button anywhere on the screen',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await pumpLocked(tester, store);
      expect(find.text('باز کردن'), findsNothing);
      expect(find.text('ذخیره رمز'), findsNothing);
    });

    testWidgets('tapping the full correct PIN on the keypad unlocks',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      var unlocked = false;
      await pumpLocked(
        tester,
        store,
        onUnlocked: () => unlocked = true,
      );
      await runIsolateInteraction(
        tester,
        () => tapKeypad(tester, '1234'),
        () => unlocked,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
      expect(unlocked, isTrue);
    });

    testWidgets('a wrong PIN typed on the keypad shows an error',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await pumpLocked(tester, store);
      // A wrong verify writes the failed attempt back, so the
      // record changing is the signal the isolate work landed.
      final before = store.record;
      await runIsolateInteraction(
        tester,
        () => tapKeypad(tester, '0000'),
        () => store.record != before,
      );
      expect(find.textContaining('رمز اشتباه است'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
      // The entry is cleared (no text field; the dots are empty),
      // so the next attempt starts clean.
      expect(find.byType(TextField), findsNothing);
      expect(find.bySemanticsLabel('رمز: ۰ رقم وارد شده است'), findsOneWidget);
    });

    testWidgets('a legacy record without a length still auto-submits',
        (tester) async {
      // A record written before the length field existed: strip
      // pinLength from the stored JSON.
      final store = _MemoryPinStore();
      final pin = auth(store);
      await runIsolateWork(tester, () => pin.setPin('1234', '1234'));
      store.record = store.record!.replaceAll(
        RegExp(r',"pinLength":\d+'),
        '',
      );
      expect(await pin.expectedPinLength, isNull);
      var unlocked = false;
      await pumpLocked(tester, store, onUnlocked: () => unlocked = true);
      await runIsolateInteraction(
        tester,
        () => tapKeypad(tester, '1234'),
        () => unlocked,
      );
      // The one-second pause fallback fires the submit.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('bank accounts page'), findsOneWidget);
      // And the successful unlock migrated the record.
      expect(await pin.expectedPinLength, 4);
    });
  });

  group('fingerprint unlock', () {
    testWidgets('the fingerprint button appears when biometrics exist',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await pumpLocked(
        tester,
        store,
        biometrics: _FakeBiometrics(available: true, result: false),
      );
      // The button itself is the entry: a soft circle in the
      // keypad, no repeated text label under it.
      expect(find.text('ورود با اثر انگشت'), findsNothing);
      expect(find.bySemanticsLabel('ورود با اثر انگشت'), findsOneWidget);
      expect(find.byIcon(Icons.fingerprint), findsOneWidget);
      // Bottom-left of the keypad: left of 0, same row.
      final fp = tester.getCenter(find.byIcon(Icons.fingerprint));
      final zero = tester.getCenter(find.text('۰'));
      expect(fp.dx, lessThan(zero.dx));
      expect(fp.dy, closeTo(zero.dy, 1.0));
    });

    testWidgets('no fingerprint button when biometrics are unavailable',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      await pumpLocked(
        tester,
        store,
        biometrics: _FakeBiometrics(available: false),
      );
      expect(find.text('ورود با اثر انگشت'), findsNothing);
      expect(find.bySemanticsLabel('ورود با اثر انگشت'), findsNothing);
      expect(find.byIcon(Icons.fingerprint), findsNothing);
    });

    testWidgets('a biometric success without a stored device key stays locked',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      final bio = _FakeBiometrics(available: true, result: true);
      await pumpLocked(tester, store, biometrics: bio);
      // The tap target is the soft fingerprint circle in the
      // keypad's bottom-left, so tap the icon itself.
      await tester.ensureVisible(find.byIcon(Icons.fingerprint));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.fingerprint));
      await tester.pumpAndSettle();
      expect(bio.authenticateCalls, 1);
      // No device sync key was ever stored (no PIN unlock yet),
      // so biometrics must not open the app or skip registration.
      expect(find.text('bank accounts page'), findsNothing);
      expect(
        find.text('برای فعال‌سازی اثر انگشت، اول یک بار با رمز وارد شوید.'),
        findsOneWidget,
      );
    });

    testWidgets('a biometric success unlocks once a device key is stored',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      final bio = _FakeBiometrics(available: true, result: true);
      var unlocked = false;
      // First unlock with the PIN, so the device key is stored.
      await pumpLocked(
        tester,
        store,
        biometrics: bio,
        lockTimeout: const Duration(seconds: 1),
        onUnlocked: () => unlocked = true,
      );
      await runIsolateInteraction(
        tester,
        () => tapKeypad(tester, '1234'),
        () => unlocked,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
      // The device key is stored fire-and-forget on a worker
      // isolate (P-09, D-033): wait in real time until it lands,
      // or the fingerprint check below reads "no key yet" and
      // stays locked.
      await runIsolateInteraction(
        tester,
        () async {},
        () async => await DeviceAuth().loadKeyHex() != null,
      );
      expect(await DeviceAuth().loadKeyHex(), isNotNull);
      // Re-lock by resuming after the timeout.
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      now = now.add(const Duration(seconds: 2));
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pumpAndSettle();
      expect(find.text('ورود به پارادایس'), findsOneWidget);
      // Now the fingerprint opens the app.
      // The tap target is the soft fingerprint circle in the
      // keypad's bottom-left, so tap the icon itself.
      await tester.ensureVisible(find.byIcon(Icons.fingerprint));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.fingerprint));
      await tester.pumpAndSettle();
      expect(find.text('bank accounts page'), findsOneWidget);
      expect(unlocked, isTrue);
    });

    testWidgets('a failed biometric leaves the PIN keypad usable',
        (tester) async {
      final store = _MemoryPinStore();
      await runIsolateWork(tester, () => auth(store).setPin('1234', '1234'));
      final bio = _FakeBiometrics(available: true, result: false);
      var unlocked = false;
      await pumpLocked(
        tester,
        store,
        biometrics: bio,
        onUnlocked: () => unlocked = true,
      );
      // The tap target is the soft fingerprint circle in the
      // keypad's bottom-left, so tap the icon itself.
      await tester.ensureVisible(find.byIcon(Icons.fingerprint));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.fingerprint));
      await tester.pumpAndSettle();
      expect(find.text('bank accounts page'), findsNothing);
      expect(
        find.text('اثر انگشت شناسایی نشد؛ رمز را وارد کنید.'),
        findsOneWidget,
      );
      // The PIN still unlocks afterwards.
      await runIsolateInteraction(
        tester,
        () => tapKeypad(tester, '1234'),
        () => unlocked,
      );
      expect(find.text('bank accounts page'), findsOneWidget);
    });
  });
}
