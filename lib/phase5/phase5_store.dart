// Phase 5 local store (R-015, R-016; old R-047).
//
// All Phase 5 records live on the device in SharedPreferences JSON
// lists, through the same [LedgerBackend] seam the ledger uses, so
// the store is unit-tested with [MemoryLedgerBackend] and the app
// works fully offline. Every write is also handed to the sync outbox
// through the optional [Phase5Store.onSyncEnqueue] hook (R-017,
// D-029): the caller upserts the entry into the shared outbox and
// notifies the upload scheduler, so the change uploads
// automatically when online and waits in the durable queue when
// offline. A delete enqueues two entries — the trash audit row and
// the removal of the server row — so the other device sees the
// deletion too.
//
// Deletion rule (old R-047): nothing is deleted outright. A delete
// moves the record into the trash list with its data and a reason;
// [purgeExpired] permanently removes trash older than one month.
// [restore] puts a trashed record back into its list.
library;

import 'dart:convert';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/accounting/store_write_lock.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_outbox.dart';

class Phase5Store {
  /// [onSyncEnqueue] is called with the outbox entry for every
  /// successful local change (R-017, D-029): the caller upserts the
  /// entry into the shared sync outbox and notifies the upload
  /// scheduler, so the change uploads automatically when online and
  /// waits in the durable queue when offline. Null in tests and
  /// anywhere sync is not wired; the store works fully offline
  /// either way. The hook never throws into the store: a failing
  /// hook is swallowed, so a sync problem can never lose a local
  /// write (the next snapshot re-enqueue rebuilds the queue).
  Phase5Store(this.backend, {this.onSyncEnqueue});

  // Every mutator below runs through the process-wide
  // StoreWriteLock: each list is one whole JSON value, so a
  // read-modify-write here racing the sync pull's save (or a
  // second store instance's edit) would otherwise clobber the
  // other write (audit Batch 1, item 4). The raw load*/save*
  // list methods stay unlocked: they are the building blocks
  // the locked passes (and the pull, which holds the lock for
  // its whole merge) compose.

  final LedgerBackend backend;
  final void Function(OutboxEntry entry)? onSyncEnqueue;

  /// Hands one entry to the sync hook. Never throws.
  void _enqueue(OutboxEntry entry) {
    try {
      onSyncEnqueue?.call(entry);
    } catch (_) {
      // A sync problem must never lose a local write.
    }
  }

  void _enqueueAll(List<OutboxEntry> entries) {
    for (final entry in entries) {
      _enqueue(entry);
    }
  }

  static const String propertiesKey = 'phase5_properties';

  /// LEGACY ONLY (owner removed the People section): no new person
  /// records are ever written. The key is kept so (a) the data wipe
  /// still clears old person data and (b) restore code can no longer
  /// resurrect it. Old trashed person records purge after 30 days
  /// like every trash row.
  static const String peopleKey = 'phase5_people';
  static const String dealsKey = 'phase5_deals';
  static const String obligationsKey = 'phase5_obligations';
  static const String assetsKey = 'phase5_assets';
  static const String journalKey = 'phase5_journal';
  static const String trashKey = 'phase5_trash';
  static const String remindersKey = 'phase5_reminders';

  // -- generic list helpers -------------------------------------------

  Future<List<Map<String, dynamic>>> _load(String key) => backend.loadList(key);

  Future<bool> _save(String key, List<Map<String, dynamic>> rows) =>
      backend.saveList(key, rows);

  static List<T> _parse<T>(
    String key,
    List<Map<String, dynamic>> rows,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    // F-43: one bad row is quarantined, never fatal to the list.
    return parseRowsQuarantining(key, rows, fromJson);
  }

  /// Merge-on-save for whole Phase 5 lists (audit F-15): the
  /// background isolate cannot take the StoreWriteLock, so a
  /// pass that loaded its list, then saves it whole, could
  /// overwrite a record the other isolate added/edited in
  /// between. With [base] (the pull) a three-way preserve
  /// runs; with [mergeConcurrent] a union merge keeps
  /// fresh-only records and the newer copy of shared ones;
  /// [removedIds] are excluded even when fresh still holds
  /// them, so a targeted delete/restore/purge saves through
  /// the merge without resurrecting its record. The plain
  /// form replaces the list wholesale (seeding/tests).
  Future<bool> _saveMerged<T>({
    required String key,
    required List<T> rows,
    required Future<List<T>> Function() load,
    required String Function(T) idOf,
    required int Function(T) updatedOf,
    required Map<String, dynamic> Function(T) toJson,
    List<T>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) async {
    var toSave = rows;
    if (base != null || mergeConcurrent) {
      try {
        final fresh = await load();
        toSave = base != null
            ? preserveConcurrentList<T>(
                base: base,
                merged: rows,
                fresh: fresh,
                idOf: idOf,
                updatedOf: updatedOf,
                signatureOf: (v) => jsonEncode(toJson(v)),
              )
            : mergeConcurrentList<T>(
                incoming: rows,
                fresh: fresh,
                idOf: idOf,
                updatedOf: updatedOf,
                removedIds: removedIds,
              );
        if (removedIds.isNotEmpty) {
          toSave = toSave.where((v) => !removedIds.contains(idOf(v))).toList();
        }
      } on CorruptStoreException {
        return false;
      }
    }
    return _save(key, toSave.map(toJson).toList());
  }

  // -- properties ------------------------------------------------------

  Future<List<PropertyFile>> loadProperties() async {
    return _parse(
        propertiesKey, await _load(propertiesKey), PropertyFile.fromJson);
  }

  Future<bool> saveProperties(
    List<PropertyFile> files, {
    List<PropertyFile>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<PropertyFile>(
      key: propertiesKey,
      rows: files,
      load: loadProperties,
      idOf: (v) => v.id,
      updatedOf: (v) => v.updatedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  Future<bool> upsertProperty(PropertyFile file) {
    return StoreWriteLock.run(() => _upsertPropertyLocked(file));
  }

  Future<bool> _upsertPropertyLocked(PropertyFile file) async {
    final files = await loadProperties();
    final index = files.indexWhere((f) => f.id == file.id);
    if (index >= 0) {
      files[index] = file;
    } else {
      files.add(file);
    }
    final saved = await saveProperties(files, mergeConcurrent: true);
    if (saved) _enqueue(propertySyncEntry(file));
    return saved;
  }

  // -- deals -----------------------------------------------------------

  Future<List<Deal>> loadDeals() async {
    return _parse(dealsKey, await _load(dealsKey), Deal.fromJson);
  }

  Future<bool> saveDeals(
    List<Deal> deals, {
    List<Deal>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<Deal>(
      key: dealsKey,
      rows: deals,
      load: loadDeals,
      idOf: (v) => v.id,
      updatedOf: (v) => v.updatedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  Future<bool> upsertDeal(Deal deal) {
    return StoreWriteLock.run(() => _upsertDealLocked(deal));
  }

  Future<bool> _upsertDealLocked(Deal deal) async {
    final deals = await loadDeals();
    final index = deals.indexWhere((d) => d.id == deal.id);
    if (index >= 0) {
      deals[index] = deal;
    } else {
      deals.add(deal);
    }
    final saved = await saveDeals(deals, mergeConcurrent: true);
    if (saved) _enqueue(dealSyncEntry(deal));
    return saved;
  }

  /// Creates a draft deal from an accepted SMS commission
  /// transaction (old R-102): the SMS amount becomes the total
  /// commission and its first receipt (kind 'bank', linked to the
  /// transaction), the deal stays 'draft' until the owner completes
  /// it on the Deals page. The file must be picked by the owner in
  /// the link flow — a deal without a file cannot sync (the server
  /// needs a property_id or null, and null means "no file yet",
  /// which the Deals page then asks for). Returns the created deal,
  /// or null when it could not be saved.
  Future<Deal?> createDraftDealFromSms({
    required String propertyId,
    required String propertyCode,
    required int amountRial,
    required int dateMillis,
    required String transactionId,
  }) {
    return StoreWriteLock.run(
      () => _createDraftDealFromSmsLocked(
        propertyId: propertyId,
        propertyCode: propertyCode,
        amountRial: amountRial,
        dateMillis: dateMillis,
        transactionId: transactionId,
      ),
    );
  }

  Future<Deal?> _createDraftDealFromSmsLocked({
    required String propertyId,
    required String propertyCode,
    required int amountRial,
    required int dateMillis,
    required String transactionId,
  }) async {
    if (amountRial <= 0) {
      return null;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final deal = Deal(
      id: newPhase5Id('deal'),
      propertyId: propertyId,
      propertyCode: propertyCode,
      kind: 'sell',
      finalPriceRial: 0,
      totalCommissionRial: amountRial,
      notes: 'Created from a bank SMS commission.',
      status: 'draft',
      receipts: [
        CommissionReceipt(
          id: newPhase5Id('rcpt'),
          amountRial: amountRial,
          dateMillis: dateMillis,
          kind: 'bank',
          transactionId: transactionId,
        ),
      ],
      createdAtMillis: now,
      updatedAtMillis: now,
    );
    final ok = await upsertDeal(deal);
    return ok ? deal : null;
  }

  // -- obligations ------------------------------------------------------

  Future<List<Obligation>> loadObligations() async {
    return _parse(
        obligationsKey, await _load(obligationsKey), Obligation.fromJson);
  }

  Future<bool> saveObligations(
    List<Obligation> obligations, {
    List<Obligation>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<Obligation>(
      key: obligationsKey,
      rows: obligations,
      load: loadObligations,
      idOf: (v) => v.id,
      updatedOf: (v) => v.updatedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  Future<bool> upsertObligation(Obligation obligation) {
    return StoreWriteLock.run(() => _upsertObligationLocked(obligation));
  }

  Future<bool> _upsertObligationLocked(Obligation obligation) async {
    final obligations = await loadObligations();
    final index = obligations.indexWhere((o) => o.id == obligation.id);
    if (index >= 0) {
      obligations[index] = obligation;
    } else {
      obligations.add(obligation);
    }
    final saved = await saveObligations(obligations, mergeConcurrent: true);
    if (saved) _enqueue(obligationSyncEntry(obligation));
    return saved;
  }

  // -- personal assets --------------------------------------------------

  Future<List<PersonalAsset>> loadAssets() async {
    return _parse(assetsKey, await _load(assetsKey), PersonalAsset.fromJson);
  }

  Future<bool> saveAssets(
    List<PersonalAsset> assets, {
    List<PersonalAsset>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<PersonalAsset>(
      key: assetsKey,
      rows: assets,
      load: loadAssets,
      idOf: (v) => v.id,
      updatedOf: (v) => v.updatedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  Future<bool> upsertAsset(PersonalAsset asset) {
    return StoreWriteLock.run(() => _upsertAssetLocked(asset));
  }

  Future<bool> _upsertAssetLocked(PersonalAsset asset) async {
    final assets = await loadAssets();
    final index = assets.indexWhere((a) => a.id == asset.id);
    if (index >= 0) {
      assets[index] = asset;
    } else {
      assets.add(asset);
    }
    final saved = await saveAssets(assets, mergeConcurrent: true);
    if (saved) _enqueue(personalAssetSyncEntry(asset));
    return saved;
  }

  // -- journal ----------------------------------------------------------

  Future<List<JournalEntry>> loadJournal() async {
    return _parse(journalKey, await _load(journalKey), JournalEntry.fromJson);
  }

  Future<bool> saveJournal(
    List<JournalEntry> entries, {
    List<JournalEntry>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<JournalEntry>(
      key: journalKey,
      rows: entries,
      load: loadJournal,
      idOf: (v) => v.id,
      updatedOf: (v) => v.updatedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  /// Adds a journal entry only when it is balanced; an unbalanced
  /// entry is refused and nothing is saved.
  Future<bool> addJournalEntry(JournalEntry entry) {
    return StoreWriteLock.run(() => _addJournalEntryLocked(entry));
  }

  Future<bool> _addJournalEntryLocked(JournalEntry entry) async {
    if (!entry.isBalanced) return false;
    final entries = await loadJournal();
    entries.add(entry);
    final saved = await saveJournal(entries, mergeConcurrent: true);
    if (saved) _enqueue(journalEntrySyncEntry(entry));
    return saved;
  }

  // -- reminders --------------------------------------------------------

  Future<List<Reminder>> loadReminders() async {
    return _parse(remindersKey, await _load(remindersKey), Reminder.fromJson);
  }

  Future<bool> saveReminders(
    List<Reminder> reminders, {
    List<Reminder>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<Reminder>(
      key: remindersKey,
      rows: reminders,
      load: loadReminders,
      idOf: (v) => v.id,
      updatedOf: (v) => v.updatedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  Future<bool> upsertReminder(Reminder reminder) {
    return StoreWriteLock.run(() => _upsertReminderLocked(reminder));
  }

  Future<bool> _upsertReminderLocked(Reminder reminder) async {
    // Stamp the modification time here (R-352): callers build a
    // fresh Reminder without one, and the sync merge needs a
    // real last-write-wins clock. Reminders sync like every
    // other visible record (owner parity rule).
    final stamped = reminder.copyWith(
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final reminders = await loadReminders();
    final index = reminders.indexWhere((r) => r.id == stamped.id);
    if (index >= 0) {
      reminders[index] = stamped;
    } else {
      reminders.add(stamped);
    }
    final saved = await saveReminders(reminders, mergeConcurrent: true);
    if (saved) _enqueue(reminderSyncEntry(stamped));
    return saved;
  }

  // -- trash (old R-047) -------------------------------------------------

  Future<List<TrashRecord>> loadTrash() async {
    return _parse(trashKey, await _load(trashKey), TrashRecord.fromJson);
  }

  Future<bool> saveTrash(
    List<TrashRecord> trash, {
    List<TrashRecord>? base,
    bool mergeConcurrent = false,
    Set<String> removedIds = const {},
  }) {
    return _saveMerged<TrashRecord>(
      key: trashKey,
      rows: trash,
      load: loadTrash,
      idOf: (v) => v.id,
      updatedOf: (v) => v.deletedAtMillis,
      toJson: (v) => v.toJson(),
      base: base,
      mergeConcurrent: mergeConcurrent,
      removedIds: removedIds,
    );
  }

  /// Moves a record into trash and returns the created trash
  /// record, or null when the trash could not be saved.
  Future<TrashRecord?> moveToTrash(
    String kind,
    String entityId,
    Map<String, dynamic> data,
    String reason,
  ) {
    return StoreWriteLock.run(
      () => _moveToTrashLocked(kind, entityId, data, reason),
    );
  }

  Future<TrashRecord?> _moveToTrashLocked(
    String kind,
    String entityId,
    Map<String, dynamic> data,
    String reason,
  ) async {
    final trash = await loadTrash();
    final record = TrashRecord(
      id: newPhase5Id('trash'),
      kind: kind,
      entityId: entityId,
      data: data,
      deletedAtMillis: DateTime.now().millisecondsSinceEpoch,
      reason: reason,
    );
    trash.add(record);
    if (!await saveTrash(trash, mergeConcurrent: true)) return null;
    return record;
  }

  /// Delete atomicity (audit F-30): the trash record is saved
  /// FIRST, then the record is removed; if the removal fails,
  /// the trash record is rolled back. The old order (record
  /// gone, then trash save) lost both when the trash save
  /// failed. Returns the trash record, or null on failure
  /// with the original record still in place.
  Future<TrashRecord?> _deleteWithTrash({
    required String kind,
    required String entityId,
    required Map<String, dynamic> data,
    required String reason,
    required Future<bool> Function() remove,
  }) async {
    final record = await _moveToTrashLocked(kind, entityId, data, reason);
    if (record == null) return null;
    if (await remove()) return record;
    // Roll the trash back: the delete did not happen.
    final trash = await loadTrash();
    trash.removeWhere((t) => t.id == record.id);
    await saveTrash(trash, mergeConcurrent: true, removedIds: {record.id});
    return null;
  }

  /// Clears transaction links to a just-deleted entity so no
  /// ledger document keeps a dangling propertyId/dealId/dueId
  /// (settlement and remaining derivations read those links).
  /// Best-effort like the sync hook: the record is already in
  /// trash, so a ledger write failure must not report the delete
  /// itself as failed — but it is never silently skipped when
  /// the ledger is readable.
  Future<void> _clearTransactionLinks({
    String propertyId = '',
    String dealId = '',
    String dueId = '',
  }) async {
    try {
      await LedgerStore(backend: backend).clearDocumentLinks(
        propertyId: propertyId,
        dealId: dealId,
        dueId: dueId,
      );
    } catch (_) {
      // A corrupt ledger must not block the delete; the dangling
      // link is inert until the ledger reads again.
    }
  }

  /// True when a stored cross-entity reference names [id], in
  /// either id form (local id or its sync uuid, D-029).
  bool _references(String reference, String id) {
    return reference.isNotEmpty &&
        (reference == id ||
            syncUuidForLocalId(reference) == syncUuidForLocalId(id));
  }

  /// Clears deal→file references after a property file is
  /// deleted (R-357): no deal keeps pointing at a trashed file.
  /// The cleared deal syncs like any other edit. Best-effort
  /// like [_clearTransactionLinks]: the delete itself already
  /// succeeded and must not be reported failed.
  Future<void> _clearDealFileReferences(String propertyId) async {
    try {
      final deals = await loadDeals();
      final cleared = <Deal>[];
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < deals.length; i++) {
        if (_references(deals[i].propertyId, propertyId)) {
          deals[i] = deals[i].copyWith(
            propertyId: '',
            propertyCode: '',
            updatedAtMillis: now,
          );
          cleared.add(deals[i]);
        }
      }
      if (cleared.isEmpty) return;
      if (await saveDeals(deals, mergeConcurrent: true)) {
        for (final deal in cleared) {
          _enqueue(dealSyncEntry(deal));
        }
      }
    } catch (_) {
      // A corrupt deals list must not block the delete.
    }
  }

  /// Clears obligation→deal and journal→deal references after
  /// a deal is deleted (R-357), recomputing each cleared
  /// obligation's settlement state from its records. The
  /// cleared records sync like any other edit. Best-effort,
  /// like [_clearDealFileReferences].
  Future<void> _clearDealReferences(String dealId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final obligations = await loadObligations();
      final cleared = <Obligation>[];
      for (var i = 0; i < obligations.length; i++) {
        if (_references(obligations[i].dealId, dealId)) {
          obligations[i] = recomputeObligationSettlement(
            obligations[i].copyWith(dealId: ''),
          ).copyWith(updatedAtMillis: now);
          cleared.add(obligations[i]);
        }
      }
      if (cleared.isNotEmpty &&
          await saveObligations(obligations, mergeConcurrent: true)) {
        for (final obligation in cleared) {
          _enqueue(obligationSyncEntry(obligation));
        }
      }
    } catch (_) {
      // A corrupt obligations list must not block the delete.
    }
    try {
      final journal = await loadJournal();
      final cleared = <JournalEntry>[];
      for (var i = 0; i < journal.length; i++) {
        if (_references(journal[i].dealId, dealId)) {
          journal[i] = journal[i].copyWith(dealId: '', updatedAtMillis: now);
          cleared.add(journal[i]);
        }
      }
      if (cleared.isNotEmpty &&
          await saveJournal(journal, mergeConcurrent: true)) {
        for (final entry in cleared) {
          _enqueue(journalEntrySyncEntry(entry));
        }
      }
    } catch (_) {
      // A corrupt journal must not block the delete.
    }
  }

  /// Deletes a property by moving it to trash (never outright).
  /// The deletion syncs as two outbox entries: the trash audit row
  /// and the removal of the server row (D-029).
  Future<bool> deleteProperty(PropertyFile file, String reason) {
    return StoreWriteLock.run(() => _deletePropertyLocked(file, reason));
  }

  Future<bool> _deletePropertyLocked(PropertyFile file, String reason) async {
    final record = await _deleteWithTrash(
      kind: 'property',
      entityId: file.id,
      data: file.toJson(),
      reason: reason,
      remove: () async {
        final files = await loadProperties();
        files.removeWhere((f) => f.id == file.id);
        return saveProperties(files,
            mergeConcurrent: true, removedIds: {file.id});
      },
    );
    if (record == null) return false;
    await _clearTransactionLinks(propertyId: file.id);
    await _clearDealFileReferences(file.id);
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteDeal(Deal deal, String reason) {
    return StoreWriteLock.run(() => _deleteDealLocked(deal, reason));
  }

  Future<bool> _deleteDealLocked(Deal deal, String reason) async {
    final record = await _deleteWithTrash(
      kind: 'deal',
      entityId: deal.id,
      data: deal.toJson(),
      reason: reason,
      remove: () async {
        final deals = await loadDeals();
        deals.removeWhere((d) => d.id == deal.id);
        return saveDeals(deals, mergeConcurrent: true, removedIds: {deal.id});
      },
    );
    if (record == null) return false;
    await _clearTransactionLinks(dealId: deal.id);
    await _clearDealReferences(deal.id);
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteObligation(Obligation obligation, String reason) {
    return StoreWriteLock.run(
      () => _deleteObligationLocked(obligation, reason),
    );
  }

  Future<bool> _deleteObligationLocked(
    Obligation obligation,
    String reason,
  ) async {
    final record = await _deleteWithTrash(
      kind: 'obligation',
      entityId: obligation.id,
      data: obligation.toJson(),
      reason: reason,
      remove: () async {
        final obligations = await loadObligations();
        obligations.removeWhere((o) => o.id == obligation.id);
        return saveObligations(obligations,
            mergeConcurrent: true, removedIds: {obligation.id});
      },
    );
    if (record == null) return false;
    await _clearTransactionLinks(dueId: obligation.id);
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteAsset(PersonalAsset asset, String reason) {
    return StoreWriteLock.run(() => _deleteAssetLocked(asset, reason));
  }

  Future<bool> _deleteAssetLocked(PersonalAsset asset, String reason) async {
    final record = await _deleteWithTrash(
      kind: 'asset',
      entityId: asset.id,
      data: asset.toJson(),
      reason: reason,
      remove: () async {
        final assets = await loadAssets();
        assets.removeWhere((a) => a.id == asset.id);
        return saveAssets(assets,
            mergeConcurrent: true, removedIds: {asset.id});
      },
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteJournalEntry(JournalEntry entry, String reason) {
    return StoreWriteLock.run(() => _deleteJournalEntryLocked(entry, reason));
  }

  Future<bool> _deleteJournalEntryLocked(
    JournalEntry entry,
    String reason,
  ) async {
    final record = await _deleteWithTrash(
      kind: 'journal',
      entityId: entry.id,
      data: entry.toJson(),
      reason: reason,
      remove: () async {
        final entries = await loadJournal();
        entries.removeWhere((e) => e.id == entry.id);
        return saveJournal(entries,
            mergeConcurrent: true, removedIds: {entry.id});
      },
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  /// Deletes a reminder by moving it to trash (audit F-30:
  /// reminders could not be deleted at all). Syncs like every
  /// other delete: trash row + server-row removal.
  Future<bool> deleteReminder(Reminder reminder, String reason) {
    return StoreWriteLock.run(
      () => _deleteReminderLocked(reminder, reason),
    );
  }

  Future<bool> _deleteReminderLocked(
    Reminder reminder,
    String reason,
  ) async {
    final record = await _deleteWithTrash(
      kind: 'reminder',
      entityId: reminder.id,
      data: reminder.toJson(),
      reason: reason,
      remove: () async {
        final reminders = await loadReminders();
        reminders.removeWhere((r) => r.id == reminder.id);
        return saveReminders(reminders,
            mergeConcurrent: true, removedIds: {reminder.id});
      },
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  /// Restores a trashed record into its list and removes it from
  /// trash. Returns false when the record is unknown or the restore
  /// cannot be saved.
  Future<bool> restoreTrash(String trashId) {
    return StoreWriteLock.run(() => _restoreTrashLocked(trashId));
  }

  Future<bool> _restoreTrashLocked(String trashId) async {
    final trash = await loadTrash();
    final index = trash.indexWhere((t) => t.id == trashId);
    if (index < 0) return false;
    final record = trash[index];
    bool restored = false;
    // Stamp the restore as the newest edit (audit F-12): the
    // restored payload must win last-write-wins over the
    // pre-delete server row and over link-clearing edits the
    // delete made, in whichever order entries upload.
    final now = DateTime.now().millisecondsSinceEpoch;
    switch (record.kind) {
      case 'property':
        restored = await upsertProperty(
          PropertyFile.fromJson(record.data).copyWith(updatedAtMillis: now),
        );
        break;
      // 'person' records are NOT restorable any more: the People
      // section was removed by owner order. The old trashed rows
      // stay visible in the trash page and purge after 30 days
      // like every trash row.
      case 'deal':
        restored = await upsertDeal(
          Deal.fromJson(record.data).copyWith(updatedAtMillis: now),
        );
        break;
      case 'obligation':
        restored = await upsertObligation(
          Obligation.fromJson(record.data).copyWith(updatedAtMillis: now),
        );
        break;
      case 'asset':
        restored = await upsertAsset(
          PersonalAsset.fromJson(record.data).copyWith(updatedAtMillis: now),
        );
        break;
      case 'journal':
        final entry = JournalEntry.fromJson(record.data);
        restored = entry.isBalanced ? await _appendJournal(entry) : false;
        break;
      case 'reminder':
        restored = await upsertReminder(
          Reminder.fromJson(record.data).copyWith(updatedAtMillis: now),
        );
        break;
    }
    if (!restored) return false;
    // A restore syncs too: the upsert above already enqueued the
    // record through the store hook; only the removal of the
    // server trash row is left to enqueue (D-029).
    _enqueue(deleteSyncEntry('phase5_trash', record.id));
    trash.removeAt(index);
    return saveTrash(
      trash,
      mergeConcurrent: true,
      removedIds: {record.id},
    );
  }

  Future<bool> _appendJournal(JournalEntry entry) async {
    // Restored journal entries enqueue like every other
    // restore (audit F-12): previously the restored entry
    // never reached the server, so Windows never saw it and
    // a later pull could delete it again via the trash row.
    final stamped = entry.copyWith(
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final entries = await loadJournal();
    entries.removeWhere((e) => e.id == stamped.id);
    entries.add(stamped);
    final saved = await saveJournal(entries, mergeConcurrent: true);
    if (saved) _enqueue(journalEntrySyncEntry(stamped));
    return saved;
  }

  /// Records an uploaded photo reference on the CURRENT stored
  /// property (audit F-15): the photo drain used to upsert its
  /// possibly stale whole property copy over a concurrent
  /// edit. This targeted pass reloads the list, appends only
  /// the reference, and enqueues the fresh record. Returns
  /// false when the property no longer exists or the save
  /// failed — the caller then keeps the photo queued.
  Future<bool> addPropertyPhotoUrl(String propertyUuid, String ref) {
    return StoreWriteLock.run(() async {
      final files = await loadProperties();
      final index = files.indexWhere(
        (f) => syncUuidForLocalId(f.id) == propertyUuid,
      );
      if (index < 0) return false;
      final file = files[index];
      if (file.photoUrls.contains(ref)) return true;
      final updated = file.copyWith(
        photoUrls: [...file.photoUrls, ref],
        updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
      );
      files[index] = updated;
      final saved = await saveProperties(files, mergeConcurrent: true);
      if (saved) _enqueue(propertySyncEntry(updated));
      return saved;
    });
  }

  /// Targeted removal by id for the pull's server-trash
  /// application (audit F-15): removes only that record from
  /// the freshly stored list instead of saving a stale whole
  /// list. [kind] is the trash kind. Returns true when a
  /// record was removed.
  Future<bool> removeRecordByKindAndId(String kind, String id) {
    return StoreWriteLock.run(() async {
      switch (kind) {
        case 'property':
          final list = await loadProperties();
          final before = list.length;
          list.removeWhere((v) => v.id == id);
          if (list.length == before) return false;
          return saveProperties(list, mergeConcurrent: true, removedIds: {id});
        case 'deal':
          final list = await loadDeals();
          final before = list.length;
          list.removeWhere((v) => v.id == id);
          if (list.length == before) return false;
          return saveDeals(list, mergeConcurrent: true, removedIds: {id});
        case 'obligation':
          final list = await loadObligations();
          final before = list.length;
          list.removeWhere((v) => v.id == id);
          if (list.length == before) return false;
          return saveObligations(list, mergeConcurrent: true, removedIds: {id});
        case 'asset':
          final list = await loadAssets();
          final before = list.length;
          list.removeWhere((v) => v.id == id);
          if (list.length == before) return false;
          return saveAssets(list, mergeConcurrent: true, removedIds: {id});
        case 'journal':
          final list = await loadJournal();
          final before = list.length;
          list.removeWhere((v) => v.id == id);
          if (list.length == before) return false;
          return saveJournal(list, mergeConcurrent: true, removedIds: {id});
        case 'reminder':
          final list = await loadReminders();
          final before = list.length;
          list.removeWhere((v) => v.id == id);
          if (list.length == before) return false;
          return saveReminders(list, mergeConcurrent: true, removedIds: {id});
      }
      return false;
    });
  }

  /// Permanently purges trash older than one month (old R-047).
  /// Returns how many records were purged. Purged rows also leave
  /// the server trash table, through delete entries (D-029).
  Future<int> purgeExpired({int? nowMillis}) {
    return StoreWriteLock.run(() => _purgeExpiredLocked(nowMillis: nowMillis));
  }

  Future<int> _purgeExpiredLocked({int? nowMillis}) async {
    final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    final trash = await loadTrash();
    final kept =
        trash.where((t) => !trashIsPurgeable(t.deletedAtMillis, now)).toList();
    final purged = trash.length - kept.length;
    if (purged > 0) {
      final purgedRecords =
          trash.where((t) => trashIsPurgeable(t.deletedAtMillis, now)).toList();
      await saveTrash(
        kept,
        mergeConcurrent: true,
        removedIds: purgedRecords.map((r) => r.id).toSet(),
      );
      for (final record in purgedRecords) {
        _enqueue(deleteSyncEntry('phase5_trash', record.id));
      }
    }
    return purged;
  }
}
