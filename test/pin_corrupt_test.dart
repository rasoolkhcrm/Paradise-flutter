// PIN corrupt-record tests (F-02).
//
// A stored PIN record that cannot be read — bad JSON, bad
// structure, unknown version, or a storage read error — is
// CORRUPT, never absent. Only "absent" may show the new-PIN setup
// form; a corrupt record stays fail-closed behind the recovery
// screen (retry, or an explicit reset that wipes local data
// first), and the app content never opens.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_lock.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'memory_secure_store.dart';

/// In-memory [PinStore] so the logic tests never touch the device.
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

/// A store whose reads always throw, to prove a storage read error
/// is corrupt (fail closed), not absent (setup form).
class ThrowingPinStore implements PinStore {
  @override
  Future<String?> readRecord() async {
    throw Exception('storage read failed');
  }

  @override
  Future<bool> writeRecord(String json) async => false;

  @override
  Future<bool> deleteRecord() async => false;
}

void main() {
  PinAuth auth(PinStore store) => PinAuth(store: store, iterations: 100);

  setUp(() {
    // Corrupt-PIN reset also clears secure device key material
    // (audit Low batch 11); mock the secure-storage channel.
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

  group('PinStatus', () {
    test('absent when no record is stored', () async {
      final pin = auth(MemoryPinStore());
      expect(await pin.status, PinStatus.absent);
      expect(await pin.isSet, isFalse);
    });

    test('valid for a record written by setPin', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      expect(await pin.status, PinStatus.valid);
      expect(await pin.isSet, isTrue);
    });

    test('valid for a legacy record without a version field', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      final decoded = jsonDecode(store.record!) as Map<String, dynamic>;
      decoded.remove('version');
      store.record = jsonEncode(decoded);
      expect(await pin.status, PinStatus.valid);
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
    });

    test('corrupt for unreadable JSON', () async {
      final store = MemoryPinStore()..record = 'not json at all';
      final pin = auth(store);
      expect(await pin.status, PinStatus.corrupt);
      expect(await pin.isSet, isFalse);
    });

    test('corrupt for unexpected structure', () async {
      // A JSON array, not an object.
      final arrayStore = MemoryPinStore()..record = '[]';
      expect(await auth(arrayStore).status, PinStatus.corrupt);
      // An object without the hash.
      final noHash = MemoryPinStore()..record = '{"version":1,"saltHex":"00"}';
      expect(await auth(noHash).status, PinStatus.corrupt);
      // A non-string salt.
      final badSalt = MemoryPinStore()
        ..record = '{"version":1,"saltHex":42,"hashHex":"00"}';
      expect(await auth(badSalt).status, PinStatus.corrupt);
    });

    test('corrupt for an unknown record version', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      final decoded = jsonDecode(store.record!) as Map<String, dynamic>;
      decoded['version'] = 99;
      store.record = jsonEncode(decoded);
      expect(await pin.status, PinStatus.corrupt);
      expect(await pin.isSet, isFalse);
    });

    test('corrupt when the storage read throws', () async {
      final pin = auth(ThrowingPinStore());
      expect(await pin.status, PinStatus.corrupt);
      expect(await pin.isSet, isFalse);
    });

    test('setPin refuses to overwrite a corrupt record', () async {
      final store = MemoryPinStore()..record = 'not json at all';
      final pin = auth(store);
      expect(
        await pin.setPin('5678', '5678'),
        PinSetupResult.alreadySet,
      );
      // The corrupt record is untouched: no fresh setup overwrote it.
      expect(store.record, 'not json at all');
      expect(await pin.status, PinStatus.corrupt);
    });

    test('verify on a corrupt record never unlocks', () async {
      final store = MemoryPinStore()..record = 'not json at all';
      final pin = auth(store);
      expect(
        (await pin.verify('1234')).result,
        PinVerifyResult.notSet,
      );
      expect(await pin.status, PinStatus.corrupt);
    });
  });

  group('PinLock corrupt screen', () {
    /// The app behind the lock: visible only after an unlock.
    const unlockedChild = Text('bank accounts page');

    testWidgets(
        'a corrupt record shows the recovery screen, never the setup form or the app',
        (tester) async {
      final store = MemoryPinStore()..record = 'not json at all';
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('خطا در خواندن رمز عبور'), findsOneWidget);
      expect(find.text('تعیین رمز عبور'), findsNothing);
      expect(find.text('ورود به پارادایس'), findsNothing);
      expect(find.text('bank accounts page'), findsNothing);
      expect(
        find.text('بازنشانی رمز و پاک‌کردن داده‌های محلی'),
        findsOneWidget,
      );
    });

    testWidgets(
        'retry keeps the recovery screen when the record is still corrupt',
        (tester) async {
      final store = MemoryPinStore()..record = 'not json at all';
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: auth(store),
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('تلاش دوباره برای خواندن'));
      await tester.pumpAndSettle();
      expect(find.text('خطا در خواندن رمز عبور'), findsOneWidget);
      expect(find.text('bank accounts page'), findsNothing);
    });

    testWidgets(
        'reset asks twice, wipes the record and shows the fresh setup screen',
        (tester) async {
      // The production store: the record lives in secure
      // storage (R-313), so the reset must delete it there —
      // a prefs.clear() alone would leave the old PIN in
      // place and the setup screen would refuse to open.
      final secure = MemorySecureKeyStore();
      secure.values['pin_auth_v1'] = 'not json at all';
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(secure.values['pin_auth_v1'], 'not json at all');
      await tester.pumpWidget(
        MaterialApp(
          home: PinLock(
            auth: PinAuth(
              store: SecurePinStore(secure: secure, prefs: prefs),
              iterations: 100,
            ),
            child: unlockedChild,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('خطا در خواندن رمز عبور'), findsOneWidget);

      // Cancel first: the dialog closes, the app stays locked.
      await tester.tap(
        find.text('بازنشانی رمز و پاک‌کردن داده‌های محلی'),
      );
      await tester.pumpAndSettle();
      expect(find.text('بازنشانی رمز عبور؟'), findsOneWidget);
      await tester.tap(find.text('انصراف'));
      await tester.pumpAndSettle();
      expect(find.text('خطا در خواندن رمز عبور'), findsOneWidget);
      expect(secure.values['pin_auth_v1'], isNotNull);

      // Confirm: the record is wiped and the code-word screen
      // shows (R-369: the reset destroyed the device identity,
      // so registration with the code word comes before setup).
      await tester.tap(
        find.text('بازنشانی رمز و پاک‌کردن داده‌های محلی'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('پاک‌کردن داده‌ها و بازنشانی'));
      await tester.pumpAndSettle();
      expect(secure.values['pin_auth_v1'], isNull);
      expect(find.text('ثبت این دستگاه'), findsOneWidget);
      expect(find.text('تعیین رمز عبور'), findsNothing);
      expect(find.text('bank accounts page'), findsNothing);
    });
  });
}
