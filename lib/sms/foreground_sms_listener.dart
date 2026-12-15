// App-wide foreground SMS listener (audit Batch 1, item 3).
//
// The bug: the Android manifest receiver exits whenever the UI
// engine is alive (MainActivity.uiAlive), trusting the in-app
// listener to handle the message — but that listener was only
// registered when the bank accounts page opened. A bank SMS
// that arrived while the app sat on any other page (dashboard,
// files, obligations, the PIN screen after a re-lock) was
// therefore ignored until the owner happened to open the bank
// page and its re-scan picked the message up.
//
// The fix: ONE listener for the whole app, started from
// PinLock after every successful unlock (the permission gate
// is PinLock's parent, so it has already passed; no SMS is
// read or handled before the first unlock). It stays
// registered for the life of the process — including across a
// re-lock, exactly like the background engine, whose gate is
// likewise "unlocked at least once" — and every page simply
// observes [changeSignal] to reload what it shows. The bank
// accounts page no longer registers its own listener.
//
// Double-apply safety: foreground delivery, the start-up sweep
// below, the bank-page re-scan and the background engine can
// all see the same message. Applications are serialised
// (this listener's own chain, plus the process-wide
// StoreWriteLock inside applyOrDiscover) and the ledger
// dedupes by processed-SMS hash with deterministic document
// ids, so a re-delivered message books nothing twice and
// notifies at most once (only a balance-changing apply
// notifies, and a duplicate does not change the balance).
//
// On start, one checkpoint sweep applies anything that
// arrived while the app was open but not yet unlocked (the
// manifest receiver exits while the UI is alive, so those
// messages were delivered to nobody). Swept messages never
// raise the transaction notification: only live arrivals do
// (R-020, D-020).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sms/sms_sweep.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sms_sync_enqueue.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_scheduler.dart';

/// The one app-wide incoming-SMS listener. See the file header.
class ForegroundSmsListener {
  ForegroundSmsListener({
    SmsService? smsService,
    LedgerStore? ledger,
    AccountDiscoveryStore? discovery,
    SyncOutbox? outbox,
    SmsCheckpointStore? checkpointStore,
    void Function()? onSyncNeeded,
    Future<void> Function({required String bankName, required bool moneyIn})?
        notifyTransaction,
    Future<void> Function()? refreshNotification,
  })  : _sms = smsService ?? SmsService(),
        _ledger = ledger ?? LedgerStore(backend: JsonStore()),
        _discovery = discovery ?? AccountDiscoveryStore(),
        _outbox = outbox,
        _checkpointStore =
            checkpointStore ?? SharedPreferencesSmsCheckpointStore(),
        _onSyncNeeded = onSyncNeeded,
        _notifyTransaction = notifyTransaction,
        _refreshNotification = refreshNotification;

  /// The shared listener, started by PinLock after unlock.
  static final ForegroundSmsListener instance = ForegroundSmsListener();

  final SmsService _sms;
  final LedgerStore _ledger;
  final AccountDiscoveryStore _discovery;

  /// Null in production: the shared durable outbox is read at
  /// apply time, after main() loaded it.
  final SyncOutbox? _outbox;
  final SmsCheckpointStore _checkpointStore;
  final void Function()? _onSyncNeeded;
  final Future<void> Function({
    required String bankName,
    required bool moneyIn,
  })? _notifyTransaction;
  final Future<void> Function()? _refreshNotification;

  /// Bumped whenever a live or swept SMS changed the ledger or
  /// produced a discovered candidate, so whichever page is
  /// showing can reload. Pages listen; they never register
  /// their own SMS listener.
  final ValueNotifier<int> changeSignal = ValueNotifier<int>(0);

  bool _started = false;
  Future<void>? _starting;

  /// Applies that failed since this listener was created (audit
  /// F-03). The sweep compares it before/after its batch: any
  /// failure during the batch holds the checkpoint, so the
  /// failed message is re-delivered instead of skipped.
  int _applyFailures = 0;

  /// Serialises message handling in arrival order.
  Future<void> _tail = Future<void>.value();

  /// True once the native listener is registered.
  bool get isStarted => _started;

  /// Registers the listener and sweeps anything missed while
  /// the app was open but locked. Idempotent and coalescing:
  /// PinLock calls this after every unlock. A missing SMS
  /// permission leaves the listener unstarted (a later unlock
  /// retries); the permission gate normally guarantees the
  /// grant before PinLock ever mounts. Never throws.
  Future<void> start() {
    if (_started) {
      return Future<void>.value();
    }
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<void> _start() async {
    try {
      if (!_sms.supportsSms) {
        return;
      }
      if (!await _sms.isPermissionGranted) {
        return;
      }
      // Honest started state (audit F-04): _started only when
      // the native receiver actually registered. When it did
      // not (permission revoked between the check and the
      // registration, platform failure), the next unlock retries
      // instead of this listener claiming live monitoring it
      // does not have — and the native uiAlive gate likewise
      // stays false, so the manifest receiver keeps routing to
      // the background engine. The sweep runs either way.
      _started = await _sms.startListening(
        onMessage: (message) => unawaited(handleMessage(message)),
      );
      await _sweepMissed();
    } catch (_) {
      // Listening is best-effort: the bank-page re-scan and the
      // background engine remain the fallback paths.
    }
  }

  /// Stops listening for a wipe/reset (audit F-31): the native
  /// listener is unregistered and the started flag cleared, so
  /// no SMS is applied over the wiped data set. It only starts
  /// again through [start] after a fresh unlock (PinLock),
  /// which is the gate re-check — a wipe never leaves a live
  /// listener applying messages with no PIN set. Messages
  /// arriving meanwhile stay in the system inbox for the
  /// post-setup sweep. Never throws.
  /// Stops listening (wipe, or permission revocation F-33).
  void stop() {
    _started = false;
    _starting = null;
    try {
      _sms.stopListening();
    } catch (_) {
      // Nothing was registered.
    }
  }

  /// Wipe alias for [stop] (audit F-31 call sites).
  void stopForWipe() => stop();

  /// Test-only: unregisters and forgets the started state, so
  /// a test can start the shared instance from scratch.
  @visibleForTesting
  void resetForTest() {
    _started = false;
    _starting = null;
    _tail = Future<void>.value();
    changeSignal.value = 0;
    try {
      _sms.stopListening();
    } catch (_) {
      // Nothing was registered.
    }
  }

  /// Handles one incoming SMS. Returns true when it changed an
  /// account balance. Serialised in arrival order; a duplicate
  /// delivery returns false and changes nothing (the ledger
  /// dedupes by SMS hash). Never throws.
  Future<bool> handleMessage(SmsRecord message, {bool notify = true}) {
    // F-14/F-31: capture the data generation at delivery. A
    // message queued before a wipe must not apply after it
    // (that would resurrect a wiped transaction); one delivered
    // after the wipe captures the new generation.
    final epoch = DataEpoch.capture();
    final task =
        _tail.then((_) => _apply(message, notify: notify, epoch: epoch));
    _tail = task.then<void>((_) {}, onError: (_) {});
    return task;
  }

  Future<bool> _apply(
    SmsRecord message, {
    required bool notify,
    required int epoch,
  }) async {
    if (!DataEpoch.isCurrent(epoch)) {
      // Delivered into the wiped data set: skip without
      // counting an apply failure — the message stays in the
      // inbox and the post-setup sweep decides its fate.
      return false;
    }
    SmsApplyResult result;
    try {
      result = await applyOrDiscover(
        ledger: _ledger,
        discovery: _discovery,
        message: message,
      );
    } catch (_) {
      _applyFailures++;
      return false;
    }
    final changed =
        result.outcome == SmsApplyOutcome.applied && result.balanceChanged;
    if (changed && result.account != null && DataEpoch.isCurrent(epoch)) {
      await enqueueSmsSync(
        ledger: _ledger,
        outbox: _outbox ?? PersistentOutbox.instance,
        account: result.account!,
        message: message,
      );
      _syncNeeded();
      if (notify) {
        await _notify(message);
      }
    }
    if (changed || result.outcome == SmsApplyOutcome.discovered) {
      changeSignal.value++;
      await _refresh();
    }
    return changed;
  }

  /// Applies everything the checkpoint sweep finds — messages
  /// received while the UI was alive but the listener was not
  /// yet registered (before the first unlock, or a delivery
  /// gap). No transaction notification for swept messages:
  /// they are not live arrivals.
  Future<void> _sweepMissed() async {
    try {
      // R-248, as in the background engine: record the install
      // moment before applying, so a pre-install SMS never
      // asks for a reason. Best-effort.
      try {
        await _ledger.recordInstallMomentIfAbsent();
        await _ledger.pruneHistoricalPendingReasons();
      } catch (_) {
        // Recorded again on the next launch or scan.
      }
      final sweep = SmsSweep(
        readPage: ({required int limit, int? beforeDateMillis}) =>
            _sms.readInbox(limit: limit, beforeDateMillis: beforeDateMillis),
        store: _checkpointStore,
      );
      // Checkpoint-after-apply (audit F-03): the batch applies
      // inside the sweep, and any apply failure in it throws so
      // the checkpoint holds and the batch is re-delivered.
      await sweep.run(
        apply: (inbox) async {
          final failuresBefore = _applyFailures;
          inbox.sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
          for (final message in inbox) {
            await handleMessage(message, notify: false);
          }
          if (_applyFailures != failuresBefore) {
            throw StateError(
              'foreground sweep: a message failed to apply; '
              'checkpoint must not advance',
            );
          }
        },
      );
    } catch (_) {
      // The next unlock or bank-page open re-scans.
    }
  }

  /// The live-arrival notification: bank name and direction
  /// only, never an amount or an account number (R-020).
  Future<void> _notify(SmsRecord message) async {
    try {
      final parsed = parseTransaction(message.body);
      final bank = detectBank(message.sender, message.body);
      if (parsed == null || bank == null) {
        return;
      }
      final notify = _notifyTransaction;
      if (notify != null) {
        await notify(
          bankName: bankDisplayName(bank.englishName, 'fa'),
          moneyIn: parsed.amount > 0,
        );
      } else {
        await ParadiseNotifications.instance.showTransaction(
          bankName: bankDisplayName(bank.englishName, 'fa'),
          moneyIn: parsed.amount > 0,
        );
      }
    } catch (_) {
      // The SMS is applied either way; a missed alert is not
      // a reason to fail the handling.
    }
  }

  void _syncNeeded() {
    try {
      final callback = _onSyncNeeded;
      if (callback != null) {
        callback();
      } else {
        SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
      }
    } catch (_) {
      // The entry stays queued; connectivity regain uploads it.
    }
  }

  /// Refreshes the persistent notification's new-transaction
  /// count after a change, whichever page is showing.
  Future<void> _refresh() async {
    try {
      final refresh = _refreshNotification;
      if (refresh != null) {
        await refresh();
      } else {
        await ServiceNotificationRefresher().refresh();
      }
    } catch (_) {
      // Best-effort: the next refresh corrects the count.
    }
  }
}
