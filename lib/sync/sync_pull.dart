// Sync pull — download the server state to this device (R-017,
// D-029, F-06).
//
// The Android phone is the SMS source; Windows sees the same data
// through Supabase. The pull is the Windows half: after connecting
// (and after every outbox upload) the app asks the `sync-pull` Edge
// Function for the server tables and merges them into the local
// stores, so a Windows install shows the properties, deals,
// transactions and balances the phone uploaded.
//
// The anon key cannot read the tables directly (RLS, no permissive
// policies, D-010), so the read goes through the Edge Function,
// which reads with the service_role key. The server returns one
// keyset page per table (F-06: 500 rows per page, has_more +
// next_cursor); the client loops pages until every table reports
// has_more false, deduplicates rows by id, and merges the full
// set — so beyond 5000 transactions the newest rows still arrive,
// exactly once, instead of being silently truncated.
//
// Snapshot-consistency policy: each table's page is a snapshot at
// the moment that page was read. A row created between two pages
// appears in a later page (or the next pull) and is never lost.
// Merges are last-write-wins by updated_at; transactions are
// deduplicated by sms_hash.
//
// Merge rules (single manager, D-018):
// - A record with a PENDING outbox entry is never overwritten by
//   the pull: the local change has not reached the server yet, so
//   the local copy wins until it uploads.
// - Otherwise last-write-wins on the server stamp
//   (server_updated_at, R-357; updated_at before that migration):
//   the server row applies when its stamp is at least the local
//   one, so a skewed device clock cannot block a newer server
//   edit; a missing local
//   row is inserted with the server uuid as its local id (a uuid
//   maps to itself in syncUuidForLocalId, D-029, so re-enqueueing
//   it later maps back to the same server row).
// - Transactions: money columns are immutable once posted; a
//   pulled transaction is added when its sms_hash is unknown
//   locally, and its reason metadata merges last-write-wins on
//   metadata_updated_at (R-352).
// - Bank identifiers merge by completeness + details clock
//   (R-353): a known full card/account/Sheba is never replaced
//   by an empty or last-4 server value.
// - A server trash row deletes the local record too, when the trash
//   is at least as new as the record: that is how a deletion on the
//   other device reaches this one.
// - A pulled property keeps the local photoPaths (files on this
//   device); only the server photoUrls (storage paths) are taken.
// - The whole merge runs under the process-wide StoreWriteLock,
//   so a local edit (reason, live SMS, Phase 5 upsert) that
//   lands during a pull queues behind it and then applies on
//   top of the pulled state instead of being clobbered by the
//   pull's whole-list saves (audit Batch 1, item 4). The lock
//   is per-isolate, so the ledger save additionally re-reads
//   the fresh lists and three-way-merges them (see
//   [_preserveConcurrent]): a background-engine SMS applied
//   from its own isolate during the pull survives too.
//
// Pure Dart apart from the Edge Function invoker, which is
// injectable so tests can fake the server (test/phase6_sync_test.dart).
library;

import 'dart:convert';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/store_write_lock.dart';
import 'package:paradise/accounting/bank_identifiers.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/phase5_payloads.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';

/// What one pull applied, for tests and for the sync log.
class PullApplyResult {
  const PullApplyResult({
    this.inserted = 0,
    this.updated = 0,
    this.deleted = 0,
    this.skipped = 0,
  });

  final int inserted;
  final int updated;
  final int deleted;
  final int skipped;

  int get total => inserted + updated + deleted;
}

/// Converts one server row (snake_case, ISO timestamps) into a
/// local model. A pulled row keeps the server uuid as its local id.
int _millis(String? iso) {
  if (iso == null) return 0;
  return DateTime.tryParse(iso)?.millisecondsSinceEpoch ?? 0;
}

/// The last-write-wins clock of a server row (R-357): the
/// server's own stamp when the row carries one, so merges
/// compare server time and a skewed device clock cannot win or
/// lose an edit wrongly. Rows from a pre-R-357 server have no
/// stamp and fall back to the (server-clamped) updated_at.
int _conflictMillis(Map<String, dynamic> row) {
  final serverStamp = row['server_updated_at'] as String?;
  if (serverStamp != null) return _millis(serverStamp);
  return _millis(row['updated_at'] as String?);
}

int? _millisOrNull(String? iso) {
  if (iso == null) return null;
  return DateTime.tryParse(iso)?.millisecondsSinceEpoch;
}

List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  return value.map((e) => e.toString()).toList();
}

PropertyFile propertyFromServerRow(Map<String, dynamic> row) {
  return PropertyFile(
    id: row['id'] as String? ?? '',
    code: row['code'] as String? ?? '',
    type: row['type'] as String? ?? 'apartment',
    purpose: row['purpose'] as String? ?? 'sale',
    title: row['title'] as String? ?? '',
    province: row['province'] as String? ?? 'اردبیل',
    city: row['city'] as String? ?? 'سرعین',
    address: row['address'] as String? ?? '',
    areaSqm: (row['area_sqm'] as num?)?.toDouble(),
    rooms: (row['rooms'] as num?)?.toInt(),
    floor: (row['floor'] as num?)?.toInt(),
    totalFloors: (row['total_floors'] as num?)?.toInt(),
    unitsPerFloor: (row['units_per_floor'] as num?)?.toInt(),
    yearBuilt: (row['year_built'] as num?)?.toInt(),
    deedStatus: row['deed_status'] as String? ?? '',
    landKind: row['land_kind'] as String? ?? '',
    apartmentScope: row['apartment_scope'] as String? ?? '',
    pricePerMetreRial: (row['price_per_metre_rial'] as num?)?.toInt(),
    totalPriceRial: (row['total_price_rial'] as num?)?.toInt(),
    rentDepositRial: (row['rent_deposit_rial'] as num?)?.toInt(),
    monthlyRentRial: (row['monthly_rent_rial'] as num?)?.toInt(),
    latitude: (row['latitude'] as num?)?.toDouble(),
    longitude: (row['longitude'] as num?)?.toDouble(),
    ownerName: row['owner_name'] as String? ?? '',
    ownerPersonId: row['owner_person_id'] as String? ?? '',
    ownerPhone: row['owner_phone'] as String? ?? '',
    description: row['description'] as String? ?? '',
    status: row['status'] as String? ?? 'available',
    photoUrls: _stringList(row['photo_urls']),
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?) > 0
        ? _millis(row['updated_at'] as String?)
        : _conflictMillis(row),
  );
}

Deal dealFromServerRow(Map<String, dynamic> row) {
  return Deal(
    id: row['id'] as String? ?? '',
    propertyId: row['property_id'] as String? ?? '',
    propertyCode: row['property_code'] as String? ?? '',
    kind: row['kind'] as String? ?? 'sell',
    finalPriceRial: (row['final_price_rial'] as num?)?.toInt() ?? 0,
    totalCommissionRial: (row['total_commission_rial'] as num?)?.toInt() ?? 0,
    buyerName: row['buyer_name'] as String? ?? '',
    buyerPersonId: row['buyer_person_id'] as String? ?? '',
    sellerName: row['seller_name'] as String? ?? '',
    sellerPersonId: row['seller_person_id'] as String? ?? '',
    notes: row['notes'] as String? ?? '',
    status: row['status'] as String? ?? 'active',
    receipts: ((row['receipts'] as List?) ?? const [])
        .map(
          (e) =>
              CommissionReceipt.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList(),
    completedAtMillis: _millisOrNull(row['completed_at'] as String?),
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?) > 0
        ? _millis(row['updated_at'] as String?)
        : _conflictMillis(row),
  );
}

Obligation obligationFromServerRow(Map<String, dynamic> row) {
  // Receivable direction rides the notes column (R-351): strip
  // the machine marker back off so the owner never reads it.
  var notes = row['notes'] as String? ?? '';
  // Real direction column since R-352; the notes marker below
  // is only the fallback for rows older builds wrote.
  var direction = row['direction'] as String? ?? 'payable';
  if (notes == receivableNotesMarker ||
      notes.startsWith('$receivableNotesMarker\n')) {
    direction = 'receivable';
    notes = notes == receivableNotesMarker
        ? ''
        : notes.substring(receivableNotesMarker.length + 1);
  }
  return Obligation(
    id: row['id'] as String? ?? '',
    kind: row['kind'] as String? ?? 'cheque',
    title: row['title'] as String? ?? '',
    amountRial: (row['amount_rial'] as num?)?.toInt() ?? 0,
    paidRial: (row['paid_rial'] as num?)?.toInt() ?? 0,
    dueDateMillis: _millis(row['due_date'] as String?),
    personName: row['person_name'] as String? ?? '',
    personId: row['person_id'] as String? ?? '',
    dealId: row['deal_id'] as String? ?? '',
    propertyId: row['property_id'] as String? ?? '',
    sourceTransactionId: row['source_transaction_id'] as String? ?? '',
    status: row['status'] as String? ?? 'pending',
    notes: notes,
    chequeNumber: row['cheque_number'] as String? ?? '',
    bankName: row['bank_name'] as String? ?? '',
    installmentCount: (row['installment_count'] as num?)?.toInt() ?? 0,
    settlements: ((row['settlements'] as List?) ?? const [])
        .map(
          (e) => SettlementRecord.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList(),
    direction: direction,
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?) > 0
        ? _millis(row['updated_at'] as String?)
        : _conflictMillis(row),
  );
}

PersonalAsset personalAssetFromServerRow(Map<String, dynamic> row) {
  return PersonalAsset(
    id: row['id'] as String? ?? '',
    kind: row['kind'] as String? ?? 'other',
    name: row['name'] as String? ?? '',
    amount: (row['amount'] as num?)?.toDouble() ?? 0,
    unit: row['unit'] as String? ?? '',
    purchasePriceRial: (row['purchase_price_rial'] as num?)?.toInt(),
    purchaseAtMillis: _millisOrNull(row['purchase_at'] as String?),
    rateKey: row['rate_key'] as String? ?? '',
    description: row['description'] as String? ?? '',
    lastQuantityChangeReason:
        row['last_quantity_change_reason'] as String? ?? '',
    estimatedSalePriceRial: (row['estimated_sale_price_rial'] as num?)?.toInt(),
    propertyKind: row['property_kind'] as String? ?? '',
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?) > 0
        ? _millis(row['updated_at'] as String?)
        : _conflictMillis(row),
  );
}

JournalEntry journalEntryFromServerRow(Map<String, dynamic> row) {
  return JournalEntry(
    id: row['id'] as String? ?? '',
    dateMillis: _millis(row['date'] as String?),
    description: row['description'] as String? ?? '',
    kind: row['kind'] as String? ?? 'expense',
    lines: ((row['lines'] as List?) ?? const [])
        .map((e) => JournalLine.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
    dealId: row['deal_id'] as String? ?? '',
    transactionId: row['transaction_id'] as String? ?? '',
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?) > 0
        ? _millis(row['updated_at'] as String?)
        : _conflictMillis(row),
  );
}

Reminder reminderFromServerRow(Map<String, dynamic> row) {
  return Reminder(
    id: row['id'] as String? ?? '',
    title: row['title'] as String? ?? '',
    dueDateMillis: _millis(row['due_date'] as String?),
    done: row['done'] as bool? ?? false,
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?) > 0
        ? _millis(row['updated_at'] as String?)
        : _conflictMillis(row),
  );
}

TrashRecord trashRecordFromServerRow(Map<String, dynamic> row) {
  return TrashRecord(
    id: row['id'] as String? ?? '',
    kind: row['kind'] as String? ?? '',
    entityId: row['entity_id'] as String? ?? '',
    data: row['data'] is Map
        ? Map<String, dynamic>.from(row['data'] as Map)
        : const {},
    deletedAtMillis: _millis(row['deleted_at'] as String?),
    reason: row['reason'] as String? ?? '',
  );
}

/// True when a local id names the same record as a server uuid:
/// either the ids are equal (a pulled row keeps the server uuid as
/// its local id) or the local id maps to that uuid
/// (syncUuidForLocalId, D-019). Without the second arm, a pull on
/// the device that created the record would insert a duplicate
/// instead of matching its own row.
bool _sameRecord(String localId, String serverId) {
  return localId == serverId || syncUuidForLocalId(localId) == serverId;
}

/// Pulls the server snapshot and merges it into the local stores.
class SyncPullService {
  SyncPullService({
    EdgeFunctionInvoker? invoke,
    this.phase5Store,
    this.ledgerStore,
    this.outbox,
  }) : _invoke = invoke ?? invokeEdgeFunction;

  final EdgeFunctionInvoker _invoke;

  /// The local Phase 5 store the snapshot merges into. Null only
  /// in tests that check the fetch alone.
  final Phase5Store? phase5Store;

  /// The local ledger the bank accounts and transactions merge
  /// into. Null only in tests that check the fetch alone.
  final LedgerStore? ledgerStore;

  /// The sync outbox. A record with a pending entry is never
  /// overwritten by the pull (the local change wins until it
  /// uploads). Null means "no pending entries".
  final SyncOutbox? outbox;

  /// The tables sync-pull pages, in the server's response order.
  static const List<String> pageTables = [
    'bank_accounts',
    'transactions',
    'properties',
    'deals',
    'obligations',
    'personal_assets',
    'journal_entries',
    'phase5_trash',
    'reminders',
  ];

  /// The maximum pages one pull walks. 500 rows per page means
  /// 200 pages cover 100,000 rows per table; hitting the cap is a
  /// bug (or a runaway server), so it throws instead of looping
  /// forever.
  static const int maxPages = 200;

  /// Fetches ONE page of the server snapshot: one key per table,
  /// each a page object { rows, has_more, next_cursor }. Pass the
  /// previous page's next_cursor values in [cursors] to continue
  /// a table; omit them for the first page. Throws when the
  /// function call fails.
  Future<Map<String, dynamic>> fetchSnapshot({
    Map<String, Map<String, dynamic>?>? cursors,
  }) async {
    if (cursors == null) return _invoke('sync-pull', {});
    return _invoke('sync-pull', {'cursors': cursors});
  }

  /// Fetches every page of every table and returns the merged
  /// snapshot: one key per table, each a plain list of server
  /// rows (the shape [applySnapshot] takes). Rows are deduplicated
  /// by id, so a row that moves between pages arrives exactly
  /// once. Throws [StateError] when the page cap is hit.
  Future<Map<String, List<Map<String, dynamic>>>> fetchAllPages() async {
    final merged = <String, List<Map<String, dynamic>>>{
      for (final table in pageTables) table: [],
    };
    final seen = <String, Set<String>>{
      for (final table in pageTables) table: <String>{},
    };
    var cursors = <String, Map<String, dynamic>?>{};
    for (var page = 0; page < maxPages; page++) {
      final raw = await fetchSnapshot(cursors: cursors);
      // Anchor the device clock to server time (R-357): proof
      // timestamps and conflict stamps then use server time
      // even when this device's clock is skewed.
      final serverTime = raw['server_time'];
      if (serverTime is String) {
        final parsed = DateTime.tryParse(serverTime);
        if (parsed != null) ClockSkew.recordServerDate(parsed);
      }
      var anyHasMore = false;
      final next = <String, Map<String, dynamic>?>{};
      for (final table in pageTables) {
        final pageObject = raw[table];
        // F-30: a missing/malformed table page is a failed
        // pull, never an empty snapshot — applying it as
        // "server has nothing" dropped local trash (and its
        // restore ability) on a garbled response.
        if (pageObject is! Map<String, dynamic> ||
            pageObject['rows'] is! List) {
          throw StateError('sync-pull response is missing $table');
        }
        final rows = pageObject['rows'];
        if (rows is List) {
          for (final row in rows.whereType<Map<String, dynamic>>()) {
            final id = row['id']?.toString() ?? '';
            if (id.isEmpty || seen[table]!.contains(id)) continue;
            seen[table]!.add(id);
            merged[table]!.add(row);
          }
        }
        final hasMore = pageObject['has_more'] == true;
        if (hasMore) {
          anyHasMore = true;
          final cursor = pageObject['next_cursor'];
          next[table] = cursor is Map<String, dynamic> ? cursor : null;
        }
      }
      if (!anyHasMore) return merged;
      cursors = next;
    }
    throw StateError('sync-pull exceeded $maxPages pages');
  }

  bool _hasPending(String entityId) {
    final queue = outbox;
    if (queue == null) return false;
    return queue.entries.any((e) => e.entityId == entityId);
  }

  /// Merges one fetched snapshot into the local stores, following
  /// the rules in the file header. Returns what was applied.
  /// Never throws: a bad row is skipped, never crashes the app.
  Future<PullApplyResult> applySnapshot(
    Map<String, dynamic> snapshot, {
    int? epoch,
  }) {
    return StoreWriteLock.run(
      () => _applySnapshotLocked(snapshot, epoch: epoch),
    );
  }

  Future<PullApplyResult> _applySnapshotLocked(
    Map<String, dynamic> snapshot, {
    int? epoch,
  }) async {
    // F-14: re-checked under the write lock — a wipe that began
    // while this apply waited for the lock discards the whole
    // pre-wipe snapshot instead of merging it over the deletion.
    if (epoch != null && !DataEpoch.isCurrent(epoch)) {
      return const PullApplyResult(
        inserted: 0,
        updated: 0,
        deleted: 0,
        skipped: 0,
      );
    }
    var inserted = 0;
    var updated = 0;
    var deleted = 0;
    var skipped = 0;
    // Server ids applied from this snapshot (audit F-16):
    // their exact local payloads are recorded as confirmed
    // after the merge so parity never echoes them back.
    final appliedServerIds = <String>{};

    List<Map<String, dynamic>> rowsOf(String key) {
      final value = snapshot[key];
      if (value is! List) return const [];
      return value.whereType<Map<String, dynamic>>().toList();
    }

    final phase5 = phase5Store;
    if (phase5 != null) {
      // Properties: last-write-wins, keeping local photo files.
      final properties = await phase5.loadProperties();
      final baseProperties = List<PropertyFile>.of(properties);
      for (final row in rowsOf('properties')) {
        try {
          final server = propertyFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = properties.indexWhere(
            (p) => _sameRecord(p.id, server.id),
          );
          if (index < 0) {
            properties.add(server);
            inserted++;
            appliedServerIds.add(server.id);
          } else if ((_conflictMillis(row) >=
                  properties[index].updatedAtMillis ||
              server.updatedAtMillis >= properties[index].updatedAtMillis)) {
            properties[index] = server.copyWith(
              photoPaths: properties[index].photoPaths,
            );
            updated++;
            appliedServerIds.add(server.id);
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveProperties(properties, base: baseProperties);

      // Deals, obligations, personal assets: same rule.
      final deals = await phase5.loadDeals();
      final baseDeals = List<Deal>.of(deals);
      for (final row in rowsOf('deals')) {
        try {
          final server = dealFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = deals.indexWhere((d) => _sameRecord(d.id, server.id));
          if (index < 0) {
            deals.add(server);
            inserted++;
            appliedServerIds.add(server.id);
          } else if ((_conflictMillis(row) >= deals[index].updatedAtMillis ||
              (_conflictMillis(row) >= deals[index].updatedAtMillis ||
                  server.updatedAtMillis >= deals[index].updatedAtMillis))) {
            deals[index] = server;
            updated++;
            appliedServerIds.add(server.id);
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveDeals(deals, base: baseDeals);

      final obligations = await phase5.loadObligations();
      final baseObligations = List<Obligation>.of(obligations);
      for (final row in rowsOf('obligations')) {
        try {
          final server = obligationFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = obligations.indexWhere(
            (o) => _sameRecord(o.id, server.id),
          );
          if (index < 0) {
            obligations.add(server);
            inserted++;
            appliedServerIds.add(server.id);
          } else if ((_conflictMillis(row) >=
                  obligations[index].updatedAtMillis ||
              server.updatedAtMillis >= obligations[index].updatedAtMillis)) {
            obligations[index] = server;
            updated++;
            appliedServerIds.add(server.id);
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveObligations(obligations, base: baseObligations);

      final assets = await phase5.loadAssets();
      final baseAssets = List<PersonalAsset>.of(assets);
      for (final row in rowsOf('personal_assets')) {
        try {
          final server = personalAssetFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = assets.indexWhere((a) => _sameRecord(a.id, server.id));
          if (index < 0) {
            assets.add(server);
            inserted++;
            appliedServerIds.add(server.id);
          } else if ((_conflictMillis(row) >= assets[index].updatedAtMillis ||
              server.updatedAtMillis >= assets[index].updatedAtMillis)) {
            assets[index] = server;
            updated++;
            appliedServerIds.add(server.id);
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveAssets(assets, base: baseAssets);

      // Journal entries merge last-write-wins on their
      // modification clock (audit F-12): a deal-link clear or
      // restore on the other device propagates instead of the
      // old add-only merge keeping the stale link forever.
      final journal = await phase5.loadJournal();
      final baseJournal = List<JournalEntry>.of(journal);
      for (final row in rowsOf('journal_entries')) {
        try {
          final server = journalEntryFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = journal.indexWhere(
            (e) => _sameRecord(e.id, server.id),
          );
          if (index < 0) {
            journal.add(server);
            inserted++;
            appliedServerIds.add(server.id);
          } else if (_conflictMillis(row) >= journal[index].updatedAtMillis ||
              (_conflictMillis(row) >= journal[index].updatedAtMillis ||
                  server.updatedAtMillis >= journal[index].updatedAtMillis)) {
            // Keep the local id form; take the server content.
            journal[index] = JournalEntry(
              id: journal[index].id,
              dateMillis: server.dateMillis,
              description: server.description,
              kind: server.kind,
              lines: server.lines,
              dealId: server.dealId,
              transactionId: server.transactionId,
              createdAtMillis: server.createdAtMillis,
              updatedAtMillis: server.updatedAtMillis,
            );
            updated++;
            appliedServerIds.add(server.id);
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveJournal(journal, base: baseJournal);

      // Reminders (R-352 parity): same last-write-wins rule.
      final reminders = await phase5.loadReminders();
      final baseReminders = List<Reminder>.of(reminders);
      for (final row in rowsOf('reminders')) {
        try {
          final server = reminderFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = reminders.indexWhere(
            (r) => _sameRecord(r.id, server.id),
          );
          if (index < 0) {
            reminders.add(server);
            inserted++;
            appliedServerIds.add(server.id);
          } else if ((_conflictMillis(row) >=
                  reminders[index].updatedAtMillis ||
              server.updatedAtMillis >= reminders[index].updatedAtMillis)) {
            reminders[index] = server;
            updated++;
            appliedServerIds.add(server.id);
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveReminders(reminders, base: baseReminders);

      // Trash rows: add what is missing, then apply deletions whose
      // trash is at least as new as the record itself.
      // F-30: local trash is dropped only against a VALID,
      // complete trash snapshot. A missing/non-list table or
      // any unparseable row means the snapshot cannot prove
      // the server restored/purged anything — keep local.
      final trashSnapshotValid = snapshot['phase5_trash'] is List;
      var trashRowsMalformed = false;
      final trash = await phase5.loadTrash();
      final baseTrash = List<TrashRecord>.of(trash);
      final serverTrash = <TrashRecord>[];
      for (final row in rowsOf('phase5_trash')) {
        try {
          final server = trashRecordFromServerRow(row);
          if (server.id.isEmpty || server.kind.isEmpty) {
            trashRowsMalformed = true;
            skipped++;
            continue;
          }
          serverTrash.add(server);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          if (trash.any((t) => _sameRecord(t.id, server.id))) {
            skipped++;
            continue;
          }
          trash.add(server);
          inserted++;
        } catch (_) {
          trashRowsMalformed = true;
          skipped++;
        }
      }
      // A local trash entry the full server snapshot no longer
      // carries was restored or purged on another device; drop it
      // locally too (audit L2). Entries still pending upload are
      // kept — the server has not seen them yet. Only against a
      // valid complete snapshot (F-30).
      if (trashSnapshotValid && !trashRowsMalformed) {
        trash.removeWhere(
          (t) =>
              !serverTrash.any((server) => _sameRecord(t.id, server.id)) &&
              !_hasPending(t.id) &&
              !_hasPending(syncUuidForLocalId(t.id)),
        );
      }
      await phase5.saveTrash(trash, base: baseTrash);
      // Apply the deletions, latest trash first, using the live
      // lists (they may have changed above).
      for (final record in serverTrash) {
        // Both id forms (audit Batch 1, item 7): the trash row
        // carries the ORIGINAL local id ('prop-...'), while an
        // outbox entry's entityId is that id's server uuid
        // (syncUuidForLocalId). Checking only the local form
        // never matched a pending entry, so a server trash row
        // could delete a record whose local edit had not
        // uploaded yet.
        if (_hasPending(record.entityId) ||
            _hasPending(syncUuidForLocalId(record.entityId))) {
          skipped++;
          continue;
        }
        final deletedNow = await _applyServerTrash(phase5, record);
        if (deletedNow) deleted++;
      }
    }

    final ledger = ledgerStore;
    if (ledger != null) {
      final counts =
          await _applyLedger(snapshot, rowsOf, ledger, appliedServerIds);
      inserted += counts.inserted;
      updated += counts.updated;
      skipped += counts.skipped;
    }

    // Echo suppression (audit F-16): record the exact payload
    // of every record this pull applied as server-confirmed,
    // so the parity pass does not re-upload pulled records.
    final queue = outbox;
    if (queue != null && appliedServerIds.isNotEmpty) {
      await _markAppliedConfirmed(appliedServerIds);
    }
    return PullApplyResult(
      inserted: inserted,
      updated: updated,
      deleted: deleted,
      skipped: skipped,
    );
  }

  /// Applies one server trash row: removes the referenced local
  /// record when the trash is at least as new as the record.
  /// Returns true when a record was removed.
  Future<bool> _applyServerTrash(Phase5Store phase5, TrashRecord record) async {
    final target = record.entityId;
    if (target.isEmpty) return false;
    final targetUuid = syncUuidForLocalId(target);
    // A record edited/restored after the trash was created is
    // newer than the deletion and survives it (audit F-12
    // tombstone clock, client side).
    int? localUpdated;
    String? localId;
    switch (record.kind) {
      case 'property':
        for (final v in await phase5.loadProperties()) {
          if (v.id == target || v.id == targetUuid) {
            localId = v.id;
            localUpdated = v.updatedAtMillis;
          }
        }
        break;
      case 'deal':
        for (final v in await phase5.loadDeals()) {
          if (v.id == target || v.id == targetUuid) {
            localId = v.id;
            localUpdated = v.updatedAtMillis;
          }
        }
        break;
      case 'obligation':
        for (final v in await phase5.loadObligations()) {
          if (v.id == target || v.id == targetUuid) {
            localId = v.id;
            localUpdated = v.updatedAtMillis;
          }
        }
        break;
      case 'asset':
        for (final v in await phase5.loadAssets()) {
          if (v.id == target || v.id == targetUuid) {
            localId = v.id;
            localUpdated = v.updatedAtMillis;
          }
        }
        break;
      case 'journal':
        for (final v in await phase5.loadJournal()) {
          if (v.id == target || v.id == targetUuid) {
            localId = v.id;
            localUpdated = v.updatedAtMillis;
          }
        }
        break;
      case 'reminder':
        for (final v in await phase5.loadReminders()) {
          if (v.id == target || v.id == targetUuid) {
            localId = v.id;
            localUpdated = v.updatedAtMillis;
          }
        }
        break;
      default:
        return false;
    }
    if (localId == null) return false;
    if (localUpdated != null && localUpdated > record.deletedAtMillis) {
      return false;
    }
    return phase5.removeRecordByKindAndId(record.kind, localId);
  }

  /// Records exact payloads of pull-applied records as
  /// server-confirmed (audit F-16 echo suppression).
  Future<void> _markAppliedConfirmed(Set<String> appliedServerIds) async {
    final queue = outbox;
    if (queue == null) return;
    final confirmed = <OutboxEntry>[];
    void consider(OutboxEntry Function() build) {
      try {
        final entry = build();
        if (appliedServerIds.contains(entry.entityId)) {
          confirmed.add(entry);
        }
      } catch (_) {}
    }

    final phase5 = phase5Store;
    if (phase5 != null) {
      for (final v in await phase5.loadProperties()) {
        consider(() => propertySyncEntry(v));
      }
      for (final v in await phase5.loadDeals()) {
        consider(() => dealSyncEntry(v));
      }
      for (final v in await phase5.loadObligations()) {
        consider(() => obligationSyncEntry(v));
      }
      for (final v in await phase5.loadAssets()) {
        consider(() => personalAssetSyncEntry(v));
      }
      for (final v in await phase5.loadJournal()) {
        consider(() => journalEntrySyncEntry(v));
      }
      for (final v in await phase5.loadTrash()) {
        consider(() => trashRecordSyncEntry(v));
      }
      for (final v in await phase5.loadReminders()) {
        consider(() => reminderSyncEntry(v));
      }
    }
    final ledger = ledgerStore;
    if (ledger != null) {
      for (final v in await ledger.loadAccounts()) {
        consider(() => bankAccountOutboxEntry(v));
      }
      for (final v in await ledger.loadDocuments()) {
        consider(() => transactionOutboxEntry(v));
      }
    }
    queue.markPayloadsConfirmed(confirmed);
  }

  /// Merges bank accounts and transactions into the ledger.
  /// Returns how many rows were inserted, updated and skipped.
  Future<({int inserted, int updated, int skipped})> _applyLedger(
    Map<String, dynamic> snapshot,
    List<Map<String, dynamic>> Function(String key) rowsOf,
    LedgerStore ledger,
    Set<String> appliedServerIds,
  ) async {
    var inserted = 0;
    var updated = 0;
    var skipped = 0;

    final accounts = await ledger.loadAccounts();
    final documents = await ledger.loadDocuments();
    // The state the merge started from, for the three-way
    // fresh merge at save time (see [_preserveConcurrent]).
    // Elements are immutable values replaced in the lists, so a
    // shallow copy is a faithful base snapshot.
    final baseAccounts = List<BankAccount>.of(accounts);
    final baseDocuments = List<LedgerDocument>.of(documents);

    // Local account id for a server bank_account id: the account
    // whose stable uuid matches, or the server uuid itself (a
    // pulled account keeps it as its local id).
    String localAccountIdFor(String serverId) {
      for (final account in accounts) {
        if (syncUuidForLocalId(account.id) == serverId) {
          return account.id;
        }
      }
      return serverId;
    }

    // Bank accounts first, so transactions can link to them.
    for (final row in rowsOf('bank_accounts')) {
      try {
        final serverId = row['id'] as String? ?? '';
        if (serverId.isEmpty) {
          skipped++;
          continue;
        }
        if (_hasPending(serverId)) {
          skipped++;
          continue;
        }
        final balance = (row['balance_rial'] as num?)?.toInt() ?? 0;
        final last4 = row['account_number_last4'] as String?;
        // Full identifiers (R-353). Older server rows have no
        // such columns: they read as empty and the last-4 tail
        // remains the fallback identity, exactly as before.
        final remoteCard = row['card_number'] as String? ?? '';
        final remoteAccount = row['account_number'] as String? ?? '';
        final remoteSheba = row['sheba'] as String? ?? '';
        final identifiersMillis = _millis(
          row['identifiers_updated_at'] as String?,
        );
        // Details clock (audit F-17): present only on rows a
        // current client wrote. It decides rename/clear
        // propagation; rows without it (v1.9.12 era) keep the
        // empty-never-clobbers protection.
        final detailsMillis = _millis(row['details_updated_at'] as String?);
        final hasDetailsClock = row['details_updated_at'] is String;
        final balanceMillis = _millis(row['balance_updated_at'] as String?);
        final lastSmsMillis = _millisOrNull(row['last_sms_at'] as String?);
        final index = accounts.indexWhere(
          (a) => syncUuidForLocalId(a.id) == serverId || a.id == serverId,
        );
        if (index < 0) {
          accounts.add(
            BankAccount(
              bankName: row['bank_name'] as String? ?? '',
              cardNumber: remoteCard,
              accountNumber: remoteAccount.isNotEmpty
                  ? remoteAccount
                  : (remoteCard.isEmpty ? (last4 ?? '') : ''),
              iban: remoteSheba,
              balanceRial: balance,
              holderName: row['holder_name'] as String? ?? '',
              expiry: row['expiry'] as String? ?? '',
              lowBalanceThresholdRial:
                  (row['low_balance_threshold_rial'] as num?)?.toInt(),
              id: serverId,
              // Routing identity syncs (audit F-17): a pulled
              // account routes SMS by clue exactly like the
              // device that created it.
              sender: row['sender'] as String? ?? '',
              accountClue: row['account_clue'] as String? ?? '',
              ledgerAccountId: row['ledger_account_id'] as String? ?? '',
              createdAtMillis: _millis(row['created_at'] as String?) > 0
                  ? _millis(row['created_at'] as String?)
                  : DateTime.now().millisecondsSinceEpoch,
              lastSmsDateMillis: lastSmsMillis,
              updatedAtMillis:
                  detailsMillis > 0 ? detailsMillis : identifiersMillis,
              balanceUpdatedAtMillis: balanceMillis,
            ),
          );
          inserted++;
          appliedServerIds.add(serverId);
        } else {
          final current = accounts[index];
          // Details merge by clock (audit F-17): a rename on
          // Windows reaches the phone, and a deliberate clear
          // (empty holder/expiry, null threshold, emptied
          // identifier) propagates when the remote details
          // clock is present and at least the local one. An
          // older remote snapshot, or a clockless v1.9.12 row,
          // can fill empty local fields but never clear or
          // revert a local value.
          final detailsWin =
              hasDetailsClock && detailsMillis >= current.updatedAtMillis;
          String mergeDetail(String local, String remote) {
            if (detailsWin) return remote;
            return local.isNotEmpty ? local : remote;
          }

          String mergeIdentifier(String local, String remote) {
            if (detailsWin && remote.isEmpty) return '';
            return mergeBankIdentifier(
              local: local,
              remote: remote,
              localUpdatedMillis: current.updatedAtMillis,
              remoteUpdatedMillis:
                  detailsMillis > 0 ? detailsMillis : identifiersMillis,
            );
          }

          var mergedCard = mergeIdentifier(current.cardNumber, remoteCard);
          var mergedAccount =
              mergeIdentifier(current.accountNumber, remoteAccount);
          final mergedSheba = mergeIdentifier(current.iban, remoteSheba);
          bool isTailOf(String tail, String full) {
            final tailDigits =
                normalizeBankIdentifier(tail).replaceAll(RegExp(r'\D'), '');
            final fullDigits =
                normalizeBankIdentifier(full).replaceAll(RegExp(r'\D'), '');
            return tailDigits.isNotEmpty &&
                tailDigits.length <= 4 &&
                fullDigits.length > 4 &&
                fullDigits.endsWith(tailDigits);
          }

          if (!detailsWin && isTailOf(mergedAccount, mergedCard)) {
            mergedAccount = '';
          }
          if (!detailsWin && isTailOf(mergedCard, mergedAccount)) {
            mergedCard = '';
          }
          // Balance by its own clock (audit F-17): a strictly
          // older server balance never overwrites a newer
          // local one. A clockless server balance (v1.9.12
          // upload) still applies — a pending local upload
          // already skipped this account above.
          final balanceWin =
              balanceMillis == 0 || balanceMillis >= current.balanceClockMillis;
          final remoteThreshold =
              (row['low_balance_threshold_rial'] as num?)?.toInt();
          final mergedLastSms = lastSmsMillis != null &&
                  (current.lastSmsDateMillis == null ||
                      lastSmsMillis > current.lastSmsDateMillis!)
              ? lastSmsMillis
              : current.lastSmsDateMillis;
          accounts[index] = current
              .withCachedBalanceRial(
                balanceWin ? balance : current.balanceRial,
                lastSmsDateMillis: mergedLastSms,
                balanceUpdatedAtMillis: balanceWin && balanceMillis > 0
                    ? balanceMillis
                    : current.balanceUpdatedAtMillis,
              )
              .copyWith(
                bankName: detailsWin
                    ? (row['bank_name'] as String? ?? current.bankName)
                    : mergeDetail(
                        current.bankName,
                        row['bank_name'] as String? ?? '',
                      ),
                cardNumber: mergedCard,
                accountNumber: mergedAccount,
                iban: mergedSheba,
                holderName: mergeDetail(
                  current.holderName,
                  row['holder_name'] as String? ?? '',
                ),
                expiry: mergeDetail(
                  current.expiry,
                  row['expiry'] as String? ?? '',
                ),
                sender:
                    mergeDetail(current.sender, row['sender'] as String? ?? ''),
                accountClue: mergeDetail(
                  current.accountClue,
                  row['account_clue'] as String? ?? '',
                ),
                ledgerAccountId: mergeDetail(
                  current.ledgerAccountId,
                  row['ledger_account_id'] as String? ?? '',
                ),
                updatedAtMillis:
                    detailsWin ? detailsMillis : current.updatedAtMillis,
                lowBalanceThresholdRial: detailsWin
                    ? remoteThreshold
                    : (remoteThreshold ?? current.lowBalanceThresholdRial),
                clearLowBalanceThreshold: detailsWin && remoteThreshold == null,
              );
          updated++;
          appliedServerIds.add(serverId);
        }
      } catch (_) {
        skipped++;
      }
    }

    // Transactions: the money columns are immutable once
    // posted, matched by sms_hash (the local document id); the
    // reason metadata (R-352) merges last-write-wins on
    // metadata_updated_at, so a reason recorded on the phone
    // appears on Windows and vice versa. A pending outbox entry
    // still wins: the local edit has not uploaded yet.
    // Link ids arrive as the linked entity's server uuid; map
    // them back to this device's local id when the entity is
    // known here (a pulled entity keeps the uuid as its local
    // id, so the uuid itself is the fallback).
    final entityLocalIds = <String, String>{};
    final phase5 = phase5Store;
    if (phase5 != null) {
      for (final file in await phase5.loadProperties()) {
        entityLocalIds[syncUuidForLocalId(file.id)] = file.id;
      }
      for (final deal in await phase5.loadDeals()) {
        entityLocalIds[syncUuidForLocalId(deal.id)] = deal.id;
      }
      for (final obligation in await phase5.loadObligations()) {
        entityLocalIds[syncUuidForLocalId(obligation.id)] = obligation.id;
      }
    }
    String localEntityId(Object? serverValue) {
      final value = serverValue as String? ?? '';
      if (value.isEmpty) return '';
      return entityLocalIds[value] ?? value;
    }

    for (final row in rowsOf('transactions')) {
      try {
        final smsHash = row['sms_hash'] as String?;
        final serverId = row['id'] as String? ?? '';
        if (smsHash == null || smsHash.isEmpty) {
          skipped++;
          continue;
        }
        if (_hasPending(serverId) || _hasPending(smsHash)) {
          skipped++;
          continue;
        }
        final metadataMillis = _millis(row['metadata_updated_at'] as String?);
        final docKind = row['kind'] as String? ?? 'transaction';
        var index = documents.indexWhere((d) => d.id == smsHash);
        if (index < 0 && docKind == 'opening') {
          // One opening document per account (audit F-17): the
          // same opening may carry a different deterministic id
          // on the device that created the account vs a pulled
          // uuid account — merge into the existing opening
          // instead of double-counting the opening balance.
          final serverAccountId = row['bank_account_id'] as String? ?? '';
          final localId = localAccountIdFor(serverAccountId);
          index = documents.indexWhere(
            (d) => d.kind == 'opening' && d.accountId == localId,
          );
        }
        if (index >= 0) {
          final local = documents[index];
          if (metadataMillis == 0 || metadataMillis < local.updatedAtMillis) {
            skipped++;
            continue;
          }
          documents[index] = local.copyWith(
            // Opening/adjustment amount is the money column
            // that may legitimately be corrected by a newer
            // metadata clock; transaction amounts never move.
            amountRial: docKind == 'transaction'
                ? local.amountRial
                : ((row['amount_rial'] as num?)?.toInt() ?? local.amountRial),
            kind: docKind,
            reason: row['reason'] as String? ?? '',
            reasonKind: row['reason_kind'] as String? ?? '',
            reasonPersonName: row['reason_person_name'] as String? ?? '',
            reasonPersonId: row['reason_person_id'] as String? ?? '',
            reasonRequested: row['reason_requested'] as bool?,
            relatedTransactionId:
                row['related_transaction_id'] as String? ?? '',
            propertyId: localEntityId(row['property_id']),
            dealId: localEntityId(row['deal_id']),
            dueId: localEntityId(row['due_id']),
            isOwnTransfer: row['is_own_transfer'] as bool? ?? false,
            rejected: row['rejected'] as bool? ?? false,
            source: row['source'] as String? ?? local.source,
            updatedAtMillis: metadataMillis,
          );
          updated++;
          appliedServerIds.add(serverId);
          continue;
        }
        final occurred = _millis(row['occurred_at'] as String?);
        final serverAccountId = row['bank_account_id'] as String? ?? '';
        documents.add(
          LedgerDocument(
            id: smsHash,
            accountId: localAccountIdFor(serverAccountId),
            kind: docKind,
            amountRial: (row['amount_rial'] as num?)?.toInt() ?? 0,
            statedBalanceRial: (row['balance_rial'] as num?)?.toInt(),
            smsDateMillis: occurred == 0 ? null : occurred,
            description: row['description'] as String? ?? '',
            createdAtMillis: occurred,
            updatedAtMillis: metadataMillis == 0 ? occurred : metadataMillis,
            reason: row['reason'] as String? ?? '',
            source: row['source'] as String? ?? 'sms',
            isOwnTransfer: row['is_own_transfer'] as bool? ?? false,
            dueId: localEntityId(row['due_id']),
            dealId: localEntityId(row['deal_id']),
            rejected: row['rejected'] as bool? ?? false,
            reasonKind: row['reason_kind'] as String? ?? '',
            reasonPersonName: row['reason_person_name'] as String? ?? '',
            reasonPersonId: row['reason_person_id'] as String? ?? '',
            reasonRequested: row['reason_requested'] as bool?,
            relatedTransactionId:
                row['related_transaction_id'] as String? ?? '',
            propertyId: localEntityId(row['property_id']),
          ),
        );
        inserted++;
        appliedServerIds.add(serverId);
      } catch (_) {
        skipped++;
      }
    }

    // Never save the stale lists unconditionally (audit Batch
    // 1, item 4): re-read what is stored NOW and preserve any
    // write that landed while this merge ran — in this isolate
    // the StoreWriteLock already serialises those writes behind
    // the pull, but the background SMS engine is a separate
    // isolate and cannot take the lock, so its transaction (and
    // the account balance it moved) is preserved here instead
    // of being overwritten by the pull's older copy.
    // Each list is re-read immediately before its own save, so
    // the window a cross-isolate write could still slip
    // through is only the save call itself — whole-list
    // storage offers no cross-isolate atomicity beyond that.
    await ledger.saveAccounts(
      mergeConcurrent: true,
      _preserveConcurrent<BankAccount>(
        base: baseAccounts,
        merged: accounts,
        fresh: await ledger.loadAccounts(),
        idOf: (a) => a.id,
        updatedOf: (a) => a.updatedAtMillis,
        jsonOf: (a) => a.toJson(),
      ),
    );
    await ledger.saveDocuments(
      mergeConcurrent: true,
      _preserveConcurrent<LedgerDocument>(
        base: baseDocuments,
        merged: documents,
        fresh: await ledger.loadDocuments(),
        idOf: (d) => d.id,
        updatedOf: (d) => d.updatedAtMillis,
        jsonOf: (d) => d.toJson(),
      ),
    );
    return (inserted: inserted, updated: updated, skipped: skipped);
  }

  /// Three-way merge of one pulled list with the list stored
  /// right now: [base] is what the pull loaded, [merged] is
  /// base + the server rows, [fresh] is what a concurrent
  /// writer (the background SMS engine's isolate, which cannot
  /// take the StoreWriteLock) may have saved in between.
  ///
  /// - A record only in [fresh] is a concurrent addition: kept.
  /// - A record changed only in [fresh] keeps the fresh copy;
  ///   changed only in [merged] keeps the pulled copy.
  /// - A record changed in both keeps the newer
  ///   [updatedOf] copy, ties to the fresh (local) copy: a
  ///   reason recorded during the pull, or a balance a
  ///   background SMS just moved, is never silently reverted
  ///   by the pull's older view.
  /// - A record deleted in [fresh] and unchanged by the pull
  ///   stays deleted; a record the pull inserted or changed is
  ///   kept even when [fresh] does not have it.
  static List<T> _preserveConcurrent<T>({
    required List<T> base,
    required List<T> merged,
    required List<T> fresh,
    required String Function(T) idOf,
    required int Function(T) updatedOf,
    required Map<String, dynamic> Function(T) jsonOf,
  }) {
    String signature(T value) => jsonEncode(jsonOf(value));
    final baseById = {for (final v in base) idOf(v): v};
    final mergedIds = {for (final v in merged) idOf(v)};
    final freshById = {for (final v in fresh) idOf(v): v};
    final result = <T>[];
    for (final pulled in merged) {
      final id = idOf(pulled);
      final baseValue = baseById[id];
      final freshValue = freshById[id];
      if (freshValue == null) {
        if (baseValue != null && signature(pulled) == signature(baseValue)) {
          // Deleted concurrently and the pull did not change
          // it: respect the deletion.
          continue;
        }
        result.add(pulled);
        continue;
      }
      if (baseValue == null) {
        // Inserted by the pull and also present fresh (the same
        // record created concurrently): newer copy wins.
        result.add(
          updatedOf(freshValue) > updatedOf(pulled) ? freshValue : pulled,
        );
        continue;
      }
      final freshChanged = signature(freshValue) != signature(baseValue);
      final pulledChanged = signature(pulled) != signature(baseValue);
      if (!freshChanged) {
        result.add(pulled);
      } else if (!pulledChanged) {
        result.add(freshValue);
      } else {
        result.add(
          updatedOf(freshValue) >= updatedOf(pulled) ? freshValue : pulled,
        );
      }
    }
    for (final freshValue in fresh) {
      final id = idOf(freshValue);
      if (mergedIds.contains(id) || baseById.containsKey(id)) {
        continue;
      }
      // A concurrent addition the pull never saw: keep it.
      result.add(freshValue);
    }
    return result;
  }

  /// Pulls once: fetches every page and applies the merged
  /// snapshot. Returns the apply result, or null when the fetch
  /// failed (offline or server error) — the app keeps working
  /// offline and tries again later. Never throws.
  Future<PullApplyResult?> pullOnce() async {
    final epoch = DataEpoch.capture();
    try {
      final snapshot = await fetchAllPages();
      // F-14: fetched before a wipe, applying after it would
      // re-insert the wiped snapshot locally (and parity would
      // re-upload it after re-registration). Discard it.
      if (!DataEpoch.isCurrent(epoch)) return null;
      return await applySnapshot(snapshot, epoch: epoch);
    } catch (_) {
      return null;
    }
  }
}
