// Sync coordinator (R-017, D-029).
//
// One sync run, in order:
// 1. Upload the sync outbox (local changes -> server, oldest
//    first, confirm-only removal).
// 2. Pull the server snapshot (server -> this device, so Windows
//    sees what Android uploaded).
// 3. Drain the photo upload queue (queued photos -> Storage, then
//    the property row records the storage reference).
//
// A run never throws: each step keeps its own failures queued for
// the next run. Runs never overlap: a trigger during a run runs
// once right after, so no trigger is ever lost.
//
// Wiring (main.dart): the upload scheduler's upload callback IS
// [syncNow], and SupabaseBootstrap calls it (as its uploadOutbox)
// after the background connect succeeds — so a sync runs on
// connect, on connectivity regain, and on every local change while
// online, with no manual sync button (R-019, D-008, D-019).
library;

import 'dart:async';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:paradise/sync/sync_scheduler.dart';

/// Runs the three sync steps, one at a time, coalescing triggers.
class SyncCoordinator {
  SyncCoordinator({
    required this.outbox,
    required this.uploadOutbox,
    SyncPullService? pull,
    PhotoService? photoService,
    PhotoUploadQueue? photoQueue,
    Phase5Store? phase5Store,
  })  : _pull = pull ??
            SyncPullService(
              phase5Store: phase5Store ?? Phase5Store(JsonStore()),
              ledgerStore: LedgerStore(backend: JsonStore()),
              outbox: outbox,
            ),
        _photoService = photoService ?? PhotoService(),
        _photoQueue = photoQueue ?? PhotoUploadQueue.instance,
        _phase5Store = phase5Store ?? _drainStore(outbox);

  /// The store the photo drain registers storage references
  /// through. It MUST carry the sync hook (R-346): the drain
  /// records each uploaded photo's reference with
  /// [Phase5Store.upsertProperty], and without the hook that
  /// change never enqueued — the photo object reached Storage
  /// but `properties.photo_urls` stayed empty on the server, so
  /// share links and second devices never saw the photo (the
  /// owner's test file, diagnosed live 2026-12-14). Wired
  /// exactly like the home shell's store: upsert into the shared
  /// durable outbox (in production [outbox] IS
  /// PersistentOutbox.instance) and notify the upload scheduler,
  /// whose follow-up run uploads the reference. The pull store
  /// above stays hook-free on purpose: pulled server rows must
  /// not echo back into the outbox.
  static Phase5Store _drainStore(SyncOutbox outbox) {
    return Phase5Store(
      JsonStore(),
      onSyncEnqueue: (entry) {
        outbox.upsert(entry);
        SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
      },
    );
  }

  /// SharedPreferences key: records changed after this moment
  /// still need a parity enqueue (R-352).
  static const String parityWatermarkKey = 'parity_sync_watermark_millis';

  /// SharedPreferences key for the one-time full bank-identifier
  /// backfill (R-353). It is separate from the R-352 watermark:
  /// a device that already ran v1.9.9 has that watermark set, so
  /// reusing it would never re-upload existing accounts with
  /// their full card/account/Sheba numbers.
  static const String bankIdentifierWatermarkKey =
      'bank_identifier_sync_watermark_millis';

  Future<void> _parityEnqueue() async {
    final prefs = await SharedPreferences.getInstance();
    // A corrupt outbox document loses queued uploads; rebuild in
    // full from the local stores, ignoring the watermark (L4).
    final box0 = outbox;
    final rebuildAll = box0 is PersistentOutbox && box0.recoveredFromCorruption;
    final watermark = rebuildAll ? 0 : (prefs.getInt(parityWatermarkKey) ?? 0);
    final identifierWatermark = prefs.getInt(bankIdentifierWatermarkKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final ledger = LedgerStore(backend: JsonStore());
    for (final account in await ledger.loadAccounts()) {
      if (watermark == 0 ||
          identifierWatermark == 0 ||
          account.updatedAtMillis > watermark ||
          account.updatedAtMillis > identifierWatermark) {
        try {
          outbox.upsert(bankAccountOutboxEntry(account));
        } catch (_) {}
      }
    }
    for (final doc in await ledger.loadDocuments()) {
      if (doc.kind != 'transaction') continue;
      if (watermark == 0 || doc.updatedAtMillis > watermark) {
        try {
          outbox.upsert(transactionOutboxEntry(doc));
        } catch (_) {}
      }
    }
    for (final obligation in await _phase5Store.loadObligations()) {
      if (watermark == 0 || obligation.updatedAtMillis > watermark) {
        outbox.upsert(obligationSyncEntry(obligation));
      }
    }
    for (final asset in await _phase5Store.loadAssets()) {
      if (watermark == 0 || asset.updatedAtMillis > watermark) {
        outbox.upsert(personalAssetSyncEntry(asset));
      }
    }
    for (final reminder in await _phase5Store.loadReminders()) {
      if (watermark == 0 || reminder.updatedAtMillis > watermark) {
        outbox.upsert(reminderSyncEntry(reminder));
      }
    }
    // Full rebuild (first sync or corrupt-outbox recovery) also
    // re-enqueues the entity kinds the watermark path does not
    // track, so a lost queue cannot silently drop them (L4).
    // Deletes cannot rebuild — the record is already gone locally.
    if (watermark == 0) {
      for (final file in await _phase5Store.loadProperties()) {
        outbox.upsert(propertySyncEntry(file));
      }
      for (final deal in await _phase5Store.loadDeals()) {
        outbox.upsert(dealSyncEntry(deal));
      }
      for (final entry in await _phase5Store.loadJournal()) {
        outbox.upsert(journalEntrySyncEntry(entry));
      }
      for (final record in await _phase5Store.loadTrash()) {
        outbox.upsert(trashRecordSyncEntry(record));
      }
    }
    final box = outbox;
    if (box is PersistentOutbox) {
      await box.flush();
    }
    await prefs.setInt(parityWatermarkKey, now);
    await prefs.setInt(bankIdentifierWatermarkKey, now);
  }

  static SyncCoordinator? _instance;

  /// The shared coordinator. Configure it in main() before runApp.
  static SyncCoordinator get instance {
    final coordinator = _instance;
    if (coordinator == null) {
      throw StateError(
        'SyncCoordinator is not configured yet. '
        'Call SyncCoordinator.configure() in main() first.',
      );
    }
    return coordinator;
  }

  static SyncCoordinator? get instanceOrNull => _instance;

  /// Creates the shared coordinator. Call once in main() before
  /// runApp, after PersistentOutbox.init().
  static void configure({required SyncOutbox outbox}) {
    _instance = SyncCoordinator(
      outbox: outbox,
      uploadOutbox: () => SupabaseService.instance.uploadOutbox(outbox),
    );
  }

  final SyncOutbox outbox;

  /// Uploads the outbox. Defaults to the SupabaseService uploader.
  final Future<int> Function() uploadOutbox;

  final SyncPullService _pull;
  final PhotoService _photoService;
  final PhotoUploadQueue _photoQueue;
  final Phase5Store _phase5Store;

  bool _running = false;
  bool _pending = false;

  /// True while a sync run is in progress.
  bool get isRunning => _running;

  /// Runs upload, then pull, then the photo drain. Returns how
  /// many outbox entries the upload confirmed. Never throws.
  Future<int> syncNow() async {
    if (_running) {
      _pending = true;
      return 0;
    }
    _running = true;
    var uploaded = 0;
    try {
      // Parity enqueue (R-352/R-353): reason edits bump a
      // document's updatedAtMillis but have no store hook of
      // their own, so each run first enqueues every record
      // changed since the watermark. The first run after upgrade
      // (watermark 0) backfills all existing reason metadata,
      // obligation and asset fields, reminders and bank
      // accounts; the separate identifier watermark does the
      // same one-time backfill for full card/account/Sheba
      // numbers, so Windows catches up with everything already
      // recorded.
      try {
        await _parityEnqueue();
      } catch (_) {
        // Best-effort: the watermark only advances after a
        // durable enqueue, so a failure retries next run.
      }
      try {
        uploaded = await uploadOutbox();
      } catch (_) {
        // Failures stay queued; the pull and photo drain still run
        // so this device can at least receive the server state.
      }
      try {
        await _pull.pullOnce();
      } catch (_) {
        // A failed pull never blocks the next run.
      }
      try {
        await _photoService.drainQueue(
          queue: _photoQueue,
          store: _phase5Store,
        );
      } catch (_) {
        // Failed photos stay queued for the next run.
      }
    } finally {
      _running = false;
      if (_pending) {
        _pending = false;
        unawaited(syncNow());
      }
    }
    return uploaded;
  }
}
