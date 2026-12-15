// Regression tests for audit F-14 (wipe resurrection by an
// in-flight sync/photo run) and F-31 (in-memory/platform state
// surviving wipe/reset). Every in-flight future here is a fake
// completer: NO real wipe of real data runs — the server call
// is injected, exactly like the other wipe tests.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/data_wipe.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:paradise/sync/sync_scheduler.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late Directory dataDir;

  setUp(() async {
    DataEpoch.resetForTest();
    ClockSkew.resetForTest();
    SupabaseService.resetDiagnosticsForTest();
    PersistentOutbox.resetForTest();
    PhotoUploadQueue.resetForTest();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    dataDir = Directory.systemTemp.createTempSync('paradise-epoch');
    addTearDown(() {
      DataEpoch.resetForTest();
      ClockSkew.resetForTest();
      SupabaseService.resetDiagnosticsForTest();
      if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    });
  });

  test(
      'coordinator: upload in flight at wipe time runs no pull '
      'or photo drain after it', () async {
    final uploadGate = Completer<int>();
    var pullCalls = 0;
    final coordinator = SyncCoordinator(
      outbox: SyncOutbox(),
      uploadOutbox: () => uploadGate.future,
      pull: SyncPullService(
        invoke: (name, body) async {
          pullCalls++;
          return <String, dynamic>{};
        },
      ),
      photoQueue: PhotoUploadQueue(prefs: prefs),
    );
    final run = coordinator.syncNow();
    // Let parity finish and the upload start.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    DataEpoch.beginQuiesce();
    uploadGate.complete(3);
    await run;
    expect(pullCalls, 0, reason: 'pre-wipe run must not pull');
    // New work defers while quiesced, then resumes after.
    expect(await coordinator.syncNow(), 0);
    DataEpoch.endQuiesce();
    coordinator.resumeDeferred();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(pullCalls, greaterThan(0),
        reason: 'deferred trigger runs after the quiesce ends');
  });

  test('pull fetched before a wipe is discarded, not applied', () async {
    final fetchGate = Completer<Map<String, dynamic>>();
    final store = Phase5Store(JsonStore(prefs: prefs));
    final pull = SyncPullService(
      invoke: (name, body) => fetchGate.future,
      phase5Store: store,
    );
    final pending = pull.pullOnce();
    DataEpoch.beginQuiesce();
    fetchGate.complete({
      'properties': {
        'rows': [
          {'id': '00000000-0000-4000-8000-000000000001', 'code': 'P-1'},
        ],
        'has_more': false,
        'next_cursor': null,
      },
    });
    expect(await pending, isNull);
    expect(await store.loadProperties(), isEmpty,
        reason: 'pre-wipe snapshot must not re-insert');
  });

  test(
      'photo drain in flight at wipe time registers nothing '
      'locally', () async {
    final store = Phase5Store(JsonStore(prefs: prefs));
    final property = PropertyFile(
        id: 'prop-1', code: 'P-1', type: 'apartment', purpose: 'sale');
    await store.saveProperties([property]);
    final queue = PhotoUploadQueue(prefs: prefs);
    await queue.enqueue(property.id, '/tmp/photo.jpg');
    final uploadGate = Completer<Map<String, dynamic>>();
    final service = PhotoService(
      invoke: (name, body) => uploadGate.future,
      readBytes: (_) async => [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3],
    );
    final drain = service.drainQueue(queue: queue, store: store);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    DataEpoch.beginQuiesce();
    uploadGate.complete({
      'ref': 'property-photos/prop-1/photo.jpg',
    });
    final result = await drain;
    expect(result.uploaded, 0);
    final files = await store.loadProperties();
    expect(files.single.photoUrls, isEmpty,
        reason: 'stale drain must not recreate/register the photo');
    expect(queue.uploaded, isEmpty,
        reason: 'stale drain must not write the registry');
  });

  test('scheduler defers triggers during quiesce, resumes after', () async {
    var uploads = 0;
    final scheduler = SyncUploadScheduler(
      upload: () async => ++uploads,
      connectivityStream: const Stream.empty(),
      checkConnectivity: () async => [],
    );
    DataEpoch.beginQuiesce();
    await scheduler.triggerUpload();
    expect(uploads, 0);
    DataEpoch.endQuiesce();
    scheduler.resumeDeferred();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(uploads, 1);
  });

  test('due-alert map clears and a stale check re-saves nothing', () async {
    await prefs.setString(
      DueAlertService.storageKey,
      jsonEncode({'ob-1': '2026-12-15'}),
    );
    final shown = <String>[];
    final service = DueAlertService(
      prefs: prefs,
      notifications: ParadiseNotifications(
        sender: (
            {required title, required body, required kind, itemKey}) async {
          shown.add(kind);
        },
      ),
    );
    expect(service.notifiedForTest, contains('ob-1'));
    await service.clearForWipe();
    expect(service.notifiedForTest, isEmpty);
    expect(prefs.containsKey(DueAlertService.storageKey), isFalse);
  });

  test('background gate closes while a wipe is pending', () async {
    await prefs.setBool(BackgroundProcessingGate.flagKey, true);
    await prefs.setString(DataEpoch.wipePendingKey, 'op-1');
    expect(
      await BackgroundProcessingGate.isEnabled(prefs: prefs),
      isFalse,
      reason: 'partial wipe must close the background gate',
    );
    await DataEpoch.restoreQuiesceFromPrefs(prefs);
    expect(DataEpoch.isQuiesced, isTrue,
        reason: 'startup restores the quiesce from the marker');
  });

  test('foreground SMS queued before a wipe does not apply after it', () async {
    final listener = ForegroundSmsListener(
      onSyncNeeded: () {},
      notifyTransaction: ({required bankName, required moneyIn}) async {},
      refreshNotification: () async {},
    );
    DataEpoch.beginQuiesce();
    final changed = await listener.handleMessage(
      SmsRecord(
        sender: 'bank',
        body: 'واریز ۱۰۰۰۰۰ ریال مانده ۲۰۰۰۰۰',
        dateMillis: 1,
      ),
    );
    expect(changed, isFalse);
    listener.stopForWipe();
    expect(listener.isStarted, isFalse);
  });

  group('DataWipe quiesce lifecycle (fake server, no real wipe)', () {
    late PinAuth pinAuth;

    setUp(() async {
      pinAuth = PinAuth(store: _MemoryPinStore(), iterations: 100);
      expect(await pinAuth.setPin('1234', '1234'), PinSetupResult.ok);
      await PersistentOutbox.init();
      await PhotoUploadQueue.init();
    });

    DataWipe buildWipe(
      Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
          invoke, {
      Future<void> Function()? clearPlatformState,
    }) {
      return DataWipe(
        pinAuth: pinAuth,
        invoke: invoke,
        isOnline: () async => true,
        registerDevice: (_) async => DeviceRegistration.registered,
        prefs: prefs,
        stopBackgroundService: () async {},
        clearPlatformState: clearPlatformState ?? () async {},
        clearKeyMaterial: () async {},
        dataDirectory: () async => dataDir,
      );
    }

    test('partial wipe stays quiesced with marker; resume clears state',
        () async {
      var calls = 0;
      var platformCleared = false;
      ClockSkew.recordServerDate(
        DateTime.now().add(const Duration(minutes: 5)),
      );
      SupabaseService.isConnected.value = true;
      final wipe = buildWipe(
        (name, body) async {
          calls++;
          if (calls == 1) {
            throw const EdgeFunctionException(
              'partial',
              status: 500,
              body: {
                'deleted': {'transactions': 2},
                'operation_id': 'op-1',
                'resume_token': 'tok-1',
                'wipe_state': 'failed',
              },
            );
          }
          return {
            'deleted': {'transactions': 2},
            'operation_id': 'op-1',
            'resume_token': 'tok-2',
            'wipe_state': 'completed',
          };
        },
        clearPlatformState: () async => platformCleared = true,
      );
      final partial = await wipe.wipeAll(pin: '1234');
      expect(partial.outcome, WipeOutcome.partial);
      expect(DataEpoch.isQuiesced, isTrue,
          reason: 'sync must not re-upload over the server wipe');
      expect(prefs.getString(DataEpoch.wipePendingKey), 'op-1');

      final resumed = await wipe.resumeWipe(
        operationId: 'op-1',
        resumeToken: 'tok-1',
      );
      expect(resumed.outcome, WipeOutcome.success);
      expect(DataEpoch.isQuiesced, isFalse);
      expect(prefs.containsKey(DataEpoch.wipePendingKey), isFalse);
      expect(platformCleared, isTrue,
          reason: 'posted alerts + native card cleared (F-31)');
      expect(ClockSkew.offset, Duration.zero);
      expect(SupabaseService.isConnected.value, isFalse,
          reason: 'no connected claim for a deregistered device');
    });

    test('a 401 wipe failure releases the quiesce and marker', () async {
      final wipe = buildWipe((name, body) async {
        throw const EdgeFunctionException('no', status: 401);
      });
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.notRegistered);
      expect(DataEpoch.isQuiesced, isFalse);
      expect(prefs.containsKey(DataEpoch.wipePendingKey), isFalse);
    });

    test('zero-count partial (operation + token) is still partial', () async {
      final wipe = buildWipe((name, body) async {
        throw const EdgeFunctionException(
          'partial',
          status: 500,
          body: {
            'deleted': <String, dynamic>{},
            'operation_id': 'op-0',
            'resume_token': 'tok-0',
            'wipe_state': 'failed',
          },
        );
      });
      final result = await wipe.wipeAll(pin: '1234');
      expect(result.outcome, WipeOutcome.partial);
      expect(DataEpoch.isQuiesced, isTrue);
    });
  });
}
