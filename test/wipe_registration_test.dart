// Wipe device-registration tests (R-267).
//
// The owner's v1.3.1 wipe failed with a generic server error.
// The live cause: device_auth had 0 rows — his device was never
// registered, so the wipe-data HMAC proof failed with 401. The
// wipe now registers the device FIRST, with the PIN-derived key,
// and never attempts the wipe with a proof known to fail; a
// registration failure and a 401 from the server are reported as
// "not registered", and any other server status keeps its status
// number — never a generic retry message.
//
// These tests use in-memory fakes (a memory PIN store, mock
// SharedPreferences, a fake Edge Function invoker and a fake
// registration step) and never touch the network.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/data_wipe.dart';

/// In-memory [PinStore] so the tests never touch the device.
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

const _pin = '1234';

Future<Map<String, dynamic>> _serverSuccess(
  String name,
  Map<String, dynamic> body,
) async {
  return {
    'deleted': {'bank_accounts': 1, 'transactions': 2},
    // The new wipe-data contract (F-05).
    'operation_id': 'op-1',
    'resume_token': 'tok-1',
    'wipe_state': 'completed',
  };
}

/// Builds a wipe with one seeded business key, a recording call
/// order list, and injectable registration / invoker / online
/// steps. Returns the wipe, the prefs, the temp data directory,
/// and the ordered call log ('register' and/or 'invoke').
Future<
    ({
      DataWipe wipe,
      SharedPreferences prefs,
      Directory dataDir,
      List<String> calls,
    })> _buildWipe({
  Future<DeviceRegistration> Function(String pin)? registerDevice,
  EdgeFunctionInvoker? invoke,
  Future<bool> Function()? isOnline,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    LedgerStore.accountsKey: '[{"id":"acc1"}]',
  });
  final prefs = await SharedPreferences.getInstance();
  final dataDir = Directory.systemTemp.createTempSync('paradise-wipe-reg');
  final calls = <String>[];
  final store = MemoryPinStore();
  final auth = PinAuth(store: store, iterations: 100);
  await auth.setPin(_pin, _pin);
  final wipe = DataWipe(
    pinAuth: auth,
    invoke: (name, body) async {
      calls.add('invoke');
      return (invoke ?? _serverSuccess)(name, body);
    },
    isOnline: isOnline ?? () async => true,
    registerDevice: (pin) async {
      calls.add('register');
      return (registerDevice ?? (_) async => DeviceRegistration.registered)(
        pin,
      );
    },
    prefs: prefs,
    stopBackgroundService: () async {},
    // Secure storage has no test implementation, and
    // clearAllKeyMaterial now reports delete failures honestly
    // (R-357) instead of swallowing them — inject the seam.
    clearKeyMaterial: () async {},
    dataDirectory: () async => dataDir,
  );
  return (wipe: wipe, prefs: prefs, dataDir: dataDir, calls: calls);
}

void main() {
  group('DataWipe device registration (R-267)', () {
    test('registration failure aborts as not-registered, wipe never called',
        () async {
      final built = await _buildWipe(
        registerDevice: (_) async => DeviceRegistration.failed,
      );
      addTearDown(() {
        if (built.dataDir.existsSync()) {
          built.dataDir.deleteSync(recursive: true);
        }
      });

      final result = await built.wipe.wipeAll(pin: _pin);

      expect(result.outcome, WipeOutcome.notRegistered);
      expect(result.detail, 'device-not-registered');
      expect(result.succeeded, isFalse);
      expect(built.calls, ['register']);
      expect(
        built.prefs.containsKey(LedgerStore.accountsKey),
        isTrue,
        reason: 'a failed registration must delete nothing',
      );
    });

    test('registration offline aborts as offline, wipe never called', () async {
      final built = await _buildWipe(
        registerDevice: (_) async => DeviceRegistration.offline,
      );
      addTearDown(() {
        if (built.dataDir.existsSync()) {
          built.dataDir.deleteSync(recursive: true);
        }
      });

      final result = await built.wipe.wipeAll(pin: _pin);

      expect(result.outcome, WipeOutcome.offline);
      expect(built.calls, ['register']);
      expect(
        built.prefs.containsKey(LedgerStore.accountsKey),
        isTrue,
      );
    });

    test('offline device never attempts registration', () async {
      var registerCalled = false;
      final built = await _buildWipe(
        isOnline: () async => false,
        registerDevice: (_) async {
          registerCalled = true;
          return DeviceRegistration.registered;
        },
      );
      addTearDown(() {
        if (built.dataDir.existsSync()) {
          built.dataDir.deleteSync(recursive: true);
        }
      });

      final result = await built.wipe.wipeAll(pin: _pin);

      expect(result.outcome, WipeOutcome.offline);
      expect(registerCalled, isFalse);
      expect(built.calls, isEmpty);
    });

    test('success registers BEFORE the wipe call, then deletes locally',
        () async {
      final built = await _buildWipe();
      addTearDown(() {
        if (built.dataDir.existsSync()) {
          built.dataDir.deleteSync(recursive: true);
        }
      });

      final result = await built.wipe.wipeAll(pin: _pin);

      expect(result.succeeded, isTrue);
      expect(built.calls, ['register', 'invoke']);
      expect(
        built.prefs.containsKey(LedgerStore.accountsKey),
        isFalse,
      );
    });

    test('a 401 from wipe-data is reported as not-registered', () async {
      final built = await _buildWipe(
        invoke: (name, body) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 401',
            status: 401,
          );
        },
      );
      addTearDown(() {
        if (built.dataDir.existsSync()) {
          built.dataDir.deleteSync(recursive: true);
        }
      });

      final result = await built.wipe.wipeAll(pin: _pin);

      expect(result.outcome, WipeOutcome.notRegistered);
      expect(result.detail, 'device-not-registered');
      expect(
        built.prefs.containsKey(LedgerStore.accountsKey),
        isTrue,
        reason: 'a rejected server wipe must delete nothing',
      );
    });

    test('a 500 from wipe-data keeps its status number', () async {
      final built = await _buildWipe(
        invoke: (name, body) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 500',
            status: 500,
          );
        },
      );
      addTearDown(() {
        if (built.dataDir.existsSync()) {
          built.dataDir.deleteSync(recursive: true);
        }
      });

      final result = await built.wipe.wipeAll(pin: _pin);

      expect(result.outcome, WipeOutcome.serverFailed);
      expect(result.serverStatus, 500);
      expect(
        built.prefs.containsKey(LedgerStore.accountsKey),
        isTrue,
      );
    });
  });
}
