// R-340 regression tests: the property-photo pipeline and the
// deal form's missing-file handling (five-audit review findings,
// verified against main 22254a79).
//
// (a) A photo queued before the first sync pull must still
//     register its storage reference after the pull rewrites the
//     file's local id to the server uuid.
// (b) Editing a file must not re-upload photos that already
//     uploaded; adding one photo queues exactly one upload.
// (c) A deal whose property file is missing must fail visibly,
//     never silently attach to the first file.
//
// Everything is mocked (in-memory store, fake Edge Function
// invoker): no test touches the live Supabase project.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:shared_preferences/shared_preferences.dart';

PropertyFile _file({
  String id = 'prop-1',
  List<String> photoPaths = const [],
  List<String> photoUrls = const [],
  int updatedAtMillis = 1000,
}) {
  return PropertyFile(
    id: id,
    code: '123456',
    type: 'apartment',
    purpose: 'sale',
    title: 'Test flat',
    photoPaths: photoPaths,
    photoUrls: photoUrls,
    createdAtMillis: 500,
    updatedAtMillis: updatedAtMillis,
  );
}

/// A fake photo service: counts uploads and returns a distinct
/// storage reference per file name, like the real function.
({PhotoService service, int Function() uploads}) _fakePhotoService() {
  var uploads = 0;
  final service = PhotoService(
    invoke: (name, body) async {
      uploads++;
      expect(name, 'photo-upload');
      return {
        'ref': 'property-photos/${body['property_id']}/${body['filename']}',
      };
    },
    readBytes: (_) async => [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3],
  );
  return (service: service, uploads: () => uploads);
}

void main() {
  group('R-340 (a) queued photo survives the pull id rewrite', () {
    test(
        'the reference registers on the file after its id becomes '
        'the server uuid', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final queue = PhotoUploadQueue();
      final fake = _fakePhotoService();

      // The file is created locally and a photo queued offline,
      // before any sync.
      await store.upsertProperty(
        _file(photoPaths: const ['/photos/a.jpg']),
      );
      await queue.enqueueForProperty(
        _file(photoPaths: const ['/photos/a.jpg']),
      );
      expect(queue.pendingCount, 1);
      expect(queue.pending.single.propertyId, syncUuidForLocalId('prop-1'));

      // The first sync: the outbox uploaded the file, then the
      // pull brings its server row back and rewrites the local
      // id from 'prop-1' to the server uuid.
      final pull = SyncPullService(phase5Store: store);
      await pull.applySnapshot({
        'properties': [
          {
            'id': syncUuidForLocalId('prop-1'),
            'code': '123456',
            'type': 'apartment',
            'purpose': 'sale',
            'title': 'Test flat',
            'photo_urls': <String>[],
            'created_at': '1970-01-01T00:00:00.500Z',
            'updated_at': '1970-01-01T00:00:02.000Z',
          },
        ],
      });
      final pulled = (await store.loadProperties()).single;
      expect(pulled.id, syncUuidForLocalId('prop-1'));
      expect(pulled.photoPaths, ['/photos/a.jpg']);
      expect(pulled.photoUrls, isEmpty);

      // The drain (step 3 of the same sync run) uploads the photo
      // and must register the reference on the rewritten file.
      final result = await fake.service.drainQueue(queue: queue, store: store);
      expect(result.uploaded, 1);
      expect(result.failed, 0);
      expect(queue.pendingCount, 0);
      expect(fake.uploads(), 1);
      final file = (await store.loadProperties()).single;
      expect(file.photoUrls, [
        'property-photos/${syncUuidForLocalId('prop-1')}/a.jpg',
      ]);
    });

    test(
        'a queue document written by an older build (local id) '
        'loads normalized to the sync uuid', () async {
      SharedPreferences.setMockInitialValues({
        PhotoUploadQueue.storageKey: jsonEncode({
          'version': 1,
          'items': [
            {'propertyId': 'prop-1', 'localPath': '/photos/a.jpg'},
          ],
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final queue = PhotoUploadQueue(prefs: prefs);
      expect(queue.pending.single.propertyId, syncUuidForLocalId('prop-1'));
      expect(queue.uploaded, isEmpty);
    });

    test(
        'a photo whose file is gone stays queued instead of '
        'dropping its reference, and never re-uploads', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final queue = PhotoUploadQueue();
      final fake = _fakePhotoService();
      await queue.enqueue('prop-1', '/photos/a.jpg');

      final first = await fake.service.drainQueue(queue: queue, store: store);
      expect(first.uploaded, 0);
      expect(first.failed, 1);
      expect(queue.pendingCount, 1);
      expect(fake.uploads(), 1);

      // The file reappears (e.g. restored): the known reference
      // registers without a second upload.
      await store.upsertProperty(
        _file(id: syncUuidForLocalId('prop-1')),
      );
      final second = await fake.service.drainQueue(queue: queue, store: store);
      expect(second.uploaded, 1);
      expect(queue.pendingCount, 0);
      expect(fake.uploads(), 1);
      expect((await store.loadProperties()).single.photoUrls, hasLength(1));
    });
  });

  group('R-340 (b) editing a file uploads only new photos', () {
    test(
        'already-uploaded photos queue nothing; one added photo '
        'queues exactly one', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final queue = PhotoUploadQueue();
      final fake = _fakePhotoService();

      await store.upsertProperty(
        _file(photoPaths: const ['/photos/a.jpg', '/photos/b.jpg']),
      );
      await queue.enqueueForProperty(
        _file(photoPaths: const ['/photos/a.jpg', '/photos/b.jpg']),
      );
      expect(queue.pendingCount, 2);
      final first = await fake.service.drainQueue(queue: queue, store: store);
      expect(first.uploaded, 2);
      expect(fake.uploads(), 2);

      // A plain edit of the same file queues no re-upload.
      final edited = (await store.loadProperties()).single;
      expect(edited.photoUrls, hasLength(2));
      await queue.enqueueForProperty(edited);
      expect(queue.pendingCount, 0);

      // Adding one photo queues exactly that one.
      final withNew = edited.copyWith(
        photoPaths: [...edited.photoPaths, '/photos/c.jpg'],
      );
      await store.upsertProperty(withNew);
      await queue.enqueueForProperty(withNew);
      expect(queue.pendingCount, 1);
      expect(queue.pending.single.localPath, '/photos/c.jpg');
      final second = await fake.service.drainQueue(queue: queue, store: store);
      expect(second.uploaded, 1);
      expect(fake.uploads(), 3);
      expect((await store.loadProperties()).single.photoUrls, hasLength(3));
    });

    test(
        'a reference a pull overwrote re-registers from the '
        'registry without uploading again', () async {
      final store = Phase5Store(MemoryLedgerBackend());
      final queue = PhotoUploadQueue();
      final fake = _fakePhotoService();

      await store.upsertProperty(_file(photoPaths: const ['/photos/a.jpg']));
      await queue.enqueueForProperty(
        _file(photoPaths: const ['/photos/a.jpg']),
      );
      await fake.service.drainQueue(queue: queue, store: store);
      expect(fake.uploads(), 1);

      // A pull with an older server copy dropped the reference.
      final overwritten = (await store.loadProperties()).single.copyWith(
        photoUrls: const [],
      );
      await store.upsertProperty(overwritten);
      await queue.enqueueForProperty(overwritten);
      expect(queue.pendingCount, 1);
      final result = await fake.service.drainQueue(queue: queue, store: store);
      expect(result.uploaded, 1);
      expect(fake.uploads(), 1);
      expect((await store.loadProperties()).single.photoUrls, hasLength(1));
    });
  });

  group('R-340 (c) a deal with a missing file fails visibly', () {
    testWidgets(
        'the form names no other file and saving stores '
        'nothing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = Phase5Store(MemoryLedgerBackend());
      final other = _file(id: 'prop-other').copyWith(title: 'Other file');
      final deal = Deal(
        id: 'deal-1',
        propertyId: 'prop-missing',
        propertyCode: '999999',
        kind: 'sell',
        finalPriceRial: 10000000,
        totalCommissionRial: 1000000,
        status: 'draft',
        createdAtMillis: DateTime(2026, 12, 1).millisecondsSinceEpoch,
        updatedAtMillis: DateTime(2026, 12, 1).millisecondsSinceEpoch,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: DealFormPage(
            store: store,
            properties: [other],
            existing: deal,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The honest error state, and the other file is never named
      // as this deal's file.
      expect(find.text('فایل این معامله پیدا نشد.'), findsOneWidget);
      expect(find.textContaining('Other file'), findsNothing);

      await tester.tap(find.text('ثبت معامله'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // The save was refused with the same message (form text +
      // snackbar) and nothing was stored against the other file.
      expect(find.text('فایل این معامله پیدا نشد.'), findsWidgets);
      expect(await store.loadDeals(), isEmpty);
      expect(find.byType(DealFormPage), findsOneWidget);
    });
  });
}
