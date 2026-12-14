// Regression tests for the audit Batch 1 wipe fixes:
//
// 1. Wipe resurrection: the full wipe deleted the persisted
//    sync/photo queues but left the IN-MEMORY queues alive, so
//    after re-registration the stale entries re-uploaded the
//    wiped records. The wipe must empty both shared queues in
//    place (and discard any queued-but-unwritten snapshot).
// 2. Property photos were written under the documents directory
//    but deleted under the support directory, so a wipe (and the
//    corrupt-PIN reset) left the actual photo files behind. One
//    canonical folder now, with the legacy folder covered.
// 12. Partial local wipe (F-06): the background flag / PIN marker
//    must be cleared with the data they gate, and a PIN record
//    that cannot be deleted must yield an honest localPartial
//    outcome, never a clean success.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/storage/paradise_paths.dart';
import 'package:paradise/sync/data_wipe.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_outbox.dart';

class _MemoryPinStore implements PinStore {
  String? record;

  /// When true, deleteRecord reports failure and keeps the
  /// record (the secure-storage failure mode of F-06).
  bool failDelete = false;

  @override
  Future<String?> readRecord() async => record;

  @override
  Future<bool> writeRecord(String json) async {
    record = json;
    return true;
  }

  @override
  Future<bool> deleteRecord() async {
    if (failDelete) {
      return false;
    }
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
    'deleted': {'bank_accounts': 1, 'transactions': 1},
    'operation_id': 'op-1',
    'resume_token': 'tok-1',
    'wipe_state': 'completed',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dataDir;
  late Directory legacyPhotosDir;
  late _MemoryPinStore pinStore;
  late PinAuth pinAuth;
  late SharedPreferences prefs;

  setUp(() async {
    PersistentOutbox.resetForTest();
    PhotoUploadQueue.resetForTest();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    // The shared queues exactly as main() wires them.
    await PersistentOutbox.init();
    await PhotoUploadQueue.init();

    dataDir = Directory.systemTemp.createTempSync('paradise-wipe-a');
    final canonicalPhotos = Directory(
      '${dataDir.path}/$paradisePhotosFolderName',
    );
    canonicalPhotos.createSync(recursive: true);
    File('${canonicalPhotos.path}/new.jpg').writeAsStringSync('new');

    final legacyBase = Directory.systemTemp.createTempSync(
      'paradise-wipe-legacy',
    );
    legacyPhotosDir = Directory('${legacyBase.path}/$paradisePhotosFolderName');
    legacyPhotosDir.createSync(recursive: true);
    File('${legacyPhotosDir.path}/old.jpg').writeAsStringSync('old');
    addTearDown(() {
      for (final dir in [dataDir, legacyBase]) {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      }
      PersistentOutbox.resetForTest();
      PhotoUploadQueue.resetForTest();
    });

    pinStore = _MemoryPinStore();
    pinAuth = PinAuth(store: pinStore, iterations: 100);
    expect(await pinAuth.setPin(_pin, _pin), PinSetupResult.ok);

    // Gate + sync state a real unlocked install carries.
    await prefs.setBool(BackgroundProcessingGate.flagKey, true);
    await prefs.setBool(pinSetMarkerKey, true);
    await prefs.setInt(SyncCoordinator.parityWatermarkKey, 123);
    await prefs.setInt(SyncCoordinator.bankIdentifierWatermarkKey, 123);
  });

  DataWipe buildWipe() {
    return DataWipe(
      pinAuth: pinAuth,
      invoke: _serverSuccess,
      isOnline: () async => true,
      registerDevice: (_) async => DeviceRegistration.registered,
      prefs: prefs,
      stopBackgroundService: () async {},
      clearKeyMaterial: () async {},
      dataDirectory: () async => dataDir,
      legacyPhotosDirectory: () async => legacyPhotosDir,
    );
  }

  Future<void> enqueueStaleWork() async {
    await PersistentOutbox.instance.enqueue(
      const OutboxEntry(
        id: 'sync-stale',
        entity: 'transaction',
        entityId: 'doc-stale',
        payloadJson: '{"amount":1}',
        createdAtMillis: 1,
      ),
    );
    await PhotoUploadQueue.instance.enqueue('prop-stale', '/tmp/old.jpg');
    await PhotoUploadQueue.instance.recordUploaded(
      PhotoUploadQueue.instance.pending.single,
      'property-photos/prop-stale/old.jpg',
    );
    expect(PersistentOutbox.instance.pendingCount, 1);
    expect(PhotoUploadQueue.instance.pendingCount, 1);
    expect(PhotoUploadQueue.instance.uploaded, hasLength(1));
    expect(prefs.containsKey(PersistentOutbox.storageKey), isTrue);
    expect(prefs.containsKey(PhotoUploadQueue.storageKey), isTrue);
  }

  test('wipe empties the in-memory queues: nothing can re-upload', () async {
    await enqueueStaleWork();

    final result = await buildWipe().wipeAll(pin: _pin);

    expect(result.outcome, WipeOutcome.success);
    // The shared instances themselves are empty (not just the
    // persisted copies): an uploader/drain reading them after
    // re-registration finds nothing to resurrect.
    expect(PersistentOutbox.instance.pendingCount, 0);
    expect(PersistentOutbox.instance.entries, isEmpty);
    expect(PersistentOutbox.instance.next, isNull);
    expect(PhotoUploadQueue.instance.pendingCount, 0);
    expect(PhotoUploadQueue.instance.pending, isEmpty);
    expect(PhotoUploadQueue.instance.uploaded, isEmpty);
    expect(prefs.containsKey(PersistentOutbox.storageKey), isFalse);
    expect(prefs.containsKey(PhotoUploadQueue.storageKey), isFalse);

    // The fresh setup can queue new work again on the same
    // instances (the wipe cleared them, it did not break them).
    await PersistentOutbox.instance.enqueue(
      const OutboxEntry(
        id: 'sync-fresh',
        entity: 'transaction',
        entityId: 'doc-fresh',
        payloadJson: '{}',
        createdAtMillis: 2,
      ),
    );
    expect(PersistentOutbox.instance.pendingCount, 1);
  });

  test(
      'a snapshot still in flight at wipe time cannot rewrite '
      'the queue key', () async {
    // Enqueue without awaiting the durable write, then wipe at
    // once: the wipe must wait the write out and remove the key
    // after it lands.
    final write = PersistentOutbox.instance.enqueue(
      const OutboxEntry(
        id: 'sync-inflight',
        entity: 'transaction',
        entityId: 'doc-inflight',
        payloadJson: '{}',
        createdAtMillis: 1,
      ),
    );
    final result = await buildWipe().wipeAll(pin: _pin);
    await write;

    expect(result.outcome, WipeOutcome.success);
    expect(PersistentOutbox.instance.pendingCount, 0);
    expect(prefs.containsKey(PersistentOutbox.storageKey), isFalse);
  });

  test('SerialPrefsWriter.discardQueued drops the queued snapshot', () async {
    final writer = SerialPrefsWriter(prefs: prefs, key: 'writer_key');
    final first = writer.save('first');
    final second = writer.save('second');
    writer.discardQueued();
    await first;
    await second;
    await writer.flush();
    expect(prefs.getString('writer_key'), 'first');
  });

  test('wipe deletes photos from canonical AND legacy folders', () async {
    final counts = await buildWipe().countLocalData();
    expect(counts.photoFiles, 2, reason: 'both folders are counted');

    final result = await buildWipe().wipeAll(pin: _pin);

    expect(result.outcome, WipeOutcome.success);
    expect(
      Directory('${dataDir.path}/$paradisePhotosFolderName').existsSync(),
      isFalse,
    );
    expect(legacyPhotosDir.existsSync(), isFalse);
  });

  test('wipe clears flag, marker and watermarks with the data', () async {
    expect(
      DataWipe.businessDataKeys,
      containsAll([
        BackgroundProcessingGate.flagKey,
        pinSetMarkerKey,
        pinRecordKey,
        SyncCoordinator.parityWatermarkKey,
        SyncCoordinator.bankIdentifierWatermarkKey,
      ]),
    );

    final result = await buildWipe().wipeAll(pin: _pin);

    expect(result.outcome, WipeOutcome.success);
    expect(prefs.containsKey(BackgroundProcessingGate.flagKey), isFalse);
    expect(prefs.containsKey(pinSetMarkerKey), isFalse);
    expect(prefs.containsKey(SyncCoordinator.parityWatermarkKey), isFalse);
    expect(
      prefs.containsKey(SyncCoordinator.bankIdentifierWatermarkKey),
      isFalse,
    );
    expect(
      await BackgroundProcessingGate.isEnabled(prefs: prefs, auth: pinAuth),
      isFalse,
    );
  });

  test(
      'PIN record delete failure is an honest localPartial, '
      'with the gate still closed', () async {
    await enqueueStaleWork();
    pinStore.failDelete = true;

    final result = await buildWipe().wipeAll(pin: _pin);

    expect(result.outcome, WipeOutcome.localPartial);
    expect(result.succeeded, isFalse);
    expect(result.detail, 'local-wipe-incomplete');
    expect(result.serverDeleted.bankAccounts, 1);
    // The record survived (that is the failure), but everything
    // else still went: data, queues, photos, flag and marker —
    // so background processing can never re-enable over the
    // half-deleted state.
    expect(pinStore.record, isNotNull);
    expect(PersistentOutbox.instance.pendingCount, 0);
    expect(PhotoUploadQueue.instance.pendingCount, 0);
    expect(prefs.containsKey(BackgroundProcessingGate.flagKey), isFalse);
    expect(prefs.containsKey(pinSetMarkerKey), isFalse);
    expect(legacyPhotosDir.existsSync(), isFalse);
    expect(
      await BackgroundProcessingGate.isEnabled(prefs: prefs, auth: pinAuth),
      isFalse,
    );
  });

  test(
      'photo directory helpers: canonical is support, legacy is '
      'documents', () async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'getApplicationSupportDirectory' => '/support',
        'getApplicationDocumentsDirectory' => '/documents',
        _ => null,
      };
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    expect(
      (await paradisePhotosDirectory()).path,
      '/support/$paradisePhotosFolderName',
    );
    expect(
      (await paradiseLegacyPhotosDirectory()).path,
      '/documents/$paradisePhotosFolderName',
    );
    expect((await paradiseAllPhotoDirectories()).map((d) => d.path), [
      '/support/$paradisePhotosFolderName',
      '/documents/$paradisePhotosFolderName',
    ]);
  });
}
