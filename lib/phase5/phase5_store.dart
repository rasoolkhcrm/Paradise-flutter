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

import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/phase5_sync.dart';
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
  static const String peopleKey = 'phase5_people';
  static const String dealsKey = 'phase5_deals';
  static const String obligationsKey = 'phase5_obligations';
  static const String assetsKey = 'phase5_assets';
  static const String journalKey = 'phase5_journal';
  static const String trashKey = 'phase5_trash';
  static const String remindersKey = 'phase5_reminders';

  // -- generic list helpers -------------------------------------------

  Future<List<Map<String, dynamic>>> _load(String key) =>
      backend.loadList(key);

  Future<bool> _save(String key, List<Map<String, dynamic>> rows) =>
      backend.saveList(key, rows);

  static List<T> _parse<T>(
    List<Map<String, dynamic>> rows,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    return rows.map(fromJson).toList();
  }

  // -- properties ------------------------------------------------------

  Future<List<PropertyFile>> loadProperties() async {
    return _parse(await _load(propertiesKey), PropertyFile.fromJson);
  }

  Future<bool> saveProperties(List<PropertyFile> files) async {
    return _save(propertiesKey, files.map((f) => f.toJson()).toList());
  }

  Future<bool> upsertProperty(PropertyFile file) async {
    final files = await loadProperties();
    final index = files.indexWhere((f) => f.id == file.id);
    if (index >= 0) {
      files[index] = file;
    } else {
      files.add(file);
    }
    final saved = await saveProperties(files);
    if (saved) _enqueue(propertySyncEntry(file));
    return saved;
  }

  // -- people ----------------------------------------------------------

  Future<List<Person>> loadPeople() async {
    return _parse(await _load(peopleKey), Person.fromJson);
  }

  Future<bool> savePeople(List<Person> people) async {
    return _save(peopleKey, people.map((p) => p.toJson()).toList());
  }

  Future<bool> upsertPerson(Person person) async {
    final people = await loadPeople();
    final index = people.indexWhere((p) => p.id == person.id);
    if (index >= 0) {
      people[index] = person;
    } else {
      people.add(person);
    }
    final saved = await savePeople(people);
    if (saved) _enqueue(personSyncEntry(person));
    return saved;
  }

  // -- deals -----------------------------------------------------------

  Future<List<Deal>> loadDeals() async {
    return _parse(await _load(dealsKey), Deal.fromJson);
  }

  Future<bool> saveDeals(List<Deal> deals) async {
    return _save(dealsKey, deals.map((d) => d.toJson()).toList());
  }

  Future<bool> upsertDeal(Deal deal) async {
    final deals = await loadDeals();
    final index = deals.indexWhere((d) => d.id == deal.id);
    if (index >= 0) {
      deals[index] = deal;
    } else {
      deals.add(deal);
    }
    final saved = await saveDeals(deals);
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
    return _parse(await _load(obligationsKey), Obligation.fromJson);
  }

  Future<bool> saveObligations(List<Obligation> obligations) async {
    return _save(
      obligationsKey,
      obligations.map((o) => o.toJson()).toList(),
    );
  }

  Future<bool> upsertObligation(Obligation obligation) async {
    final obligations = await loadObligations();
    final index = obligations.indexWhere((o) => o.id == obligation.id);
    if (index >= 0) {
      obligations[index] = obligation;
    } else {
      obligations.add(obligation);
    }
    final saved = await saveObligations(obligations);
    if (saved) _enqueue(obligationSyncEntry(obligation));
    return saved;
  }

  // -- personal assets --------------------------------------------------

  Future<List<PersonalAsset>> loadAssets() async {
    return _parse(await _load(assetsKey), PersonalAsset.fromJson);
  }

  Future<bool> saveAssets(List<PersonalAsset> assets) async {
    return _save(assetsKey, assets.map((a) => a.toJson()).toList());
  }

  Future<bool> upsertAsset(PersonalAsset asset) async {
    final assets = await loadAssets();
    final index = assets.indexWhere((a) => a.id == asset.id);
    if (index >= 0) {
      assets[index] = asset;
    } else {
      assets.add(asset);
    }
    final saved = await saveAssets(assets);
    if (saved) _enqueue(personalAssetSyncEntry(asset));
    return saved;
  }

  // -- journal ----------------------------------------------------------

  Future<List<JournalEntry>> loadJournal() async {
    return _parse(await _load(journalKey), JournalEntry.fromJson);
  }

  Future<bool> saveJournal(List<JournalEntry> entries) async {
    return _save(journalKey, entries.map((e) => e.toJson()).toList());
  }

  /// Adds a journal entry only when it is balanced; an unbalanced
  /// entry is refused and nothing is saved.
  Future<bool> addJournalEntry(JournalEntry entry) async {
    if (!entry.isBalanced) return false;
    final entries = await loadJournal();
    entries.add(entry);
    final saved = await saveJournal(entries);
    if (saved) _enqueue(journalEntrySyncEntry(entry));
    return saved;
  }

  // -- reminders --------------------------------------------------------

  Future<List<Reminder>> loadReminders() async {
    return _parse(await _load(remindersKey), Reminder.fromJson);
  }

  Future<bool> saveReminders(List<Reminder> reminders) async {
    return _save(remindersKey, reminders.map((r) => r.toJson()).toList());
  }

  Future<bool> upsertReminder(Reminder reminder) async {
    final reminders = await loadReminders();
    final index = reminders.indexWhere((r) => r.id == reminder.id);
    if (index >= 0) {
      reminders[index] = reminder;
    } else {
      reminders.add(reminder);
    }
    return saveReminders(reminders);
  }

  // -- trash (old R-047) -------------------------------------------------

  Future<List<TrashRecord>> loadTrash() async {
    return _parse(await _load(trashKey), TrashRecord.fromJson);
  }

  Future<bool> saveTrash(List<TrashRecord> trash) async {
    return _save(trashKey, trash.map((t) => t.toJson()).toList());
  }

  /// Moves a record into trash and returns the created trash
  /// record, or null when the trash could not be saved.
  Future<TrashRecord?> moveToTrash(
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
    if (!await saveTrash(trash)) return null;
    return record;
  }

  /// Deletes a property by moving it to trash (never outright).
  /// The deletion syncs as two outbox entries: the trash audit row
  /// and the removal of the server row (D-029).
  Future<bool> deleteProperty(PropertyFile file, String reason) async {
    final files = await loadProperties();
    files.removeWhere((f) => f.id == file.id);
    if (!await saveProperties(files)) return false;
    final record = await moveToTrash(
      'property',
      file.id,
      file.toJson(),
      reason,
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deletePerson(Person person, String reason) async {
    final people = await loadPeople();
    people.removeWhere((p) => p.id == person.id);
    if (!await savePeople(people)) return false;
    final record = await moveToTrash(
      'person',
      person.id,
      person.toJson(),
      reason,
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteDeal(Deal deal, String reason) async {
    final deals = await loadDeals();
    deals.removeWhere((d) => d.id == deal.id);
    if (!await saveDeals(deals)) return false;
    final record = await moveToTrash('deal', deal.id, deal.toJson(), reason);
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteObligation(Obligation obligation, String reason) async {
    final obligations = await loadObligations();
    obligations.removeWhere((o) => o.id == obligation.id);
    if (!await saveObligations(obligations)) return false;
    final record = await moveToTrash(
      'obligation',
      obligation.id,
      obligation.toJson(),
      reason,
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteAsset(PersonalAsset asset, String reason) async {
    final assets = await loadAssets();
    assets.removeWhere((a) => a.id == asset.id);
    if (!await saveAssets(assets)) return false;
    final record = await moveToTrash(
      'asset',
      asset.id,
      asset.toJson(),
      reason,
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  Future<bool> deleteJournalEntry(JournalEntry entry, String reason) async {
    final entries = await loadJournal();
    entries.removeWhere((e) => e.id == entry.id);
    if (!await saveJournal(entries)) return false;
    final record = await moveToTrash(
      'journal',
      entry.id,
      entry.toJson(),
      reason,
    );
    if (record == null) return false;
    _enqueueAll(deleteEntriesForTrash(record));
    return true;
  }

  /// Restores a trashed record into its list and removes it from
  /// trash. Returns false when the record is unknown or the restore
  /// cannot be saved.
  Future<bool> restoreTrash(String trashId) async {
    final trash = await loadTrash();
    final index = trash.indexWhere((t) => t.id == trashId);
    if (index < 0) return false;
    final record = trash[index];
    bool restored = false;
    switch (record.kind) {
      case 'property':
        restored = await upsertProperty(PropertyFile.fromJson(record.data));
        break;
      case 'person':
        restored = await upsertPerson(Person.fromJson(record.data));
        break;
      case 'deal':
        restored = await upsertDeal(Deal.fromJson(record.data));
        break;
      case 'obligation':
        restored = await upsertObligation(Obligation.fromJson(record.data));
        break;
      case 'asset':
        restored = await upsertAsset(PersonalAsset.fromJson(record.data));
        break;
      case 'journal':
        final entry = JournalEntry.fromJson(record.data);
        restored = entry.isBalanced
            ? await _appendJournal(entry)
            : false;
        break;
    }
    if (!restored) return false;
    // A restore syncs too: the upsert above already enqueued the
    // record through the store hook; only the removal of the
    // server trash row is left to enqueue (D-029).
    _enqueue(deleteSyncEntry('phase5_trash', record.id));
    trash.removeAt(index);
    return saveTrash(trash);
  }

  Future<bool> _appendJournal(JournalEntry entry) async {
    final entries = await loadJournal();
    entries.add(entry);
    return saveJournal(entries);
  }

  /// Permanently purges trash older than one month (old R-047).
  /// Returns how many records were purged. Purged rows also leave
  /// the server trash table, through delete entries (D-029).
  Future<int> purgeExpired({int? nowMillis}) async {
    final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    final trash = await loadTrash();
    final kept = trash
        .where((t) => !trashIsPurgeable(t.deletedAtMillis, now))
        .toList();
    final purged = trash.length - kept.length;
    if (purged > 0) {
      final purgedRecords = trash
          .where((t) => trashIsPurgeable(t.deletedAtMillis, now))
          .toList();
      await saveTrash(kept);
      for (final record in purgedRecords) {
        _enqueue(deleteSyncEntry('phase5_trash', record.id));
      }
    }
    return purged;
  }
}
