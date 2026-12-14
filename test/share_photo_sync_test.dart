// R-346 regression test: the share-photo bug diagnosed live on
// the owner's phone (2026-12-14). His test property file and its
// photo object both reached Supabase, but properties.photo_urls
// and the share link's photo_paths stayed empty: the photo
// drain registered the storage reference through the sync
// coordinator's Phase5Store, which was built WITHOUT the
// onSyncEnqueue hook, so the reference never enqueued for
// upload. The coordinator's drain store now wires the same
// hook as the home shell; this test drives a full coordinator
// run (upload -> pull -> drain) with NO store injected — the
// exact production wiring that was broken — and asserts the
// reference lands in the outbox.
//
// Everything is mocked (SharedPreferences mock, fake Edge
// Function invokers): no test touches the live Supabase project.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'coordinator drain enqueues the photo reference for sync '
      '(R-346)', () async {
    final file = PropertyFile(
      id: 'prop-1',
      code: '123456',
      type: 'land',
      purpose: 'sale',
      title: 'Test land',
      photoPaths: const ['/photos/a.jpg'],
      createdAtMillis: 500,
      updatedAtMillis: 1000,
    );
    SharedPreferences.setMockInitialValues({
      Phase5Store.propertiesKey: jsonEncode([file.toJson()]),
    });
    final prefs = await SharedPreferences.getInstance();

    final queue = PhotoUploadQueue(prefs: prefs);
    await queue.enqueueForProperty(file);
    expect(queue.pendingCount, 1);

    final outbox = SyncOutbox();
    final coordinator = SyncCoordinator(
      outbox: outbox,
      uploadOutbox: () async => 0,
      // Pull fails (offline): the drain must still run and the
      // reference must still enqueue for the next upload.
      pull: SyncPullService(
        invoke: (_, __) async => throw Exception('offline'),
      ),
      photoService: PhotoService(
        invoke: (name, body) async {
          expect(name, 'photo-upload');
          return {
            'ref': 'property-photos/${body['property_id']}/${body['filename']}',
          };
        },
        readBytes: (_) async => [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3],
      ),
      photoQueue: queue,
      // phase5Store deliberately NOT injected: production
      // wiring, the path that was missing the sync hook.
    );

    await coordinator.syncNow();

    expect(queue.pendingCount, 0);
    final ref = 'property-photos/${syncUuidForLocalId('prop-1')}/a.jpg';
    final propertyEntries =
        outbox.entries.where((e) => e.entity == 'property').toList();
    expect(
      propertyEntries,
      hasLength(1),
      reason: 'the drain must enqueue exactly one property entry',
    );
    final payload =
        jsonDecode(propertyEntries.single.payloadJson) as Map<String, dynamic>;
    expect(
      payload['photo_urls'],
      contains(ref),
      reason: 'the enqueued payload must carry the storage reference, '
          'or properties.photo_urls stays empty on the server',
    );
  });
}
