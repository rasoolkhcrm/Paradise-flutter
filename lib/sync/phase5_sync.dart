// Phase 5 sync enqueue (R-017, D-029).
//
// Builds the outbox entries that upload Phase 5 rows through the
// sync-ingest Edge Function (see lib/sync/phase5_payloads.dart for
// the payload shapes and supabase/functions/sync-ingest/index.ts
// for the server validation). Every local create/update of a
// property, deal, obligation, personal asset or journal
// entry becomes one upsert entry; every delete becomes TWO entries:
// a trash_record (the deletion audit, old R-047) and a delete entry
// that removes the server row, so the deletion reaches the other
// device too. (The separate People register was removed by owner
// order; a legacy trashed person row resolves LOCALLY now: its
// trash_record still uploads — the server accepts any non-empty
// trash kind — but no 'delete' entry for the dropped 'people'
// table is ever queued, and any such entry already queued is
// dropped by the uploader instead of retried (R-269).)
//
// Entry ids are queue-local and deterministic ('sync-prop-<local
// id>', ...), so re-enqueueing the same record replaces its payload
// instead of queueing a second entry (see SyncOutbox.upsert). The
// entity_id is the stable uuid the Edge Function requires
// (syncUuidForLocalId, D-019, D-029).
//
// Pure Dart (no Flutter imports), unit-tested in
// test/phase6_sync_test.dart. The store calls these through its
// onSyncEnqueue hook (see lib/phase5/phase5_store.dart); the hook
// upserts into the shared PersistentOutbox and notifies the upload
// scheduler, so a change uploads automatically when online and
// waits in the durable queue when offline.
library;

import 'dart:convert';

import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';

/// Server tables a delete entry may remove. Only Phase 5 tables:
/// ledger rows (bank accounts, transactions) are never deleted
/// locally, so they are not here. 'people' is deliberately NOT
/// here any more (R-269): the table was dropped (R-266) and
/// sync-ingest v6 rejects a 'people' delete with a clean 400, so
/// [deleteSyncEntry] throws for it and no new legacy delete can
/// be queued; entries already queued are dropped by the uploader.
const List<String> deletableSyncTables = [
  'properties',
  'deals',
  'obligations',
  'personal_assets',
  'journal_entries',
  'phase5_trash',
  'reminders',
];

/// Maps a trash kind ('property', 'deal', ...) to its server table.
/// 'person' is deliberately NOT here any more (R-269): a legacy
/// trashed person row resolves locally — [deleteEntriesForTrash]
/// returns only its trash_record entry, with no server-row delete
/// to upload.
const Map<String, String> trashKindToSyncTable = {
  'property': 'properties',
  'deal': 'deals',
  'obligation': 'obligations',
  'asset': 'personal_assets',
  'journal': 'journal_entries',
  'reminder': 'reminders',
};

OutboxEntry _entry(
  String queueId,
  String entity,
  String localId,
  Map<String, dynamic> payload,
) {
  return OutboxEntry(
    id: queueId,
    entity: entity,
    entityId: syncUuidForLocalId(localId),
    payloadJson: jsonEncode(payload),
    createdAtMillis: DateTime.now().millisecondsSinceEpoch,
  );
}

/// One entry per Phase 5 record kind, built from the same payload
/// builders the server validates.
OutboxEntry propertySyncEntry(PropertyFile file) => _entry(
      'sync-prop-${file.id}',
      'property',
      file.id,
      propertyPayload(file)['payload'] as Map<String, dynamic>,
    );

OutboxEntry dealSyncEntry(Deal deal) => _entry(
      'sync-deal-${deal.id}',
      'deal',
      deal.id,
      dealPayload(deal)['payload'] as Map<String, dynamic>,
    );

OutboxEntry obligationSyncEntry(Obligation obligation) => _entry(
      'sync-oblig-${obligation.id}',
      'obligation',
      obligation.id,
      obligationPayload(obligation)['payload'] as Map<String, dynamic>,
    );

OutboxEntry personalAssetSyncEntry(PersonalAsset asset) => _entry(
      'sync-asset-${asset.id}',
      'personal_asset',
      asset.id,
      personalAssetPayload(asset)['payload'] as Map<String, dynamic>,
    );

OutboxEntry journalEntrySyncEntry(JournalEntry entry) => _entry(
      'sync-journal-${entry.id}',
      'journal_entry',
      entry.id,
      journalEntryPayload(entry)['payload'] as Map<String, dynamic>,
    );

OutboxEntry reminderSyncEntry(Reminder reminder) => _entry(
      'sync-rem-${reminder.id}',
      'reminder',
      reminder.id,
      reminderPayload(reminder)['payload'] as Map<String, dynamic>,
    );

OutboxEntry trashRecordSyncEntry(TrashRecord record) => _entry(
      'sync-trash-${record.id}',
      'trash_record',
      record.id,
      trashRecordPayload(record)['payload'] as Map<String, dynamic>,
    );

/// A delete entry: removes the server row for [localId] from
/// [table]. Throws [ArgumentError] when the table is not a
/// deletable Phase 5 table, so a bad delete is never queued.
OutboxEntry deleteSyncEntry(String table, String localId) {
  if (!deletableSyncTables.contains(table)) {
    throw ArgumentError('Table cannot be deleted through sync: $table');
  }
  final id = syncUuidForLocalId(localId);
  return OutboxEntry(
    id: 'sync-del-$table-$localId',
    entity: 'delete',
    entityId: id,
    payloadJson: jsonEncode({'table': table, 'id': id}),
    createdAtMillis: DateTime.now().millisecondsSinceEpoch,
  );
}

/// The entries a local delete produces, in order: first the trash
/// audit row, then the removal of the server row.
List<OutboxEntry> deleteEntriesForTrash(TrashRecord record) {
  final table = trashKindToSyncTable[record.kind];
  if (table == null) {
    return [trashRecordSyncEntry(record)];
  }
  return [
    trashRecordSyncEntry(record),
    deleteSyncEntry(table, record.entityId),
  ];
}
