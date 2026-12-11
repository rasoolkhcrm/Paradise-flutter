// PIN authentication tests (R-014, D-022).
//
// The PIN is stored only as a salted PBKDF2-SHA256 hash, never in
// plaintext. Five wrong attempts in a row lock the PIN screen for
// 30 seconds, growing on repeated lockouts. PIN change requires
// the old PIN.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/auth/pin_auth.dart';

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

/// A store whose writes always fail, to prove a failed save is
/// reported instead of silently pretending the PIN was set.
class FailingPinStore implements PinStore {
  @override
  Future<String?> readRecord() async => null;

  @override
  Future<bool> writeRecord(String json) async => false;

  @override
  Future<bool> deleteRecord() async => false;
}

void main() {
  /// Fake clock the test moves forward by hand, so a 30-second
  /// lockout costs no real waiting.
  var now = DateTime(2026, 12, 10, 12, 0, 0);

  PinAuth auth(MemoryPinStore store) => PinAuth(
        store: store,
        iterations: 100,
        now: () => now,
      );

  setUp(() {
    now = DateTime(2026, 12, 10, 12, 0, 0);
  });

  group('PIN format', () {
    test('4 to 8 digits are valid, anything else is not', () {
      expect(isValidPinFormat('1234'), isTrue);
      expect(isValidPinFormat('12345678'), isTrue);
      expect(isValidPinFormat('123'), isFalse);
      expect(isValidPinFormat('123456789'), isFalse);
      expect(isValidPinFormat('12a4'), isFalse);
      expect(isValidPinFormat(''), isFalse);
    });

    test('Persian digits normalize to Latin digits', () {
      expect(normalizePinDigits('۱۲۳۴'), '1234');
      expect(normalizePinDigits('١٢٣٤'), '1234');
      expect(isValidPinFormat('۱۲۳۴'), isTrue);
    });
  });

  group('setup', () {
    test('setup stores the PIN and the correct PIN unlocks', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      expect(await pin.isSet, isFalse);
      expect(await pin.setPin('1234', '1234'), PinSetupResult.ok);
      expect(await pin.isSet, isTrue);
      final check = await pin.verify('1234');
      expect(check.result, PinVerifyResult.ok);
    });

    test('setup with mismatched confirmation stores nothing', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      expect(
        await pin.setPin('1234', '4321'),
        PinSetupResult.mismatch,
      );
      expect(await pin.isSet, isFalse);
      expect(store.record, isNull);
    });

    test('setup rejects a PIN that is too short or not digits', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      expect(await pin.setPin('123', '123'), PinSetupResult.invalidFormat);
      expect(await pin.setPin('12a4', '12a4'), PinSetupResult.invalidFormat);
      expect(await pin.isSet, isFalse);
    });

    test('setup refuses when a PIN is already set', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      expect(await pin.setPin('1234', '1234'), PinSetupResult.ok);
      expect(await pin.setPin('5678', '5678'), PinSetupResult.alreadySet);
      // The first PIN still unlocks; the second never replaced it.
      expect(
        (await pin.verify('1234')).result,
        PinVerifyResult.ok,
      );
      expect(
        (await pin.verify('5678')).result,
        PinVerifyResult.wrong,
      );
    });

    test('a failed save is reported, not hidden', () async {
      final pin = PinAuth(store: FailingPinStore(), iterations: 100);
      expect(
        await pin.setPin('1234', '1234'),
        PinSetupResult.storageFailed,
      );
      expect(await pin.isSet, isFalse);
    });

    test('the stored record holds a hash, never the PIN', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      expect(store.record, isNotNull);
      expect(store.record!.contains('1234'), isFalse);
      expect(store.record!.contains('saltHex'), isTrue);
      expect(store.record!.contains('hashHex'), isTrue);
    });

    test('two setups of the same PIN hash differently (fresh salt)', () async {
      final first = MemoryPinStore();
      final second = MemoryPinStore();
      await auth(first).setPin('1234', '1234');
      await auth(second).setPin('1234', '1234');
      expect(first.record, isNot(second.record));
    });
  });

  group('verify and lockout', () {
    test('a wrong PIN increments the failure count', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      var check = await pin.verify('0000');
      expect(check.result, PinVerifyResult.wrong);
      expect(check.remainingAttempts, 4);
      expect(await pin.failedAttempts, 1);
      check = await pin.verify('0000');
      expect(check.result, PinVerifyResult.wrong);
      expect(check.remainingAttempts, 3);
      expect(await pin.failedAttempts, 2);
    });

    test('5 wrong attempts lock the screen for 30 seconds', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      for (var i = 0; i < 4; i++) {
        final check = await pin.verify('0000');
        expect(check.result, PinVerifyResult.wrong);
      }
      final locked = await pin.verify('0000');
      expect(locked.result, PinVerifyResult.locked);
      expect(locked.retryAfterSeconds, 30);
      // Even the correct PIN does not unlock during the lockout.
      final during = await pin.verify('1234');
      expect(during.result, PinVerifyResult.locked);
      expect(during.retryAfterSeconds, lessThanOrEqualTo(30));
      expect(during.retryAfterSeconds, greaterThan(0));
      // After the lockout ends, the correct PIN works again.
      now = now.add(const Duration(seconds: 31));
      final after = await pin.verify('1234');
      expect(after.result, PinVerifyResult.ok);
    });

    test('a correct PIN clears the failure count', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      await pin.verify('0000');
      await pin.verify('0000');
      expect(await pin.failedAttempts, 2);
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
      expect(await pin.failedAttempts, 0);
    });

    test('a repeated lockout lasts twice as long', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      for (var i = 0; i < 5; i++) {
        await pin.verify('0000');
      }
      var locked = await pin.verify('0000');
      expect(locked.result, PinVerifyResult.locked);
      expect(locked.retryAfterSeconds, 30);
      // Wait out the first lockout, fail 5 more times.
      now = now.add(const Duration(seconds: 31));
      for (var i = 0; i < 4; i++) {
        final check = await pin.verify('0000');
        expect(check.result, PinVerifyResult.wrong);
      }
      locked = await pin.verify('0000');
      expect(locked.result, PinVerifyResult.locked);
      expect(locked.retryAfterSeconds, 60);
    });

    test('verify with no PIN set reports notSet', () async {
      final pin = auth(MemoryPinStore());
      final check = await pin.verify('1234');
      expect(check.result, PinVerifyResult.notSet);
    });

    test('a Persian-digit PIN unlocks', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      final check = await pin.verify('۱۲۳۴');
      expect(check.result, PinVerifyResult.ok);
    });
  });

  group('change PIN', () {
    test('change with the correct old PIN works', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      expect(
        await pin.changePin('1234', '5678', '5678'),
        PinChangeResult.ok,
      );
      expect((await pin.verify('5678')).result, PinVerifyResult.ok);
      expect((await pin.verify('1234')).result, PinVerifyResult.wrong);
    });

    test('change requires the old PIN', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      expect(
        await pin.changePin('0000', '5678', '5678'),
        PinChangeResult.wrongOldPin,
      );
      // The old PIN still unlocks; the change never happened.
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
      expect((await pin.verify('5678')).result, PinVerifyResult.wrong);
    });

    test('a wrong old PIN counts toward the lockout', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      for (var i = 0; i < 5; i++) {
        await pin.changePin('0000', '5678', '5678');
      }
      final locked = await pin.verify('1234');
      expect(locked.result, PinVerifyResult.locked);
    });

    test('change with mismatched new PIN keeps the old PIN', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      expect(
        await pin.changePin('1234', '5678', '8765'),
        PinChangeResult.mismatch,
      );
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
    });

    test('change rejects a bad new PIN format', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      expect(
        await pin.changePin('1234', '12', '12'),
        PinChangeResult.invalidFormat,
      );
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
    });

    test('change with no PIN set reports notSet', () async {
      final pin = auth(MemoryPinStore());
      expect(
        await pin.changePin('1234', '5678', '5678'),
        PinChangeResult.notSet,
      );
    });
  });

  group('iterations and monotonic lockout (R-314, P-09)', () {
    test('a new record stores the iteration count', () async {
      final store = MemoryPinStore();
      await auth(store).setPin('1234', '1234');
      final decoded = jsonDecode(store.record!) as Map<String, dynamic>;
      expect(decoded['iterations'], 100);
    });

    test('a successful verify re-hashes an old record to the target',
        () async {
      final store = MemoryPinStore();
      await auth(store).setPin('1234', '1234');
      // The same PIN, verified by an auth whose target is higher:
      // the record is re-hashed (fresh salt) at the new target.
      final upgraded = PinAuth(store: store, iterations: 200, now: () => now);
      expect((await upgraded.verify('1234')).result, PinVerifyResult.ok);
      final decoded = jsonDecode(store.record!) as Map<String, dynamic>;
      expect(decoded['iterations'], 200);
      // And the new hash still verifies, at the new target.
      expect(
        (await upgraded.verify('1234')).result,
        PinVerifyResult.ok,
      );
      // A wrong PIN does not re-hash: the iterations and the
      // hash are untouched (only the failure count moves).
      final store2 = MemoryPinStore();
      await auth(store2).setPin('1234', '1234');
      final before = jsonDecode(store2.record!) as Map<String, dynamic>;
      final other = PinAuth(store: store2, iterations: 200, now: () => now);
      expect((await other.verify('0000')).result, PinVerifyResult.wrong);
      final after = jsonDecode(store2.record!) as Map<String, dynamic>;
      expect(after['iterations'], before['iterations']);
      expect(after['hashHex'], before['hashHex']);
    });

    test('a legacy record without an iterations field verifies at 100k',
        () async {
      // A record written before R-314: hash computed with
      // 100,000 iterations, no iterations field stored.
      final salt = List<int>.generate(16, (i) => i);
      final hash = pbkdf2Sha256(
        password: utf8.encode('1234'),
        salt: salt,
        iterations: 100000,
        keyLength: 32,
      );
      final hex = hash
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final saltHex = salt
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final store = MemoryPinStore()
        ..record = jsonEncode({
          'version': 1,
          'saltHex': saltHex,
          'hashHex': hex,
          'failedAttempts': 0,
          'lockoutCount': 0,
          'pinLength': 4,
        });
      // Verified with the legacy count, then re-hashed to a
      // higher target on success (rehash only ever upgrades,
      // never downgrades).
      final pin = PinAuth(store: store, iterations: 101000, now: () => now);
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
      final decoded = jsonDecode(store.record!) as Map<String, dynamic>;
      expect(decoded['iterations'], 101000);
    });

    test('turning the clock back does not shorten a lockout', () async {
      final store = MemoryPinStore();
      final pin = auth(store);
      await pin.setPin('1234', '1234');
      for (var i = 0; i < 5; i++) {
        await pin.verify('0000');
      }
      expect((await pin.verify('1234')).result, PinVerifyResult.locked);
      expect(await pin.remainingLockoutSeconds(), 30);
      // The clock goes back an hour: the lockout must still
      // show its full remaining time, not open early.
      now = now.subtract(const Duration(hours: 1));
      expect((await pin.verify('1234')).result, PinVerifyResult.locked);
      expect(await pin.remainingLockoutSeconds(), 30);
      // And a wrong attempt during the moved-back lockout still
      // reports locked, never counting a fresh round.
      expect((await pin.verify('0000')).result, PinVerifyResult.locked);
      // Moving forward past the lockout (from the latest seen
      // time, not the moved-back clock) unlocks again.
      now = now.add(const Duration(hours: 1, seconds: 31));
      expect((await pin.verify('1234')).result, PinVerifyResult.ok);
    });
  });
}
