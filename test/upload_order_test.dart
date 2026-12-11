// Device registration precedes upload, and a confirmed upload
// drains the queue (R-285, R-316).
//
// Two bugs blocked the owner's 85 pending outbox items from ever
// uploading, even if the connection had worked:
// (1) uploadOutbox invoked sync-ingest UNSIGNED, but the server
// verifies the device HMAC proof on every protected call and
// answers 401 without it — so no entry could ever be confirmed.
// (2) a failed registration still burned one attempt on the
// first entry (which the server would reject anyway).
// uploadOutbox now registers first, refuses to burn attempts
// when registration fails, and sends every entry signed.
//
// Batching (R-316): entries upload in batches of up to 25 per
// signed request. The server validates a batch all-or-nothing,
// so a 400 falls back to single sends to isolate the bad entry;
// a 401/500 never falls back, because singles would fail the
// same way.
import 'package:flutter_test/flutter_test.dart';

import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/sync_outbox.dart';

OutboxEntry _entry(String id) {
  return OutboxEntry(
    id: id,
    entity: 'transaction',
    entityId: '11111111-1111-4111-8111-111111111111',
    payloadJson: '{"amount_rial":100}',
    createdAtMillis: 0,
  );
}

void main() {
  group('device registration precedes upload (R-285)', () {
    setUp(() {
      SupabaseService.resetDiagnosticsForTest();
      SupabaseService.instance.markInitializedForTest();
    });

    tearDown(SupabaseService.resetDiagnosticsForTest);

    test('register, then upload the batch, then the queue drains',
        () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('e1'));
      outbox.enqueue(_entry('e2'));
      final order = <String>[];

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async {
          order.add('register');
          return true;
        },
        ingestEntries: (entries) async {
          order.add('ingest:${entries.map((e) => e.id).join(',')}');
          return <String, dynamic>{
            'applied': entries.length,
            'skipped': 0,
          };
        },
      );

      expect(confirmed, 2);
      expect(order, <String>['register', 'ingest:e1,e2']);
      expect(outbox.pendingCount, 0);
    });

    test('a failed registration uploads nothing and keeps the queue',
        () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('e1'));
      outbox.enqueue(_entry('e2'));
      var ingestCalled = false;

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => false,
        ingestEntries: (entries) async {
          ingestCalled = true;
          return <String, dynamic>{'applied': 1, 'skipped': 0};
        },
      );

      expect(confirmed, 0);
      expect(ingestCalled, isFalse);
      expect(outbox.pendingCount, 2);
    });

    test('a rejected entry stays queued and stops the run', () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('e1'));
      outbox.enqueue(_entry('e2'));

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          // The batch is rejected as a whole (400); the fallback
          // re-sends one by one, so e1 applies and e2 stays.
          if (entries.length > 1) {
            throw const SyncIngestException(
              'sync-ingest did not confirm the batch (status 400)',
              status: 400,
            );
          }
          if (entries.single.id == 'e1') {
            return <String, dynamic>{'applied': 1, 'skipped': 0};
          }
          throw const SyncIngestException(
            'sync-ingest did not confirm the batch (status 500)',
            status: 500,
          );
        },
      );

      expect(confirmed, 1);
      expect(outbox.pendingCount, 1);
      expect(outbox.entries.single.id, 'e2');
    });
  });

  group('batched upload (R-316)', () {
    setUp(() {
      SupabaseService.resetDiagnosticsForTest();
      SupabaseService.instance.markInitializedForTest();
    });

    tearDown(SupabaseService.resetDiagnosticsForTest);

    test('30 entries upload as two batches of 25 and 5', () async {
      final outbox = SyncOutbox();
      for (var i = 0; i < 30; i++) {
        outbox.enqueue(_entry('e$i'));
      }
      final batchSizes = <int>[];

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          batchSizes.add(entries.length);
          return <String, dynamic>{
            'applied': entries.length,
            'skipped': 0,
          };
        },
      );

      expect(confirmed, 30);
      expect(batchSizes, <int>[25, 5]);
      expect(outbox.pendingCount, 0);
    });

    test('a 401 batch never falls back to singles', () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('e1'));
      outbox.enqueue(_entry('e2'));
      var calls = 0;

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          calls++;
          throw const SyncIngestException(
            'sync-ingest did not confirm the batch (status 401)',
            status: 401,
          );
        },
      );

      // One batch call, no single retries: singles would 401
      // the same way. Only the head entry takes a failed attempt.
      expect(calls, 1);
      expect(confirmed, 0);
      expect(outbox.pendingCount, 2);
      expect(outbox.entries.first.attempts, 1);
      expect(outbox.entries.last.attempts, 0);
    });

    test('a partial batch response falls back to singles', () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('e1'));
      outbox.enqueue(_entry('e2'));
      final calls = <int>[];

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          calls.add(entries.length);
          if (entries.length > 1) {
            // The server applied only one of the two: the client
            // cannot tell which, so it re-sends one by one (the
            // already-applied one comes back as skipped).
            return <String, dynamic>{'applied': 1, 'skipped': 0};
          }
          return <String, dynamic>{'applied': 0, 'skipped': 1};
        },
      );

      expect(confirmed, 2);
      expect(calls, <int>[2, 1, 1]);
      expect(outbox.pendingCount, 0);
    });
  });
}
