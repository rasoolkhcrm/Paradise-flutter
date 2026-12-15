// Audit batch 8 tests (F-27/F-30/F-32/F-33/F-34/F-35):
// photo metadata stripping, removal tombstones, terminal
// drain, signed-URL expiry, trash/reminder deletion, pull
// snapshot validity, scheduler timers, live connection,
// rates freshness, notification honesty.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/storage/photo_migration.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/photo_metadata.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/permissions/permission_gate.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'permission_channel_mock.dart';

List<int> _segment(int marker, List<int> payload) {
  final length = payload.length + 2;
  return [0xff, marker, length >> 8, length & 0xff, ...payload];
}

List<int> _jpegWithExif() => [
      0xff,
      0xd8,
      ..._segment(0xe1, 'Exif\x00\x00GPS-SECRET'.codeUnits),
      ..._segment(0xc0, [8, 0, 3, 0, 2, 1, 1, 0x11, 0]),
      ..._segment(0xda, [1, 1, 0, 0, 63, 0]),
      0x12,
      0xff,
      0x00,
      0x34,
      0xff,
      0xd9,
    ];

PropertyFile _property(
    {List<String> paths = const [], List<String> urls = const []}) {
  return PropertyFile(
    id: 'prop-1',
    code: '123456',
    type: 'land',
    purpose: 'sale',
    title: 'Test',
    photoPaths: paths,
    photoUrls: urls,
    createdAtMillis: 1,
    updatedAtMillis: 2,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F-27 client metadata stripping', () {
    test('JPEG EXIF/GPS is stripped, pixels untouched', () {
      final stripped = stripPhotoMetadata(_jpegWithExif());
      final text = latin1.decode(stripped);
      expect(text.contains('GPS'), isFalse);
      expect(text.contains('Exif'), isFalse);
      expect(stripped.last, 0xd9);
    });

    test('upload sends stripped bytes', () async {
      String? sentBase64;
      final service = PhotoService(
        invoke: (name, body) async {
          sentBase64 = body['content_base64'] as String;
          return {'ref': 'property-photos/x/y.jpg'};
        },
        readBytes: (_) async => _jpegWithExif(),
      );
      await service.uploadPhoto(propertyId: 'prop-1', localPath: '/p/a.jpg');
      final sent = latin1.decode(base64Decode(sentBase64!));
      expect(sent.contains('GPS'), isFalse);
    });
  });

  group('F-30 photo queue', () {
    late SharedPreferences prefs;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
    });

    test('removed photo tombstones and never re-registers', () async {
      final queue = PhotoUploadQueue(prefs: prefs);
      final file = _property(paths: ['/p/a.jpg']);
      await queue.enqueueForProperty(file);
      final pending = queue.pending.single;
      const ref = 'property-photos/uuid/file.jpg';
      await queue.recordUploaded(pending, ref);
      final removed = await queue.markPhotoRemoved(
        propertyId: file.id,
        localPath: '/p/a.jpg',
      );
      expect(removed, ref);
      expect(queue.pendingCount, 0);
      expect(queue.isRemovedRef(ref), isTrue);
      // Edit re-queue must not resurrect it.
      await queue.enqueueForProperty(file);
      expect(queue.pendingCount, 0);
      // Tombstone is durable.
      final reloaded = PhotoUploadQueue(prefs: prefs);
      expect(reloaded.isRemovedRef(ref), isTrue);
    });

    test('drain of a deleted property is terminal + orphan cleanup', () async {
      final queue = PhotoUploadQueue(prefs: prefs);
      final file = _property(paths: ['/p/a.jpg']);
      await queue.enqueueForProperty(file);
      const ref = 'property-photos/uuid/file.jpg';
      await queue.recordUploaded(queue.pending.single, ref);
      final deleted = <String>[];
      final service = PhotoService(
        invoke: (name, body) async {
          if (name == 'photo-delete') deleted.add(body['ref'] as String);
          return {'deleted': true};
        },
      );
      // Property deleted since queueing: gone + trash row.
      final store = Phase5Store(MemoryLedgerBackend());
      await store.moveToTrash('property', file.id, file.toJson(), '');
      final result = await service.drainQueue(queue: queue, store: store);
      expect(result.dropped, 1);
      expect(result.failed, 0);
      expect(queue.pendingCount, 0);
      expect(deleted, contains(ref));
    });

    test('signed URL cache expires', () async {
      var now = DateTime(2026, 12, 15, 10);
      var calls = 0;
      final service = PhotoService(
        invoke: (name, body) async => {'url': 'https://x/${++calls}'},
        now: () => now,
      );
      expect(await service.signedUrl('r'), 'https://x/1');
      expect(await service.signedUrl('r'), 'https://x/1');
      now = now.add(const Duration(minutes: 51));
      expect(await service.signedUrl('r'), 'https://x/2');
    });

    test('migration repoints queue, registry and trash', () async {
      final dir = await Directory.systemTemp.createTemp('paradise_mig');
      addTearDown(() => dir.delete(recursive: true));
      final legacy = Directory('${dir.path}/legacy')..createSync();
      final canonical = Directory('${dir.path}/canonical')..createSync();
      final legacyFile = File('${legacy.path}/a.jpg')
        ..writeAsBytesSync(_jpegWithExif());
      final backend = MemoryLedgerBackend();
      final store = Phase5Store(backend);
      final file = _property(paths: [legacyFile.path]);
      await store.saveProperties([file]);
      await store.moveToTrash('property', file.id, file.toJson(), '');
      final queue = PhotoUploadQueue(prefs: prefs);
      await queue.enqueueForProperty(file);
      await queue.recordUploaded(
        queue.pending.single,
        'property-photos/uuid/file.jpg',
      );

      final result = await migrateLegacyPhotos(
        canonical: canonical,
        legacy: legacy,
        store: store,
        queue: queue,
      );
      expect(result.moved, 1);
      final canonicalPath = '${canonical.path}/a.jpg';
      expect(queue.pending.single.localPath, canonicalPath);
      expect(queue.uploaded.single.localPath, canonicalPath);
      final trash = await store.loadTrash();
      expect(trash.single.data['photoPaths'], [canonicalPath]);
      expect((await store.loadProperties()).single.photoPaths, [canonicalPath]);
    });
  });

  group('F-30 trash and reminders', () {
    test('trash payload carries no local photo paths', () {
      final record = TrashRecord(
        id: 'trash-1',
        kind: 'property',
        entityId: 'prop-1',
        data: {
          'photoPaths': ['/data/user/0/photos/a.jpg'],
          'photoUrls': ['property-photos/u/f.jpg'],
        },
        deletedAtMillis: 1,
      );
      final payload = trashRecordPayload(record)['payload'] as Map;
      final data = payload['data'] as Map;
      expect(data.containsKey('photoPaths'), isFalse);
      expect(data['photoUrls'], ['property-photos/u/f.jpg']);
      // Local record untouched.
      expect(record.data['photoPaths'], isNotEmpty);
    });

    test('reminder deletes to trash and restores', () async {
      final enqueued = <String>[];
      final store = Phase5Store(
        MemoryLedgerBackend(),
        onSyncEnqueue: (e) => enqueued.add(e.entity),
      );
      final reminder = Reminder(
        id: 'rem-1',
        title: 'Call',
        dueDateMillis: 1000,
        createdAtMillis: 1,
      );
      await store.upsertReminder(reminder);
      expect(await store.deleteReminder(reminder, ''), isTrue);
      expect(await store.loadReminders(), isEmpty);
      final trash = await store.loadTrash();
      expect(trash.single.kind, 'reminder');
      expect(enqueued, containsAll(['trash_record', 'delete']));
      expect(await store.restoreTrash(trash.single.id), isTrue);
      expect((await store.loadReminders()).single.id, 'rem-1');
    });

    test('delete atomicity: trash first, rollback on remove failure', () async {
      // A backend that fails the properties save once.
      final backend = _FailOnceBackend(Phase5Store.propertiesKey);
      final store = Phase5Store(backend);
      final file = _property();
      await store.saveProperties([file]);
      backend.armed = true;
      expect(await store.deleteProperty(file, ''), isFalse);
      // Record still there, no orphan trash row.
      expect((await store.loadProperties()).single.id, file.id);
      expect(await store.loadTrash(), isEmpty);
    });

    test('malformed pull snapshot keeps local trash', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final file = _property();
      await store.saveProperties([file]);
      await store.deleteProperty(file, '');
      expect(await store.loadTrash(), hasLength(1));
      final pull = SyncPullService(phase5Store: store);
      // Snapshot with NO phase5_trash key at all.
      await pull.applySnapshot({'properties': []});
      expect(await store.loadTrash(), hasLength(1));
      // Snapshot with a malformed trash row.
      await pull.applySnapshot({
        'phase5_trash': [
          {'id': '', 'kind': ''},
        ],
      });
      expect(await store.loadTrash(), hasLength(1));
    });

    test('journal trash does not delete a newer journal entry', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final entry = JournalEntry(
        id: 'journal-1',
        dateMillis: 1000,
        description: 'x',
        kind: 'manual',
        lines: const [],
        createdAtMillis: 1000,
        updatedAtMillis: 5000,
      );
      await store.saveJournal([entry]);
      final pull = SyncPullService(phase5Store: store);
      await pull.applySnapshot({
        'phase5_trash': [
          {
            'id': syncUuidForLocalId('trash-9'),
            'kind': 'journal',
            'entity_id': 'journal-1',
            'data': entry.toJson(),
            'deleted_at':
                DateTime.fromMillisecondsSinceEpoch(2000).toIso8601String(),
            'reason': '',
          },
        ],
      });
      expect(await store.loadJournal(), hasLength(1));
    });
  });

  group('F-32 scheduler timers', () {
    test('periodic tick syncs while idle; stop cancels', () async {
      var uploads = 0;
      final connectivity = StreamController<List<ConnectivityResult>>();
      addTearDown(connectivity.close);
      final scheduler = SyncUploadScheduler(
        upload: () async => ++uploads,
        connectivityStream: connectivity.stream,
        checkConnectivity: () async => [ConnectivityResult.wifi],
        periodicInterval: const Duration(milliseconds: 30),
      );
      await scheduler.start();
      await Future<void>.delayed(const Duration(milliseconds: 110));
      final duringRun = uploads;
      expect(duringRun, greaterThanOrEqualTo(3));
      await scheduler.stop();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(uploads, duringRun);
    });

    test('pending work retries with backoff while online', () async {
      var uploads = 0;
      var pending = true;
      final connectivity = StreamController<List<ConnectivityResult>>();
      addTearDown(connectivity.close);
      final scheduler = SyncUploadScheduler(
        upload: () async {
          uploads++;
          if (uploads >= 3) pending = false;
          return 0;
        },
        connectivityStream: connectivity.stream,
        checkConnectivity: () async => [ConnectivityResult.wifi],
        pendingWork: () => pending,
        periodicInterval: Duration.zero,
        retryBaseDelay: const Duration(milliseconds: 20),
      );
      await scheduler.start();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await scheduler.stop();
      expect(uploads, greaterThanOrEqualTo(3));
    });

    test('quarantine expiry wakes the scheduler', () async {
      var uploads = 0;
      final connectivity = StreamController<List<ConnectivityResult>>();
      addTearDown(connectivity.close);
      final scheduler = SyncUploadScheduler(
        upload: () async => ++uploads,
        connectivityStream: connectivity.stream,
        checkConnectivity: () async => [ConnectivityResult.none],
        periodicInterval: Duration.zero,
        nextQuarantineExpiry: () =>
            DateTime.now().add(const Duration(milliseconds: 40)),
      );
      await scheduler.start();
      // Offline: the wake must not upload. Flip online first
      // through a local change path instead: use connectivity.
      connectivity.add([ConnectivityResult.wifi]);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await scheduler.stop();
      expect(uploads, greaterThanOrEqualTo(2));
    });
  });

  group('F-34 connected latch and rates', () {
    test('isConnected returns to false on a network drop', () {
      SupabaseService.resetDiagnosticsForTest();
      SupabaseService.noteServerReachable();
      expect(SupabaseService.isConnected.value, isTrue);
      SupabaseService.noteServerUnreachable();
      expect(SupabaseService.isConnected.value, isFalse);
    });

    test('zero/negative feed prices are rejected', () {
      final quotes = parseTgjuFeed(
        {
          'current': {
            'price_dollar_rl': {'p': '0', 'ts': ''},
            'geram18': {'p': '-5', 'ts': ''},
          },
        },
        ['price_dollar_rl', 'geram18'],
      );
      expect(quotes, isEmpty);
    });

    test('live means quoted recently, via quotedAt', () {
      final now = DateTime(2026, 12, 15, 12).millisecondsSinceEpoch;
      TgjuPrices at(String ts, int fetched) => TgjuPrices(
            quotes: {
              dollarRateKey: TgjuQuote(
                rateKey: dollarRateKey,
                priceRial: 1000,
                quotedAt: ts,
              ),
            },
            fetchedAtMillis: fetched,
          );
      // Fetched now but quoted 3 hours ago: not live.
      expect(
        isLiveQuote(at('2026-12-15 09:00:00', now), dollarRateKey, now),
        isFalse,
      );
      expect(
        isLiveQuote(at('2026-12-15 11:30:00', now), dollarRateKey, now),
        isTrue,
      );
    });

    test('daily history window anchors at today', () async {
      final now = DateTime(2026, 12, 15).millisecondsSinceEpoch;
      Map<String, dynamic> feed(String day) => {
            'data': [
              ['1', '1', '1', '1000', '0', '0', day, day],
            ],
          };
      final fresh = await fetchTgjuDailyHistory(
        fetchFeed: (_) async => feed('2026-12-14'),
        nowMillis: now,
      );
      expect(fresh, isNotEmpty);
      final stale = await fetchTgjuDailyHistory(
        fetchFeed: (_) async => feed('2026-09-01'),
        nowMillis: now,
      );
      expect(stale, isEmpty);
    });

    test('refresher: ratesFresh needs a recent fetch; runs serialise',
        () async {
      final updates = <bool>[];
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        loadObligations: () async => [],
        loadRatesHistory: () async => [],
        update: (content) async {
          updates.add(content.body.contains('آخرین نرخ'));
        },
      );
      final old = TgjuPrices(
        quotes: {
          dollarRateKey: TgjuQuote(rateKey: dollarRateKey, priceRial: 1000),
        },
        fetchedAtMillis: DateTime.now().millisecondsSinceEpoch - 86400000,
      );
      // Caller claims fresh; the fetch time says otherwise.
      await refresher.refresh(
        newTransactionCount: 0,
        rates: old,
        ratesFresh: true,
      );
      expect(updates.single, isTrue);
    });
  });

  group('F-33 permission gate revocation', () {
    testWidgets('revocation stops background work', (tester) async {
      SharedPreferences.setMockInitialValues({
        autoStartConfirmedKey: true,
      });
      installPermissionMock();
      addTearDown(clearPermissionMock);
      PermissionGate.grantedState.value = null;
      final sms = _MutableSms();
      var revoked = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: PermissionGate(
            smsService: sms,
            onRevoked: () async => revoked++,
            child: const Text('inside'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('inside'), findsOneWidget);
      expect(PermissionGate.grantedState.value, isTrue);
      // Revoke SMS, then resume: gate re-checks and stops work.
      sms.granted = false;
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pumpAndSettle();
      expect(find.text('inside'), findsNothing);
      expect(PermissionGate.grantedState.value, isFalse);
      expect(revoked, 1);
      PermissionGate.grantedState.value = null;
    });
  });

  group('F-35 notifications', () {
    test('due body has no user title; per-item keys; fa digits', () async {
      final sent = <({String body, String kind, String? itemKey})>[];
      final notifications = ParadiseNotifications(
        sender: (
            {required title, required body, required kind, itemKey}) async {
          sent.add((body: body, kind: kind, itemKey: itemKey));
        },
      );
      final service = DueAlertService(notifications: notifications);
      final now = DateTime(2026, 12, 15).millisecondsSinceEpoch;
      Obligation due(String id) => Obligation(
            id: id,
            title: 'Pay 5000000 to 09120000000',
            kind: 'cheque',
            amountRial: 5000000,
            dueDateMillis: now + 86400000,
            createdAtMillis: 1,
            updatedAtMillis: 1,
          );
      expect(
        await service.checkAndNotify([due('a'), due('b')], nowMillis: now),
        2,
      );
      expect(sent, hasLength(2));
      expect(sent.map((s) => s.itemKey).toSet(), {'a', 'b'});
      for (final s in sent) {
        expect(s.body.contains('5000000'), isFalse);
        expect(s.body.contains('0912'), isFalse);
        expect(s.body, contains('چک'));
      }
      // Sync count in Persian digits.
      await notifications.showSyncProblem(failedCount: 3);
      expect(sent.last.body, contains('۳'));
      expect(sent.last.body.contains('3'), isFalse);
    });

    test('warm tap with no handler is buffered, not lost', () {
      BackgroundService.resetLaunchTargetForTest();
      BackgroundService.simulateWarmLaunchTargetForTest('obligations');
      expect(
        BackgroundService.bufferedLaunchTargetForTest,
        'obligations',
      );
      String? delivered;
      BackgroundService.onLaunchTarget = (t) => delivered = t;
      expect(delivered, 'obligations');
      expect(BackgroundService.bufferedLaunchTargetForTest, isNull);
      BackgroundService.resetLaunchTargetForTest();
    });

    test('due scheduler checks without the dashboard', () async {
      var checks = 0;
      final scheduler = DueAlertScheduler(
        service: DueAlertService(
          notifications: ParadiseNotifications(
            sender: (
                {required title, required body, required kind, itemKey}) async {
              checks++;
            },
          ),
        ),
        loadObligations: () async => [
          Obligation(
            id: 'x',
            title: 't',
            kind: 'cheque',
            amountRial: 1,
            dueDateMillis: DateTime.now().millisecondsSinceEpoch,
            createdAtMillis: 1,
            updatedAtMillis: 1,
          ),
        ],
        interval: const Duration(hours: 1),
      );
      scheduler.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      scheduler.stop();
      expect(checks, 1);
      expect(scheduler.isRunning, isFalse);
    });
  });
}

class _MutableSms extends SmsService {
  _MutableSms() : super(forAndroidOverride: true);
  bool granted = true;
  @override
  Future<bool> get isPermissionGranted async => granted;
}

/// Backend that fails saves of one key while armed.
class _FailOnceBackend extends MemoryLedgerBackend {
  _FailOnceBackend(this.failKey);

  final String failKey;
  bool armed = false;

  @override
  Future<bool> saveList(String key, List<Map<String, dynamic>> rows) {
    if (armed && key == failKey) return Future.value(false);
    return super.saveList(key, rows);
  }
}
