// Owner report 2026-12-16: Settings showed «موارد در انتظار
// ارسال: ۱» while connected, last connection successful, last
// error «—», and the sync-problem notification had fired. Root
// cause: the uploader recorded an entry-specific failure under
// the key `id|payloadHash` but the batch filter checked the
// bare id, so one server-rejected entry was re-batched and
// re-failed inside the SAME run until it burned all 5 attempts
// and quarantined for 24h in seconds — then sat counted as
// ordinary pending with no explanation anywhere.
//
// These tests pin: one entry-specific failure per entry per
// run (quarantine only after failures across separate runs),
// the quarantine summary Settings explains itself with, and
// the notification promising the automatic retry.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/sync_outbox.dart';

OutboxEntry _entry(String id, {int attempts = 0, int quarantinedUntil = 0}) {
  return OutboxEntry(
    id: id,
    entity: 'transaction',
    entityId: '11111111-1111-4111-8111-111111111111',
    payloadJson: '{"amount_rial":100}',
    createdAtMillis: 0,
    attempts: attempts,
    quarantinedUntilMillis: quarantinedUntil,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('stuck pending sync item (owner report 2026-12-16)', () {
    setUp(() {
      SupabaseService.resetDiagnosticsForTest();
      SupabaseService.instance.markInitializedForTest();
    });
    tearDown(SupabaseService.resetDiagnosticsForTest);

    test(
        'one server-rejected entry fails once per run, never '
        'burning all attempts into quarantine in one run', () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('bad'));
      outbox.enqueue(_entry('good'));
      var badSingles = 0;
      Future<Map<String, dynamic>> ingest(List<OutboxEntry> entries) async {
        if (entries.any((e) => e.id == 'bad')) {
          if (entries.length == 1) badSingles++;
          throw const SyncIngestException('rejected', status: 400);
        }
        return {'applied': entries.length, 'skipped': 0};
      }

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: ingest,
      );
      expect(confirmed, 1, reason: 'the good entry still uploads');
      expect(badSingles, 1, reason: 'bad entry attempted once this run');
      final bad = outbox.entries.single;
      expect(bad.attempts, 1);
      expect(
        bad.isQuarantinedAt(DateTime.now().millisecondsSinceEpoch),
        isFalse,
      );

      // A later run retries it once more (one batch send plus
      // the one-by-one isolation send; the attempt count is
      // what must grow by exactly one per run).
      await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: ingest,
      );
      expect(badSingles, 3);
      expect(outbox.entries.single.attempts, 2);
      expect(outbox.pendingCount, 1);
    });

    test('quarantine summary names the next retry for Settings', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('a', attempts: 5, quarantinedUntil: now + 7200000));
      outbox.enqueue(_entry('b', attempts: 5, quarantinedUntil: now + 3600000));
      outbox.enqueue(_entry('c'));
      expect(outbox.pendingCount, 3);
      expect(outbox.quarantinedCountAt(now), 2);
      expect(outbox.actionablePendingCountAt(now), 1);
      expect(outbox.nextQuarantineRetryMillisAt(now), now + 3600000);

      final clean = SyncOutbox()..enqueue(_entry('x'));
      expect(clean.quarantinedCountAt(now), 0);
      expect(clean.nextQuarantineRetryMillisAt(now), isNull);
    });

    test('sync problem notification promises the automatic retry', () async {
      String? sentBody;
      final notifications = ParadiseNotifications(
        sender: ({
          required String title,
          required String body,
          required String kind,
          String? itemKey,
        }) async {
          sentBody = body;
        },
      );
      await notifications.showSyncProblem(failedCount: 1);
      expect(sentBody, contains('یک مورد'));
      expect(sentBody, contains('محفوظ'));
      expect(sentBody, contains('دوباره تلاش'));
      expect(sentBody, isNot(contains('تومان')));
    });
  });
}
