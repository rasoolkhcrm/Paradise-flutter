// Device registration precedes upload, and a confirmed upload
// drains the queue (R-285).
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

    test('register, then upload each entry, then the queue drains',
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
        ingestEntry: (entry) async {
          order.add('ingest:${entry.id}');
          return <String, dynamic>{'applied': 1, 'skipped': 0};
        },
      );

      expect(confirmed, 2);
      expect(order, <String>['register', 'ingest:e1', 'ingest:e2']);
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
        ingestEntry: (entry) async {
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
        ingestEntry: (entry) async {
          if (entry.id == 'e1') {
            return <String, dynamic>{'applied': 1, 'skipped': 0};
          }
          throw Exception('sync-ingest returned status 500');
        },
      );

      expect(confirmed, 1);
      expect(outbox.pendingCount, 1);
      expect(outbox.entries.single.id, 'e2');
    });
  });
}
