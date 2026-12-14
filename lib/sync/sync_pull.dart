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
// - Otherwise last-write-wins by updated_at: the server row applies
//   when its updated_at is at least the local one; a missing local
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
//
// Pure Dart apart from the Edge Function invoker, which is
// injectable so tests can fake the server (test/phase6_sync_test.dart).
library;

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/bank_identifiers.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/phase5_payloads.dart';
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
    ownerPhone: row['owner_phone'] as String? ?? '',
    description: row['description'] as String? ?? '',
    status: row['status'] as String? ?? 'available',
    photoUrls: _stringList(row['photo_urls']),
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?),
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
    sellerName: row['seller_name'] as String? ?? '',
    notes: row['notes'] as String? ?? '',
    status: row['status'] as String? ?? 'active',
    receipts: ((row['receipts'] as List?) ?? const [])
        .map(
          (e) => CommissionReceipt.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList(),
    completedAtMillis: _millisOrNull(row['completed_at'] as String?),
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?),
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
    dealId: row['deal_id'] as String? ?? '',
    status: row['status'] as String? ?? 'pending',
    notes: notes,
    chequeNumber: row['cheque_number'] as String? ?? '',
    bankName: row['bank_name'] as String? ?? '',
    installmentCount: (row['installment_count'] as num?)?.toInt() ?? 0,
    settlements: ((row['settlements'] as List?) ?? const [])
        .map(
          (e) => SettlementRecord.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList(),
    direction: direction,
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?),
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
    updatedAtMillis: _millis(row['updated_at'] as String?),
  );
}

JournalEntry journalEntryFromServerRow(Map<String, dynamic> row) {
  return JournalEntry(
    id: row['id'] as String? ?? '',
    dateMillis: _millis(row['date'] as String?),
    description: row['description'] as String? ?? '',
    kind: row['kind'] as String? ?? 'expense',
    lines: ((row['lines'] as List?) ?? const [])
        .map(
          (e) => JournalLine.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList(),
    dealId: row['deal_id'] as String? ?? '',
    createdAtMillis: _millis(row['created_at'] as String?),
  );
}

Reminder reminderFromServerRow(Map<String, dynamic> row) {
  return Reminder(
    id: row['id'] as String? ?? '',
    title: row['title'] as String? ?? '',
    dueDateMillis: _millis(row['due_date'] as String?),
    done: row['done'] as bool? ?? false,
    createdAtMillis: _millis(row['created_at'] as String?),
    updatedAtMillis: _millis(row['updated_at'] as String?),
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
      var anyHasMore = false;
      final next = <String, Map<String, dynamic>?>{};
      for (final table in pageTables) {
        final pageObject = raw[table];
        if (pageObject is! Map<String, dynamic>) continue;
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
    Map<String, dynamic> snapshot,
  ) async {
    var inserted = 0;
    var updated = 0;
    var deleted = 0;
    var skipped = 0;

    List<Map<String, dynamic>> rowsOf(String key) {
      final value = snapshot[key];
      if (value is! List) return const [];
      return value.whereType<Map<String, dynamic>>().toList();
    }

    final phase5 = phase5Store;
    if (phase5 != null) {
      // Properties: last-write-wins, keeping local photo files.
      final properties = await phase5.loadProperties();
      for (final row in rowsOf('properties')) {
        try {
          final server = propertyFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index =
              properties.indexWhere((p) => _sameRecord(p.id, server.id));
          if (index < 0) {
            properties.add(server);
            inserted++;
          } else if (server.updatedAtMillis >=
              properties[index].updatedAtMillis) {
            properties[index] = server.copyWith(
              photoPaths: properties[index].photoPaths,
            );
            updated++;
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveProperties(properties);

      // Deals, obligations, personal assets: same rule.
      final deals = await phase5.loadDeals();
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
          } else if (server.updatedAtMillis >= deals[index].updatedAtMillis) {
            deals[index] = server;
            updated++;
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveDeals(deals);

      final obligations = await phase5.loadObligations();
      for (final row in rowsOf('obligations')) {
        try {
          final server = obligationFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index =
              obligations.indexWhere((o) => _sameRecord(o.id, server.id));
          if (index < 0) {
            obligations.add(server);
            inserted++;
          } else if (server.updatedAtMillis >=
              obligations[index].updatedAtMillis) {
            obligations[index] = server;
            updated++;
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveObligations(obligations);

      final assets = await phase5.loadAssets();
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
          } else if (server.updatedAtMillis >= assets[index].updatedAtMillis) {
            assets[index] = server;
            updated++;
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveAssets(assets);

      // Journal entries never change: add only what is missing.
      final journal = await phase5.loadJournal();
      for (final row in rowsOf('journal_entries')) {
        try {
          final server = journalEntryFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          if (journal.any((e) => _sameRecord(e.id, server.id))) {
            skipped++;
            continue;
          }
          journal.add(server);
          inserted++;
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveJournal(journal);

      // Reminders (R-352 parity): same last-write-wins rule.
      final reminders = await phase5.loadReminders();
      for (final row in rowsOf('reminders')) {
        try {
          final server = reminderFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index =
              reminders.indexWhere((r) => _sameRecord(r.id, server.id));
          if (index < 0) {
            reminders.add(server);
            inserted++;
          } else if (server.updatedAtMillis >=
              reminders[index].updatedAtMillis) {
            reminders[index] = server;
            updated++;
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.saveReminders(reminders);

      // Trash rows: add what is missing, then apply deletions whose
      // trash is at least as new as the record itself.
      final trash = await phase5.loadTrash();
      final serverTrash = <TrashRecord>[];
      for (final row in rowsOf('phase5_trash')) {
        try {
          final server = trashRecordFromServerRow(row);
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
          skipped++;
        }
      }
      await phase5.saveTrash(trash);
      // Apply the deletions, latest trash first, using the live
      // lists (they may have changed above).
      for (final record in serverTrash) {
        if (_hasPending(record.entityId)) {
          skipped++;
          continue;
        }
        final deletedNow = await _applyServerTrash(phase5, record);
        if (deletedNow) deleted++;
      }
    }

    final ledger = ledgerStore;
    if (ledger != null) {
      final counts = await _applyLedger(snapshot, rowsOf, ledger);
      inserted += counts.inserted;
      updated += counts.updated;
      skipped += counts.skipped;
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
  Future<bool> _applyServerTrash(
    Phase5Store phase5,
    TrashRecord record,
  ) async {
    // The entity id in a trash row is the ORIGINAL local id
    // ('prop-...'), not the server uuid, so match it directly and
    // also through the uuid mapping (a pulled record keeps the
    // server uuid as its local id).
    final target = record.entityId;
    if (target.isEmpty) return false;
    final targetUuid = syncUuidForLocalId(target);
    bool matches(String id) => id == target || id == targetUuid;
    switch (record.kind) {
      case 'property':
        {
          final list = await phase5.loadProperties();
          final index = list.indexWhere((p) => matches(p.id));
          if (index < 0) return false;
          if (list[index].updatedAtMillis > record.deletedAtMillis) {
            return false;
          }
          list.removeAt(index);
          await phase5.saveProperties(list);
          return true;
        }
      case 'deal':
        {
          final list = await phase5.loadDeals();
          final index = list.indexWhere((d) => matches(d.id));
          if (index < 0) return false;
          if (list[index].updatedAtMillis > record.deletedAtMillis) {
            return false;
          }
          list.removeAt(index);
          await phase5.saveDeals(list);
          return true;
        }
      case 'obligation':
        {
          final list = await phase5.loadObligations();
          final index = list.indexWhere((o) => matches(o.id));
          if (index < 0) return false;
          if (list[index].updatedAtMillis > record.deletedAtMillis) {
            return false;
          }
          list.removeAt(index);
          await phase5.saveObligations(list);
          return true;
        }
      case 'asset':
        {
          final list = await phase5.loadAssets();
          final index = list.indexWhere((a) => matches(a.id));
          if (index < 0) return false;
          if (list[index].updatedAtMillis > record.deletedAtMillis) {
            return false;
          }
          list.removeAt(index);
          await phase5.saveAssets(list);
          return true;
        }
      case 'journal':
        {
          final list = await phase5.loadJournal();
          final index = list.indexWhere((e) => matches(e.id));
          if (index < 0) return false;
          list.removeAt(index);
          await phase5.saveJournal(list);
          return true;
        }
    }
    return false;
  }

  /// Merges bank accounts and transactions into the ledger.
  /// Returns how many rows were inserted, updated and skipped.
  Future<({int inserted, int updated, int skipped})> _applyLedger(
    Map<String, dynamic> snapshot,
    List<Map<String, dynamic>> Function(String key) rowsOf,
    LedgerStore ledger,
  ) async {
    var inserted = 0;
    var updated = 0;
    var skipped = 0;

    final accounts = await ledger.loadAccounts();
    final documents = await ledger.loadDocuments();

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
        final identifiersMillis =
            _millis(row['identifiers_updated_at'] as String?);
        final index = accounts.indexWhere(
          (a) => syncUuidForLocalId(a.id) == serverId || a.id == serverId,
        );
        if (index < 0) {
          accounts.add(
            BankAccount(
              bankName: row['bank_name'] as String? ?? '',
              cardNumber: remoteCard,
              // The last-4 tail is stored as the account number
              // only when no fuller identifier exists; once a
              // full card/account number is known, the tail must
              // not pose as the account number.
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
              createdAtMillis: DateTime.now().millisecondsSinceEpoch,
              updatedAtMillis: identifiersMillis,
            ),
          );
          inserted++;
        } else {
          // The server balance is the uploading device's ledger
          // sum; the pulled transactions below rebuild the same
          // sum here, so the cached copy is set to it.
          // BankAccount.copyWith has no balance parameter (the
          // balance is a cached ledger sum), so rebuild the
          // account with the server balance.
          final current = accounts[index];
          var mergedCard = mergeBankIdentifier(
            local: current.cardNumber,
            remote: remoteCard,
            localUpdatedMillis: current.updatedAtMillis,
            remoteUpdatedMillis: identifiersMillis,
          );
          var mergedAccount = mergeBankIdentifier(
            local: current.accountNumber,
            remote: remoteAccount,
            localUpdatedMillis: current.updatedAtMillis,
            remoteUpdatedMillis: identifiersMillis,
          );
          final mergedSheba = mergeBankIdentifier(
            local: current.iban,
            remote: remoteSheba,
            localUpdatedMillis: current.updatedAtMillis,
            remoteUpdatedMillis: identifiersMillis,
          );
          // A last-4 tail parked in one field by an older pull
          // is not that field's number once the other field's
          // full number (ending in the same tail) is known.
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

          if (isTailOf(mergedAccount, mergedCard)) {
            mergedAccount = '';
          }
          if (isTailOf(mergedCard, mergedAccount)) {
            mergedCard = '';
          }
          final identifiersChanged = normalizeBankIdentifier(mergedCard) !=
                  normalizeBankIdentifier(current.cardNumber) ||
              normalizeBankIdentifier(mergedAccount) !=
                  normalizeBankIdentifier(current.accountNumber) ||
              normalizeBankIdentifier(mergedSheba) !=
                  normalizeBankIdentifier(current.iban);
          accounts[index] = BankAccount(
            bankName: current.bankName.isNotEmpty
                ? current.bankName
                : (row['bank_name'] as String? ?? ''),
            cardNumber: mergedCard,
            accountNumber: mergedAccount,
            iban: mergedSheba,
            balanceRial: balance,
            holderName: current.holderName.isNotEmpty
                ? current.holderName
                : (row['holder_name'] as String? ?? ''),
            expiry: (row['expiry'] as String? ?? '').isNotEmpty
                ? row['expiry'] as String
                : current.expiry,
            id: current.id,
            sender: current.sender,
            accountClue: current.accountClue,
            ledgerAccountId: current.ledgerAccountId,
            createdAtMillis: current.createdAtMillis,
            lastSmsDateMillis: current.lastSmsDateMillis,
            updatedAtMillis: identifiersChanged &&
                    identifiersMillis > current.updatedAtMillis
                ? identifiersMillis
                : current.updatedAtMillis,
            lowBalanceThresholdRial:
                (row['low_balance_threshold_rial'] as num?)?.toInt() ??
                    current.lowBalanceThresholdRial,
          );
          updated++;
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
        final index = documents.indexWhere((d) => d.id == smsHash);
        if (index >= 0) {
          final local = documents[index];
          if (metadataMillis == 0 || metadataMillis < local.updatedAtMillis) {
            skipped++;
            continue;
          }
          documents[index] = local.copyWith(
            reason: row['reason'] as String? ?? '',
            reasonKind: row['reason_kind'] as String? ?? '',
            reasonPersonName: row['reason_person_name'] as String? ?? '',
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
          continue;
        }
        final occurred = _millis(row['occurred_at'] as String?);
        final serverAccountId = row['bank_account_id'] as String? ?? '';
        documents.add(
          LedgerDocument(
            id: smsHash,
            accountId: localAccountIdFor(serverAccountId),
            kind: 'transaction',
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
            relatedTransactionId:
                row['related_transaction_id'] as String? ?? '',
            propertyId: localEntityId(row['property_id']),
          ),
        );
        inserted++;
      } catch (_) {
        skipped++;
      }
    }

    await ledger.saveAccounts(accounts);
    await ledger.saveDocuments(documents);
    return (inserted: inserted, updated: updated, skipped: skipped);
  }

  /// Pulls once: fetches every page and applies the merged
  /// snapshot. Returns the apply result, or null when the fetch
  /// failed (offline or server error) — the app keeps working
  /// offline and tries again later. Never throws.
  Future<PullApplyResult?> pullOnce() async {
    try {
      final snapshot = await fetchAllPages();
      return await applySnapshot(snapshot);
    } catch (_) {
      return null;
    }
  }
}
