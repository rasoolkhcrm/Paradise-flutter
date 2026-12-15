// Phase 2 server-side fixes (F-01, F-05, F-06, F-08, F-13; F-04's
// bootstrap code was removed later, R-334/D-106).
//
// Client-side proofs of the server contract: the v2 replay-proof
// signing, the open first registration, the resumable wipe, the
// paged pull, and the random-key migration. The server side of the
// protocol (HMAC verification, nonce claiming, lockout RPCs,
// paging RPC) is verified live against the deployed functions,
// not here. All tests use in-memory fakes and never touch the
// network or the real secure store.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/data_wipe.dart';
import 'package:paradise/sync/sync_pull.dart';

/// In-memory secure store: the real flutter_secure_storage has no
/// implementation under tests (the call would never answer).
class FakeSecureKeyStore implements SecureKeyStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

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

List<int> _hexToBytes(String hex) {
  final bytes = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return bytes;
}

Future<DeviceAuth> _auth() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return DeviceAuth(prefs: prefs, secureStore: FakeSecureKeyStore());
}

/// A legacy install: PIN-derived key already in SharedPreferences
/// (F-37: new devices never create one; migration tests seed it).
Future<DeviceAuth> _legacyAuth() async {
  final legacy = await deriveSyncKeyHex('1234');
  SharedPreferences.setMockInitialValues({syncKeyHexKey: legacy});
  final prefs = await SharedPreferences.getInstance();
  return DeviceAuth(prefs: prefs, secureStore: FakeSecureKeyStore());
}

Future<DataWipe> _wipe({
  required EdgeFunctionInvoker invoke,
  SharedPreferences? prefsOverride,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = prefsOverride ?? await SharedPreferences.getInstance();
  final store = MemoryPinStore();
  final auth = PinAuth(store: store, iterations: 100);
  await auth.setPin('1234', '1234');
  final dir = Directory.systemTemp.createTempSync('paradise-phase2-wipe');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  // One business key, so the tests can prove local data is (or
  // is not) deleted.
  await prefs.setString(DataWipe.businessDataKeys.first, '["x"]');
  return DataWipe(
    pinAuth: auth,
    invoke: invoke,
    isOnline: () async => true,
    registerDevice: (_) async => DeviceRegistration.registered,
    prefs: prefs,
    stopBackgroundService: () async {},
    clearKeyMaterial: () async {},
    dataDirectory: () async => dir,
  );
}

void main() {
  group('F-01 v2 signing', () {
    test('every call gets a fresh nonce', () async {
      final auth = await _auth();
      await auth.storeDerivedKey('1234');
      final first = await auth.signedCall({});
      final second = await auth.signedCall({});
      expect(
        first.headers['X-Sync-Nonce'],
        isNot(second.headers['X-Sync-Nonce']),
      );
      expect(
        first.headers['X-Sync-Proof'],
        isNot(second.headers['X-Sync-Proof']),
      );
    });

    test('the nonce is 32 lowercase hex chars', () async {
      final auth = await _auth();
      await auth.storeDerivedKey('1234');
      final signed = await auth.signedCall({});
      expect(
        signed.headers['X-Sync-Nonce'],
        matches(RegExp(r'^[0-9a-f]{32}$')),
      );
    });

    test('the proof is bound to the endpoint name', () async {
      final auth = await _auth();
      await auth.storeDerivedKey('1234');
      final pull = await auth.signedCall({}, functionName: 'sync-pull');
      final wipe = await auth.signedCall({}, functionName: 'wipe-data');
      expect(
        pull.headers['X-Sync-Proof'],
        isNot(wipe.headers['X-Sync-Proof']),
      );
      // Independent recomputation of the path-bound proof.
      final keyHex = (await auth.loadKeyHex())!;
      final ts = pull.headers['X-Sync-Timestamp']!;
      final nonce = pull.headers['X-Sync-Nonce']!;
      final bodyHash = sha256.convert(utf8.encode('{}')).toString();
      final expected = Hmac(sha256, _hexToBytes(keyHex))
          .convert(
            utf8.encode(
              'POST\n/functions/v1/sync-pull\n$ts\n$nonce\n$bodyHash',
            ),
          )
          .toString();
      expect(pull.headers['X-Sync-Proof'], expected);
    });

    test('a sync-pull proof differs from a wipe-data proof', () async {
      final auth = await _auth();
      await auth.storeDerivedKey('1234');
      // Same body, same moment shape: only the endpoint differs.
      final pull = await auth.signedCall({}, functionName: 'sync-pull');
      final wipe = await auth.signedCall({}, functionName: 'wipe-data');
      expect(pull.headers['X-Sync-Proof'], isNot(wipe.headers['X-Sync-Proof']));
    });

    test('the wipe confirmation is a separate signature', () async {
      final auth = await _auth();
      await auth.storeDerivedKey('1234');
      final signed = await auth.signedCall(
        {},
        functionName: 'wipe-data',
        includeWipeConfirm: true,
      );
      final confirm = signed.headers['X-Wipe-Confirm']!;
      final proof = signed.headers['X-Sync-Proof']!;
      expect(confirm, isNot(proof));
      // A sync-pull proof is not a wipe confirmation: recompute
      // the confirmation independently and compare.
      final keyHex = (await auth.loadKeyHex())!;
      final ts = signed.headers['X-Sync-Timestamp']!;
      final nonce = signed.headers['X-Sync-Nonce']!;
      final expected = Hmac(sha256, _hexToBytes(keyHex))
          .convert(utf8.encode('wipe-confirm\n$ts\n$nonce'))
          .toString();
      expect(confirm, expected);
    });

    test('unsigned when no key is stored', () async {
      final auth = await _auth();
      final signed = await auth.signedCall({});
      expect(signed.headers.containsKey('X-Sync-Proof'), isFalse);
      expect(signed.headers.containsKey('X-Sync-Nonce'), isFalse);
    });

    test('the device id is a stable UUID v4', () async {
      final auth = await _auth();
      final first = await auth.deviceId;
      final second = await auth.deviceId;
      expect(first, second);
      expect(
        first,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    });
  });

  group('D-106 open first registration', () {
    test('first-registration headers carry only the device id', () async {
      final auth = await _auth();
      await auth.storeDerivedKey('1234');
      // No previous key and no registration yet: the server needs
      // no proof for the first registration (D-106) — only the
      // device id, so it can name the new device_auth row.
      final headers = await auth.rotationHeaders();
      expect(headers['X-Sync-Device'], await auth.deviceId);
      expect(headers.containsKey('X-Sync-Proof'), isFalse);
      expect(headers.containsKey('X-Sync-Timestamp'), isFalse);
      expect(headers.containsKey('X-Bootstrap-Code'), isFalse);
    });

    test('markRegistered drops the previous key', () async {
      final auth = await _auth();
      final legacy = await auth.storeDerivedKey('1234');
      await auth.markRegistered(true);
      expect(await auth.isRegistered, isTrue);
      expect(await auth.loadPrevKeyHex(), isNull);
      expect(await auth.loadKeyHex(), legacy);
    });

    test('rotation headers for an old key bind the body hash', () async {
      final auth = await _auth();
      final legacy = await auth.storeDerivedKey('1234');
      const newKey =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final bodyJson = jsonEncode({'syncKeyHex': newKey});
      final headers = await auth.rotationHeadersForOldKey(
        legacy,
        bodyJson,
      );
      final ts = headers['X-Sync-Timestamp']!;
      final nonce = headers['X-Sync-Nonce']!;
      final bodyHash = sha256.convert(utf8.encode(bodyJson)).toString();
      final expected = Hmac(sha256, _hexToBytes(legacy))
          .convert(
            utf8.encode(
              'pin-register\nPOST\n/functions/v1/pin-register\n'
              '$ts\n$nonce\n$bodyHash',
            ),
          )
          .toString();
      expect(headers['X-Sync-Proof'], expected);
      expect(headers['X-Sync-Device'], await auth.deviceId);
    });
  });

  group('F-05 resumable wipe', () {
    test('a 500 with deleted counts is partial, local data kept', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final wipe = await _wipe(
        prefsOverride: prefs,
        invoke: (_, __) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 500',
            status: 500,
            body: {
              'deleted': {'transactions': 3, 'bank_accounts': 1},
              'operation_id': 'op-1',
              'resume_token': 'tok-1',
              'wipe_state': 'failed',
            },
          );
        },
      );
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.partial);
      expect(result.serverDeleted.transactions, 3);
      expect(result.serverDeleted.bankAccounts, 1);
      expect(result.operationId, 'op-1');
      expect(result.resumeToken, 'tok-1');
      expect(result.wipeState, 'failed');
      expect(result.serverStatus, 500);
      // Local data is NOT deleted on a partial wipe.
      expect(
        prefs.containsKey(DataWipe.businessDataKeys.first),
        isTrue,
      );
    });

    test(
        'a 500 with zero counts but an operation + token is partial '
        '(F-24: empty tables can still have a storage phase owed)', () async {
      final wipe = await _wipe(
        invoke: (_, __) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 500',
            status: 500,
            body: {
              'deleted': {'transactions': 0},
              'operation_id': 'op-1',
              'resume_token': 'tok-1',
              'wipe_state': 'failed',
            },
          );
        },
      );
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.partial);
      expect(result.serverStatus, 500);
      expect(result.operationId, 'op-1');
      expect(result.resumeToken, 'tok-1');
      // A partial wipe stays quiesced until resume (F-14).
      expect(DataEpoch.isQuiesced, isTrue);
      DataEpoch.resetForTest();
    });

    test('a 500 with zero counts and no token is serverFailed', () async {
      final wipe = await _wipe(
        invoke: (_, __) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 500',
            status: 500,
            body: {
              'deleted': {'transactions': 0},
              'wipe_state': 'failed',
            },
          );
        },
      );
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.serverFailed);
      expect(DataEpoch.isQuiesced, isFalse);
    });

    test('a 500 with no body is serverFailed', () async {
      final wipe = await _wipe(
        invoke: (_, __) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 500',
            status: 500,
          );
        },
      );
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.serverFailed);
    });

    test('resumeWipe completes and deletes local data', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var resumedBody = <String, dynamic>{};
      final wipe = await _wipe(
        prefsOverride: prefs,
        invoke: (_, body) async {
          resumedBody = body;
          return {
            'deleted': {'transactions': 3},
            'operation_id': 'op-1',
            'wipe_state': 'completed',
          };
        },
      );
      final result = await wipe.resumeWipe(
        operationId: 'op-1',
        resumeToken: 'tok-1',
      );
      expect(result.outcome, WipeOutcome.success);
      expect(result.serverDeleted.transactions, 3);
      expect(resumedBody['resume'], isTrue);
      expect(resumedBody['operation_id'], 'op-1');
      expect(resumedBody['resume_token'], 'tok-1');
      expect(
        prefs.containsKey(DataWipe.businessDataKeys.first),
        isFalse,
      );
    });

    test('resumeWipe with an invalid token is notRegistered', () async {
      final wipe = await _wipe(
        invoke: (_, __) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 401',
            status: 401,
          );
        },
      );
      final result = await wipe.resumeWipe(
        operationId: 'op-1',
        resumeToken: 'bad-token',
      );
      expect(result.outcome, WipeOutcome.notRegistered);
      expect(result.detail, 'resume-token-invalid');
    });

    test('resumeWipe can itself be partial again', () async {
      final wipe = await _wipe(
        invoke: (_, __) async {
          throw const EdgeFunctionException(
            'Edge Function wipe-data returned status 500',
            status: 500,
            body: {
              'deleted': {'transactions': 5},
              'operation_id': 'op-1',
              'resume_token': 'tok-2',
              'wipe_state': 'failed',
            },
          );
        },
      );
      final result = await wipe.resumeWipe(
        operationId: 'op-1',
        resumeToken: 'tok-1',
      );
      expect(result.outcome, WipeOutcome.partial);
      expect(result.resumeToken, 'tok-2');
      expect(result.serverDeleted.transactions, 5);
    });

    test('wipeAll success deletes local data after a completed response',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final wipe = await _wipe(
        prefsOverride: prefs,
        invoke: (_, __) async {
          return {
            'deleted': {'transactions': 2, 'bank_accounts': 1},
            'operation_id': 'op-1',
            'resume_token': 'tok-1',
            'wipe_state': 'completed',
          };
        },
      );
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.success);
      expect(result.serverDeleted.transactions, 2);
      expect(
        prefs.containsKey(DataWipe.businessDataKeys.first),
        isFalse,
      );
    });

    test('EdgeFunctionException carries the error body', () {
      const error = EdgeFunctionException(
        'Edge Function wipe-data returned status 500',
        status: 500,
        body: {
          'deleted': {'transactions': 2}
        },
      );
      expect(error.status, 500);
      expect(error.body!['deleted'], {'transactions': 2});
    });
  });

  group('F-06 cursor pagination', () {
    Future<Map<String, dynamic>> pager(
      String name,
      Map<String, dynamic> body,
    ) async {
      expect(name, 'sync-pull');
      final cursors = body['cursors'] as Map<String, dynamic>?;
      final txCursor = cursors?['transactions'] as Map<String, dynamic>?;
      if (txCursor == null) {
        return {
          'bank_accounts': {
            'rows': [
              {'id': 'ba-1', 'bank_name': 'Tejarat'},
            ],
            'has_more': false,
            'next_cursor': null,
          },
          'transactions': {
            'rows': [
              {'id': 't1', 'sms_hash': 'h1'},
              {'id': 't2', 'sms_hash': 'h2'},
            ],
            'has_more': true,
            'next_cursor': {'value': '2026-01-01T00:00:00Z', 'id': 't2'},
          },
          'properties': {'rows': [], 'has_more': false, 'next_cursor': null},
          'deals': {'rows': [], 'has_more': false, 'next_cursor': null},
          'obligations': {'rows': [], 'has_more': false, 'next_cursor': null},
          'personal_assets': {
            'rows': [],
            'has_more': false,
            'next_cursor': null
          },
          'journal_entries': {
            'rows': [],
            'has_more': false,
            'next_cursor': null
          },
          'phase5_trash': {'rows': [], 'has_more': false, 'next_cursor': null},
          'reminders': {'rows': [], 'has_more': false, 'next_cursor': null},
        };
      }
      // Second page: t2 repeated (a row that moved between
      // pages), then t3 with the SAME timestamp as t1/t2.
      return {
        'bank_accounts': {'rows': [], 'has_more': false, 'next_cursor': null},
        'transactions': {
          'rows': [
            {'id': 't2', 'sms_hash': 'h2'},
            {'id': 't3', 'sms_hash': 'h3'},
          ],
          'has_more': false,
          'next_cursor': null,
        },
        'properties': {'rows': [], 'has_more': false, 'next_cursor': null},
        'deals': {'rows': [], 'has_more': false, 'next_cursor': null},
        'obligations': {'rows': [], 'has_more': false, 'next_cursor': null},
        'personal_assets': {'rows': [], 'has_more': false, 'next_cursor': null},
        'journal_entries': {'rows': [], 'has_more': false, 'next_cursor': null},
        'phase5_trash': {'rows': [], 'has_more': false, 'next_cursor': null},
        'reminders': {'rows': [], 'has_more': false, 'next_cursor': null},
      };
    }

    test('fetchAllPages loops pages and dedupes by id', () async {
      final pull = SyncPullService(invoke: pager);
      final snapshot = await pull.fetchAllPages();
      final txIds =
          snapshot['transactions']!.map((row) => row['id'] as String).toList();
      expect(txIds, ['t1', 't2', 't3']);
      expect(snapshot['bank_accounts']!.length, 1);
    });

    test('fetchSnapshot sends the cursors through', () async {
      var seenBody = <String, dynamic>{};
      final pull = SyncPullService(
        invoke: (name, body) async {
          seenBody = body;
          return pager(name, body);
        },
      );
      await pull.fetchSnapshot(
        cursors: {
          'transactions': {'value': '2026-01-01T00:00:00Z', 'id': 't2'},
        },
      );
      expect(
        seenBody['cursors']['transactions']['id'],
        't2',
      );
    });

    test('fetchSnapshot with no cursors sends an empty body', () async {
      var seenBody = <String, dynamic>{'not': 'empty'};
      final pull = SyncPullService(
        invoke: (_, body) async {
          seenBody = body;
          return pager('sync-pull', body);
        },
      );
      await pull.fetchSnapshot();
      expect(seenBody, isEmpty);
    });

    test('pullOnce returns null when the fetch fails', () async {
      final pull = SyncPullService(
        invoke: (_, __) async {
          throw Exception('offline');
        },
      );
      expect(await pull.pullOnce(), isNull);
    });

    test('fetchAllPages throws after the page cap', () async {
      final pull = SyncPullService(
        invoke: (_, __) async {
          return {
            'bank_accounts': {
              'rows': [],
              'has_more': false,
              'next_cursor': null
            },
            'transactions': {
              'rows': [],
              'has_more': true,
              'next_cursor': {'value': '2026-01-01T00:00:00Z', 'id': 't1'},
            },
            'properties': {'rows': [], 'has_more': false, 'next_cursor': null},
            'deals': {'rows': [], 'has_more': false, 'next_cursor': null},
            'obligations': {'rows': [], 'has_more': false, 'next_cursor': null},
            'personal_assets': {
              'rows': [],
              'has_more': false,
              'next_cursor': null
            },
            'journal_entries': {
              'rows': [],
              'has_more': false,
              'next_cursor': null
            },
            'phase5_trash': {
              'rows': [],
              'has_more': false,
              'next_cursor': null
            },
          };
        },
      );
      expect(pull.fetchAllPages(), throwsStateError);
    });
  });

  group('F-08 random-key migration', () {
    test('beginKeyMigration stages a random pending key', () async {
      final auth = await _legacyAuth();
      final legacy = await auth.storeDerivedKey('1234');
      final pending = await auth.beginKeyMigration();
      expect(pending, isNotNull);
      expect(pending, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(pending, isNot(legacy));
      // Staging twice returns the SAME pending key.
      expect(await auth.beginKeyMigration(), pending);
      // The pending key is never used for signing yet.
      expect(await auth.loadKeyHex(), legacy);
      expect(await auth.loadPendingKeyHex(), pending);
    });

    test('needsKeyMigration is true before, false after', () async {
      final auth = await _legacyAuth();
      expect(await auth.needsKeyMigration, isTrue);
      await auth.storeDerivedKey('1234');
      expect(await auth.needsKeyMigration, isTrue);
      await auth.beginKeyMigration();
      await auth.completeKeyMigration();
      expect(await auth.needsKeyMigration, isFalse);
    });

    test('completeKeyMigration promotes and deletes the legacy key', () async {
      SharedPreferences.setMockInitialValues(
          {syncKeyHexKey: await deriveSyncKeyHex('1234')});
      final prefs = await SharedPreferences.getInstance();
      final auth = DeviceAuth(prefs: prefs, secureStore: FakeSecureKeyStore());
      final legacy = await auth.storeDerivedKey('1234');
      final pending = await auth.beginKeyMigration();
      expect(await auth.completeKeyMigration(), isTrue);
      expect(await auth.loadKeyHex(), pending);
      expect(prefs.getString(syncKeyHexKey), isNull);
      expect(prefs.getString(syncKeyHexPrevKey), isNull);
      expect(prefs.getBool(syncKeyMigratedKey), isTrue);
      // The legacy key is gone from SharedPreferences entirely.
      expect(pending, isNot(legacy));
    });

    test('completeKeyMigration is false with nothing staged', () async {
      final auth = await _legacyAuth();
      expect(await auth.completeKeyMigration(), isFalse);
    });

    test('offline rotation defers safely: the old key keeps signing', () async {
      final auth = await _legacyAuth();
      final legacy = await auth.storeDerivedKey('1234');
      // The migration stages a pending key, but the rotation
      // (network) fails, so completeKeyMigration is never
      // called: the legacy key still signs and the pending key
      // waits for the next attempt.
      final pending = await auth.beginKeyMigration();
      expect(pending, isNotNull);
      expect(await auth.loadKeyHex(), legacy);
      expect(await auth.loadPendingKeyHex(), pending);
      // A second attempt reuses the same pending key.
      expect(await auth.beginKeyMigration(), pending);
    });

    test('storeDerivedKey returns the active key once migrated', () async {
      SharedPreferences.setMockInitialValues(
          {syncKeyHexKey: await deriveSyncKeyHex('1234')});
      final prefs = await SharedPreferences.getInstance();
      final auth = DeviceAuth(prefs: prefs, secureStore: FakeSecureKeyStore());
      await auth.storeDerivedKey('1234');
      final pending = await auth.beginKeyMigration();
      await auth.completeKeyMigration();
      // A later unlock with the same (or any) PIN returns the
      // active random key and never writes a legacy key back.
      expect(await auth.storeDerivedKey('1234'), pending);
      expect(await auth.storeDerivedKey('9999'), pending);
      expect(prefs.getString(syncKeyHexKey), isNull);
    });

    test('clearAllKeyMaterial deletes everything but the device id', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FakeSecureKeyStore();
      final auth = DeviceAuth(prefs: prefs, secureStore: store);
      await auth.storeDerivedKey('1234');
      await auth.beginKeyMigration();
      final id = await auth.deviceId;
      await auth.clearAllKeyMaterial();
      expect(store.values, isEmpty);
      expect(prefs.getString(syncKeyHexKey), isNull);
      expect(prefs.getBool(syncKeyMigratedKey), isNull);
      expect(await auth.deviceId, id);
    });

    test('loadKeyHex never returns the pending key', () async {
      final auth = await _legacyAuth();
      final legacy = await auth.storeDerivedKey('1234');
      await auth.beginKeyMigration();
      expect(await auth.loadKeyHex(), legacy);
    });
  });

  group('F-13 config and shared-code parity', () {
    test('wipe-data imports the shared verifier, no inline copy', () {
      final source = File(
        'supabase/functions/wipe-data/index.ts',
      ).readAsStringSync();
      expect(
        source,
        contains('from "../_shared/device_auth.ts"'),
      );
      expect(source, isNot(contains('function verifyDeviceProof')));
      expect(source, isNot(contains('function verifyDeviceAuth')));
      expect(source, isNot(contains('const DEVICE_AUTH_ID')));
    });

    test('every verifier function imports the shared module', () {
      for (final slug in [
        'pin-register',
        'sync-ingest',
        'sync-pull',
        'photo-upload',
        'photo-url',
        'share-links',
        'wipe-data',
      ]) {
        final source = File(
          'supabase/functions/$slug/index.ts',
        ).readAsStringSync();
        expect(
          source,
          contains('from "../_shared/device_auth.ts"'),
          reason: '$slug must import the shared verifier',
        );
      }
    });

    test('config.toml pins verify_jwt for every function', () {
      final config = File('supabase/config.toml').readAsStringSync();
      for (final slug in [
        'pin-register',
        'public-share',
        'sync-ingest',
        'share-links',
        'wipe-data',
        'photo-upload',
        'sync-pull',
        'photo-url',
      ]) {
        expect(config, contains('[functions.$slug]'),
            reason: '$slug must be listed in config.toml');
      }
      // public-share is the one deliberate exception (D-031).
      final shareSection = config.split('[functions.public-share]')[1];
      final shareBlock = shareSection.split('[functions.')[0];
      expect(shareBlock, contains('verify_jwt = false'));
      for (final slug in [
        'pin-register',
        'sync-ingest',
        'share-links',
        'wipe-data',
        'photo-upload',
        'sync-pull',
        'photo-url',
      ]) {
        final section = config.split('[functions.$slug]')[1];
        final block = section.split('[functions.')[0];
        expect(block, contains('verify_jwt = true'),
            reason: '$slug must require JWT');
      }
    });

    test('the migration creates the Phase 2 tables and RPCs', () {
      final sql = File(
        'supabase/migrations/20261211000002_phase2_server_security.sql',
      ).readAsStringSync();
      for (final table in [
        'device_nonces',
        'bootstrap_codes',
        'wipe_operations',
        'proof_failures',
      ]) {
        expect(sql, contains('create table if not exists public.$table'));
      }
      for (final rpc in [
        'record_proof_failure',
        'reset_proof_failures',
        'wipe_all_tables',
        'sync_pull_page',
      ]) {
        expect(sql, contains('function public.$rpc'));
        expect(sql, contains('revoke all on function public.$rpc'));
        expect(sql, contains('to service_role'));
      }
    });

    test('the bootstrap_codes table is dropped (D-106)', () {
      final sql = File(
        'supabase/migrations/20261212000001_drop_bootstrap_codes.sql',
      ).readAsStringSync();
      expect(
        sql,
        contains('drop table if exists public.bootstrap_codes cascade'),
      );
      // The registration gate is gone from the function too.
      final pinRegister = File(
        'supabase/functions/pin-register/index.ts',
      ).readAsStringSync();
      expect(pinRegister, isNot(contains('bootstrap_codes')));
      expect(pinRegister, isNot(contains('X-Bootstrap-Code')));
      // And from the app.
      final deviceAuth = File(
        'lib/supabase/device_auth.dart',
      ).readAsStringSync();
      expect(deviceAuth, isNot(contains('bootstrapCode')));
      expect(
        File('lib/supabase/bootstrap_code_dialog.dart').existsSync(),
        isFalse,
        reason: 'the bootstrap-code dialog was removed (R-334)',
      );
    });

    test('the grants follow-up revokes anon/authenticated and sets definer',
        () {
      final sql = File(
        'supabase/migrations/20261211000003_rpc_grants_definer.sql',
      ).readAsStringSync();
      for (final rpc in [
        'record_proof_failure(text, text)',
        'reset_proof_failures(text, text)',
        'wipe_all_tables()',
        'sync_pull_page(text, timestamptz, uuid, integer)',
      ]) {
        expect(
          sql,
          contains(
            'revoke all on function public.$rpc\n  from anon, authenticated, public',
          ),
        );
        expect(sql, contains('alter function public.$rpc\n  security definer'));
        expect(sql, contains('grant execute on function public.$rpc'));
      }
    });
  });
}
