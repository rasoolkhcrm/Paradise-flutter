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
import 'package:paradise/sync/data_epoch.dart';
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
        // F-31: the shared instance, so the wipe clearing
        // PhotoService.instance's signed-URL cache clears the
        // cache this coordinator's drain actually fills.
        _photoService = photoService ?? PhotoService.instance,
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

  /// Parity enqueue (R-352/R-353, audit F-13/F-16).
  ///
  /// Every run scans the local stores and enqueues each record
  /// whose current payload is not exactly the payload the
  /// server already confirmed (confirmed-payload hashes in the
  /// outbox). Selection therefore does not depend on the
  /// device clock or on a watermark: a clock set backwards
  /// cannot suppress an edit, a pulled record whose payload
  /// round-trips identically does not echo back, and a record
  /// whose payload failed to build is retried next run
  /// instead of being skipped forever by an advanced
  /// watermark. Per-record failures are isolated — one bad
  /// obligation/asset/reminder/account/document never aborts
  /// the pass or blocks the others — and the watermarks (kept
  /// for diagnostics/back-compat) advance only when every
  /// record enqueued and the queue write is durable
  /// (lastSaveError checked after flush).
  Future<void> _parityEnqueue(int epoch) async {
    final prefs = await SharedPreferences.getInstance();
    await JsonStore.reloadCoalesced(prefs);
    final box0 = outbox;
    final rebuildAll = box0 is PersistentOutbox && box0.recoveredFromCorruption;
    final now = DateTime.now().millisecondsSinceEpoch;
    var failures = 0;

    void consider(OutboxEntry Function() build) {
      // F-14: a wipe began mid-scan; enqueue nothing more from
      // the wiped data set.
      if (!DataEpoch.isCurrent(epoch)) return;
      try {
        final entry = build();
        if (outbox.isConfirmedPayload(entry)) return;
        outbox.upsert(entry);
      } catch (_) {
        failures++;
      }
    }

    Future<void> scan<T>(
      Future<List<T>> Function() load,
      OutboxEntry Function(T) build,
    ) async {
      final List<T> records;
      try {
        records = await load();
      } catch (_) {
        failures++;
        return;
      }
      for (final record in records) {
        consider(() => build(record));
      }
    }

    final ledger = LedgerStore(backend: JsonStore());
    await scan(ledger.loadAccounts, bankAccountOutboxEntry);
    // Opening/adjustment documents sync too (audit F-17).
    await scan(
      () async => (await ledger.loadDocuments())
          .where((d) =>
              const {'transaction', 'opening', 'adjustment'}.contains(d.kind))
          .toList(),
      transactionOutboxEntry,
    );
    await scan(_phase5Store.loadProperties, propertySyncEntry);
    await scan(_phase5Store.loadDeals, dealSyncEntry);
    await scan(_phase5Store.loadObligations, obligationSyncEntry);
    await scan(_phase5Store.loadAssets, personalAssetSyncEntry);
    await scan(_phase5Store.loadJournal, journalEntrySyncEntry);
    await scan(_phase5Store.loadTrash, trashRecordSyncEntry);
    await scan(_phase5Store.loadReminders, reminderSyncEntry);

    // Photo-queue corruption rebuild (audit F-16): re-queue
    // every local property photo that is not already uploaded
    // and registered, instead of silently dropping the queue.
    final photoQueue = _photoQueue;
    if (photoQueue.recoveredFromCorruption) {
      try {
        for (final file in await _phase5Store.loadProperties()) {
          await photoQueue.enqueueForProperty(file);
        }
        await photoQueue.flush();
        if (photoQueue.lastSaveError == null) {
          photoQueue.clearRecoveredFromCorruption();
        } else {
          failures++;
        }
      } catch (_) {
        failures++;
      }
    }

    final box = outbox;
    if (box is PersistentOutbox) {
      await box.flush();
      if (box.lastSaveError != null) {
        // Not durable: watermarks stay, recovery stays on, and
        // the next run retries the whole pass (audit F-13).
        failures++;
      }
    }
    if (failures == 0) {
      // Advance only past durably enqueued work, and never
      // backwards when the device clock was set back.
      final parity = prefs.getInt(parityWatermarkKey) ?? 0;
      if (now > parity) await prefs.setInt(parityWatermarkKey, now);
      final identifier = prefs.getInt(bankIdentifierWatermarkKey) ?? 0;
      if (now > identifier) {
        await prefs.setInt(bankIdentifierWatermarkKey, now);
      }
      if (rebuildAll && box is PersistentOutbox) {
        // Recovery switches OFF after one successful rebuild
        // (audit F-16) — no permanent full re-upload loop.
        box.clearRecoveredFromCorruption();
      }
    }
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
  Completer<void>? _runDone;

  /// True while a sync run is in progress.
  bool get isRunning => _running;

  /// Waits until no sync run is in flight (audit F-14). The
  /// wipe quiesces via [DataEpoch.beginQuiesce] first — so no
  /// new run starts and the in-flight run aborts between steps
  /// — then awaits this before sending the server wipe, so an
  /// upload/pull/photo drain cannot land after the deletion.
  /// Returns false on [timeout] (a hung network call): the wipe
  /// still proceeds, protected by the epoch checks and the
  /// server wipe guard, instead of hanging forever.
  Future<bool> waitForIdle({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final done = _runDone;
    if (!_running || done == null) return true;
    try {
      await done.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  /// Clears this coordinator's photo-service signed-URL cache
  /// for a wipe/reset (F-31). The default photo service IS
  /// PhotoService.instance, but an injected one is cleared too,
  /// so no instance mismatch can leave cached URLs alive.
  void clearPhotoCacheForWipe() {
    _photoService.clearSignedUrlCache();
  }

  /// Runs the coalesced trigger a quiesce deferred, if any.
  /// Called by the wipe flow after [DataEpoch.endQuiesce] when
  /// the wipe did not complete, so a trigger that arrived
  /// during the attempt is not lost.
  void resumeDeferred() {
    if (_pending && !_running && !DataEpoch.isQuiesced) {
      _pending = false;
      unawaited(syncNow());
    }
  }

  /// Runs upload, then pull, then the photo drain. Returns how
  /// many outbox entries the upload confirmed. Never throws.
  Future<int> syncNow() async {
    if (DataEpoch.isQuiesced) {
      // A wipe owns the data set right now (F-14): defer, never
      // start. The wipe flow resumes deferred triggers when it
      // ends without completing.
      _pending = true;
      return 0;
    }
    if (_running) {
      _pending = true;
      return 0;
    }
    _running = true;
    _runDone = Completer<void>();
    final epoch = DataEpoch.capture();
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
        await _parityEnqueue(epoch);
      } catch (_) {
        // Best-effort: the watermark only advances after a
        // durable enqueue, so a failure retries next run.
      }
      if (!DataEpoch.isCurrent(epoch)) return 0;
      try {
        uploaded = await uploadOutbox();
      } catch (_) {
        // Failures stay queued; the pull and photo drain still run
        // so this device can at least receive the server state.
      }
      if (!DataEpoch.isCurrent(epoch)) return uploaded;
      try {
        await _pull.pullOnce();
      } catch (_) {
        // A failed pull never blocks the next run.
      }
      if (!DataEpoch.isCurrent(epoch)) return uploaded;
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
      final done = _runDone;
      _runDone = null;
      done?.complete();
      if (_pending && !DataEpoch.isQuiesced) {
        _pending = false;
        unawaited(syncNow());
      }
    }
    return uploaded;
  }
}
