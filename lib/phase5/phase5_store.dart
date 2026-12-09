// Phase 5 local store (R-015, R-016; old R-047).
//
// All Phase 5 records live on the device in SharedPreferences JSON
// lists, through the same [LedgerBackend] seam the ledger uses, so
// the store is unit-tested with [MemoryLedgerBackend] and the app
// works fully offline. Every write also belongs in the sync outbox
// (Phase 6 wires the new entities into sync-ingest; until then the
// records are local-only and the store says so in its docs).
//
// Deletion rule (old R-047): nothing is deleted outright. A delete
// moves the record into the trash list with its data and a reason;
// [purgeExpired] permanently removes trash older than one month.
// [restore] puts a trashed record back into its list.
library;

import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/phase5_models.dart';

class Phase5Store {
  Phase5Store(this.backend);

  final LedgerBackend backend;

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
    return saveProperties(files);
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
    return savePeople(people);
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
    return saveDeals(deals);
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
    return saveObligations(obligations);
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
    return saveAssets(assets);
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
    return saveJournal(entries);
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

  Future<bool> moveToTrash(
    String kind,
    String entityId,
    Map<String, dynamic> data,
    String reason,
  ) async {
    final trash = await loadTrash();
    trash.add(
      TrashRecord(
        id: newPhase5Id('trash'),
        kind: kind,
        entityId: entityId,
        data: data,
        deletedAtMillis: DateTime.now().millisecondsSinceEpoch,
        reason: reason,
      ),
    );
    return saveTrash(trash);
  }

  /// Deletes a property by moving it to trash (never outright).
  Future<bool> deleteProperty(PropertyFile file, String reason) async {
    final files = await loadProperties();
    files.removeWhere((f) => f.id == file.id);
    if (!await saveProperties(files)) return false;
    return moveToTrash('property', file.id, file.toJson(), reason);
  }

  Future<bool> deletePerson(Person person, String reason) async {
    final people = await loadPeople();
    people.removeWhere((p) => p.id == person.id);
    if (!await savePeople(people)) return false;
    return moveToTrash('person', person.id, person.toJson(), reason);
  }

  Future<bool> deleteDeal(Deal deal, String reason) async {
    final deals = await loadDeals();
    deals.removeWhere((d) => d.id == deal.id);
    if (!await saveDeals(deals)) return false;
    return moveToTrash('deal', deal.id, deal.toJson(), reason);
  }

  Future<bool> deleteObligation(Obligation obligation, String reason) async {
    final obligations = await loadObligations();
    obligations.removeWhere((o) => o.id == obligation.id);
    if (!await saveObligations(obligations)) return false;
    return moveToTrash('obligation', obligation.id, obligation.toJson(), reason);
  }

  Future<bool> deleteAsset(PersonalAsset asset, String reason) async {
    final assets = await loadAssets();
    assets.removeWhere((a) => a.id == asset.id);
    if (!await saveAssets(assets)) return false;
    return moveToTrash('asset', asset.id, asset.toJson(), reason);
  }

  Future<bool> deleteJournalEntry(JournalEntry entry, String reason) async {
    final entries = await loadJournal();
    entries.removeWhere((e) => e.id == entry.id);
    if (!await saveJournal(entries)) return false;
    return moveToTrash('journal', entry.id, entry.toJson(), reason);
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
    trash.removeAt(index);
    return saveTrash(trash);
  }

  Future<bool> _appendJournal(JournalEntry entry) async {
    final entries = await loadJournal();
    entries.add(entry);
    return saveJournal(entries);
  }

  /// Permanently purges trash older than one month (old R-047).
  /// Returns how many records were purged.
  Future<int> purgeExpired({int? nowMillis}) async {
    final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    final trash = await loadTrash();
    final kept = trash
        .where((t) => !trashIsPurgeable(t.deletedAtMillis, now))
        .toList();
    final purged = trash.length - kept.length;
    if (purged > 0) {
      await saveTrash(kept);
    }
    return purged;
  }
}
