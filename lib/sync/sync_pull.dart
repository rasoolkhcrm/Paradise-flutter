// Sync pull — download the server state to this device (R-017,
// D-029).
//
// The Android phone is the SMS source; Windows sees the same data
// through Supabase. The pull is the Windows half: after connecting
// (and after every outbox upload) the app asks the `sync-pull` Edge
// Function for a full snapshot of the server tables and merges it
// into the local stores, so a Windows install shows the properties,
// deals, transactions and balances the phone uploaded.
//
// The anon key cannot read the tables directly (RLS, no permissive
// policies, D-010), so the read goes through the Edge Function,
// which reads with the service_role key. The function returns a
// full snapshot; the tables are small (one owner's data) and a full
// snapshot is simpler and safer than incremental cursors.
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
// - Transactions are immutable once posted: a pulled transaction is
//   added when its sms_hash is unknown locally, never overwritten.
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
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/edge_functions.dart';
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

Person personFromServerRow(Map<String, dynamic> row) {
  return Person(
    id: row['id'] as String? ?? '',
    name: row['name'] as String? ?? '',
    phone: row['phone'] as String? ?? '',
    role: row['role'] as String? ?? '',
    notes: row['notes'] as String? ?? '',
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
    totalCommissionRial:
        (row['total_commission_rial'] as num?)?.toInt() ?? 0,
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
    notes: row['notes'] as String? ?? '',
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
    estimatedSalePriceRial:
        (row['estimated_sale_price_rial'] as num?)?.toInt(),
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

  /// Fetches the server snapshot: one key per table, each a list of
  /// server rows. Throws when the function call fails.
  Future<Map<String, dynamic>> fetchSnapshot() async {
    return _invoke('sync-pull', {});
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
      return value
          .whereType<Map<String, dynamic>>()
          .toList();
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
          final index = properties.indexWhere((p) => _sameRecord(p.id, server.id));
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

      // People, deals, obligations, personal assets: same rule.
      final people = await phase5.loadPeople();
      for (final row in rowsOf('people')) {
        try {
          final server = personFromServerRow(row);
          if (_hasPending(server.id)) {
            skipped++;
            continue;
          }
          final index = people.indexWhere((p) => _sameRecord(p.id, server.id));
          if (index < 0) {
            people.add(server);
            inserted++;
          } else if (server.updatedAtMillis >=
              people[index].updatedAtMillis) {
            people[index] = server;
            updated++;
          } else {
            skipped++;
          }
        } catch (_) {
          skipped++;
        }
      }
      await phase5.savePeople(people);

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
          } else if (server.updatedAtMillis >=
              deals[index].updatedAtMillis) {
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
          final index = obligations.indexWhere((o) => _sameRecord(o.id, server.id));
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
          } else if (server.updatedAtMillis >=
              assets[index].updatedAtMillis) {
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
      case 'property': {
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
      case 'person': {
        final list = await phase5.loadPeople();
        final index = list.indexWhere((p) => matches(p.id));
        if (index < 0) return false;
        if (list[index].updatedAtMillis > record.deletedAtMillis) {
          return false;
        }
        list.removeAt(index);
        await phase5.savePeople(list);
        return true;
      }
      case 'deal': {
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
      case 'obligation': {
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
      case 'asset': {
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
      case 'journal': {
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
        final index = accounts.indexWhere(
          (a) => syncUuidForLocalId(a.id) == serverId || a.id == serverId,
        );
        if (index < 0) {
          accounts.add(
            BankAccount(
              bankName: row['bank_name'] as String? ?? '',
              cardNumber: '',
              accountNumber: last4 ?? '',
              iban: '',
              balanceRial: balance,
              holderName: row['holder_name'] as String? ?? '',
              id: serverId,
              createdAtMillis:
                  DateTime.now().millisecondsSinceEpoch,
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
          accounts[index] = BankAccount(
            bankName: current.bankName,
            cardNumber: current.cardNumber,
            accountNumber: current.accountNumber,
            iban: current.iban,
            balanceRial: balance,
            holderName: current.holderName.isNotEmpty
                ? current.holderName
                : (row['holder_name'] as String? ?? ''),
            expiry: current.expiry,
            id: current.id,
            sender: current.sender,
            accountClue: current.accountClue,
            ledgerAccountId: current.ledgerAccountId,
            createdAtMillis: current.createdAtMillis,
            lastSmsDateMillis: current.lastSmsDateMillis,
            updatedAtMillis: current.updatedAtMillis,
            lowBalanceThresholdRial: current.lowBalanceThresholdRial,
          );
          updated++;
        }
      } catch (_) {
        skipped++;
      }
    }

    // Transactions: immutable once posted, matched by sms_hash
    // (the local document id).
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
        if (documents.any((d) => d.id == smsHash)) {
          skipped++;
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
            description: '',
            createdAtMillis: occurred,
            source: 'sms',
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

  /// Pulls once: fetches the snapshot and applies it. Returns the
  /// apply result, or null when the fetch failed (offline or server
  /// error) — the app keeps working offline and tries again later.
  /// Never throws.
  Future<PullApplyResult?> pullOnce() async {
    try {
      final snapshot = await fetchSnapshot();
      return await applySnapshot(snapshot);
    } catch (_) {
      return null;
    }
  }
}
