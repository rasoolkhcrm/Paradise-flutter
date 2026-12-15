// Persistent outbox tests (R-019, D-019).
//
// The queue must survive an app restart: entries are removed only
// after the sync-ingest Edge Function confirms them, and failures
// stay queued with a growing attempt count. A "restart" here is a
// second PersistentOutbox reading the same SharedPreferences — the
// store is the same one the app uses, so survival here means
// survival across a real restart too.

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

OutboxEntry entry({
  String id = 'sync-tx-doc-1',
  String entity = 'transaction',
  String entityId = '11111111-1111-5111-8111-111111111111',
  String payloadJson = '{"id":"x"}',
  int attempts = 0,
  String? lastError,
}) {
  return OutboxEntry(
    id: id,
    entity: entity,
    entityId: entityId,
    payloadJson: payloadJson,
    createdAtMillis: 1765234567000,
    attempts: attempts,
    lastError: lastError,
  );
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('entry round-trips through JSON', () {
    final restored = OutboxEntry.fromJson(
      entry(attempts: 2, lastError: 'boom').toJson(),
    );
    expect(restored.id, 'sync-tx-doc-1');
    expect(restored.entity, 'transaction');
    expect(restored.entityId, '11111111-1111-5111-8111-111111111111');
    expect(restored.payloadJson, '{"id":"x"}');
    expect(restored.attempts, 2);
    expect(restored.lastError, 'boom');
  });

  test('fromJson throws on a corrupt row', () {
    expect(
      () => OutboxEntry.fromJson({'id': 'x'}),
      throwsFormatException,
    );
  });

  test('write, restart, read back: the entry survives', () async {
    final first = PersistentOutbox(prefs: prefs);
    await first.enqueue(entry());
    expect(first.pendingCount, 1);

    // A new instance on the same store is the restart.
    final restarted = PersistentOutbox(prefs: prefs);
    expect(restarted.pendingCount, 1);
    expect(restarted.next?.id, 'sync-tx-doc-1');
    expect(restarted.next?.payloadJson, '{"id":"x"}');
  });

  test('confirm-remove: the entry is gone after a restart', () async {
    final first = PersistentOutbox(prefs: prefs);
    await first.enqueue(entry());
    await first.removeConfirmed('sync-tx-doc-1');

    final restarted = PersistentOutbox(prefs: prefs);
    expect(restarted.pendingCount, 0);
    expect(restarted.next, isNull);
  });

  test('failure keeps the entry queued with a growing attempt count', () async {
    final first = PersistentOutbox(prefs: prefs);
    await first.enqueue(entry());
    await first.markFailed('sync-tx-doc-1', 'offline');
    await first.markFailed('sync-tx-doc-1', 'offline again');

    final restarted = PersistentOutbox(prefs: prefs);
    expect(restarted.pendingCount, 1);
    expect(restarted.next?.attempts, 2);
    expect(restarted.next?.lastError, 'offline again');
  });

  test('upsert replaces the payload for the same record, once', () async {
    final outbox = PersistentOutbox(prefs: prefs);
    await outbox.enqueue(entry(payloadJson: '{"balance_rial":100}'));
    final changed = outbox.upsert(
      entry(payloadJson: '{"balance_rial":200}'),
    );
    expect(changed, isTrue);
    expect(outbox.pendingCount, 1);
    expect(outbox.next?.payloadJson, '{"balance_rial":200}');
    // The replace resets the attempt count for the new payload.
    await outbox.markFailed('sync-tx-doc-1', 'rejected');
    outbox.upsert(entry(payloadJson: '{"balance_rial":300}'));
    // upsert keeps the base class's sync bool signature, so its
    // save is awaited through flush() (F-09).
    await outbox.flush();
    expect(outbox.next?.attempts, 0);

    final restarted = PersistentOutbox(prefs: prefs);
    expect(restarted.pendingCount, 1);
    expect(restarted.next?.payloadJson, '{"balance_rial":300}');
  });

  test('upsert with an identical payload changes nothing', () {
    final outbox = PersistentOutbox(prefs: prefs);
    outbox.enqueue(entry());
    final changed = outbox.upsert(entry());
    expect(changed, isFalse);
    expect(outbox.pendingCount, 1);
  });

  test('a corrupt stored queue loads empty and never throws', () async {
    // One good row, one corrupt row: the good row survives.
    final first = PersistentOutbox(prefs: prefs);
    await first.enqueue(entry());
    final raw = prefs.getString(PersistentOutbox.storageKey)!;
    await prefs.setString(
      PersistentOutbox.storageKey,
      raw.replaceFirst('"sync-tx-doc-1"', '42'),
    );
    final restarted = PersistentOutbox(prefs: prefs);
    expect(restarted.pendingCount, 0);

    // Not JSON at all: also loads empty.
    await prefs.setString(PersistentOutbox.storageKey, 'not json');
    expect(PersistentOutbox(prefs: prefs).pendingCount, 0);

    // An unknown version: dropped, so a future shape never breaks
    // this build (the ledger snapshot rebuilds the queue).
    await prefs.setString(
      PersistentOutbox.storageKey,
      '{"version":99,"entries":[]}',
    );
    expect(PersistentOutbox(prefs: prefs).pendingCount, 0);
  });

  test('without prefs the outbox works in memory only', () {
    final outbox = PersistentOutbox();
    outbox.enqueue(entry());
    expect(outbox.pendingCount, 1);
    outbox.removeConfirmed('sync-tx-doc-1');
    expect(outbox.pendingCount, 0);
  });
}
