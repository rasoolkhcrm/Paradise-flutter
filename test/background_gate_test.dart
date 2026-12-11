// Background-processing gate tests (F-03).
//
// Background SMS work starts only after the owner unlocked with
// the PIN at least once (with the permission gate complete). The
// gate is a durable flag plus a readable PIN record: the flag
// alone never enables processing, and a missing or corrupt PIN
// record disables it even when the flag is set (which is what
// stops background work after a wipe or PIN removal).

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/background/background_sms.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// An SMS service that records whether the inbox was ever read.
/// Any call is proof background processing started.
class _RecordingSmsService extends SmsService {
  _RecordingSmsService() : super(forAndroidOverride: true);

  var readInboxCalls = 0;

  @override
  Future<bool> get isPermissionGranted async => true;

  @override
  Future<List<SmsRecord>> readInbox({
    int limit = 500,
    int? beforeDateMillis,
  }) async {
    readInboxCalls++;
    return [];
  }
}

/// An SMS service that explodes on any use: if the gate is off,
/// backgroundSmsMain must return before touching it at all.
class _ThrowingSmsService extends SmsService {
  _ThrowingSmsService() : super(forAndroidOverride: true);

  @override
  bool get supportsSms => throw StateError('SMS must not be touched');

  @override
  Future<bool> get isPermissionGranted async {
    throw StateError('SMS must not be touched');
  }
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// A PIN record in the same store the gate reads.
  Future<PinAuth> setPin() async {
    final pin = PinAuth(
      store: SharedPreferencesPinStore(prefs: prefs),
      iterations: 100,
    );
    await pin.setPin('1234', '1234');
    return pin;
  }

  group('BackgroundProcessingGate', () {
    test('disabled when the flag is absent', () async {
      expect(await BackgroundProcessingGate.isEnabled(prefs: prefs),
          isFalse);
    });

    test('disabled when the flag is set but no PIN is set', () async {
      await BackgroundProcessingGate.enable(prefs: prefs);
      expect(await BackgroundProcessingGate.isEnabled(prefs: prefs),
          isFalse);
    });

    test('enabled after a PIN is set and the flag is enabled',
        () async {
      final pin = await setPin();
      await BackgroundProcessingGate.enable(prefs: prefs);
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isTrue,
      );
    });

    test('disabled when the PIN record is corrupt, flag or not',
        () async {
      final pin = await setPin();
      await BackgroundProcessingGate.enable(prefs: prefs);
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isTrue,
      );
      // The record is damaged after the fact: the gate closes.
      await prefs.setString('pin_auth_v1', 'not json at all');
      expect(await pin.status, PinStatus.corrupt);
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isFalse,
      );
    });

    test('disabled after the PIN record is removed (wipe / reset)',
        () async {
      final pin = await setPin();
      await BackgroundProcessingGate.enable(prefs: prefs);
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isTrue,
      );
      // A wipe deletes the PIN record; the flag value itself
      // survives, but the gate must still close.
      await pin.clear();
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isFalse,
      );
    });

    test('disable clears the flag', () async {
      final pin = await setPin();
      await BackgroundProcessingGate.enable(prefs: prefs);
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isTrue,
      );
      await BackgroundProcessingGate.disable(prefs: prefs);
      expect(
        await BackgroundProcessingGate.isEnabled(
          prefs: prefs,
          auth: pin,
        ),
        isFalse,
      );
    });
  });

  group('backgroundSmsMain gate', () {
    test('does nothing when the gate is off, without touching SMS',
        () async {
      final changed = await backgroundSmsMain(
        smsService: _ThrowingSmsService(),
      );
      expect(changed, 0);
    });

    test('proceeds to the inbox once the gate is on', () async {
      await setPin();
      await BackgroundProcessingGate.enable(prefs: prefs);
      final sms = _RecordingSmsService();
      final changed = await backgroundSmsMain(smsService: sms);
      expect(changed, 0);
      // The inbox was actually read: processing proceeded.
      expect(sms.readInboxCalls, 1);
    });
  });
}
