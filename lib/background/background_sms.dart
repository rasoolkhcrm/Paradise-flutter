// Background SMS application (old R-020, D-021).
//
// Entry point for the background Flutter engine the Android
// foreground service starts when a bank SMS arrives while the app
// process is dead. The engine runs `smsBackgroundMain` (see
// lib/main.dart), which calls [backgroundSmsMain] here: it reads
// the inbox through the native SMS channel and applies every
// message to the ledger, exactly like the in-app re-scan — so a
// message is never lost and never applied twice (the ledger
// dedupes by SMS hash). The foreground service destroys the
// engine when the work is done (see ParadiseForegroundService).
//
// Gate (F-03): this runs only after the owner has unlocked with
// the PIN at least once — [BackgroundProcessingGate] is checked
// first, before any SMS permission check or inbox read. The
// receivers check the same flag natively before starting the
// engine at all; this Dart check is the second layer, so a
// stray engine start still does no work.
library;

import 'dart:async';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sms/sms_sweep.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sms_sync_enqueue.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Applies the whole inbox to the ledger from a background engine.
/// Returns the number of messages that changed an account. Never
/// throws: a background entry point must not crash the engine.
///
/// F-03: the gate is checked FIRST, before the SMS permission, the
/// inbox read or any ledger write. When the owner has never
/// unlocked with the PIN (or the PIN record is gone or corrupt),
/// this returns 0 at once: the SMS stays in the system inbox,
/// untouched, until the owner opens the app and the foreground
/// re-scan applies it.
/// [prefs] and [auth] are injectable so tests can drive the gate
/// with a fake PIN store; production passes neither, and the gate
/// reads the real stores.
Future<int> backgroundSmsMain({
  SmsService? smsService,
  SharedPreferences? prefs,
  PinAuth? auth,
}) async {
  try {
    if (!await BackgroundProcessingGate.isEnabled(prefs: prefs, auth: auth)) {
      return 0;
    }
    final sms = smsService ?? SmsService();
    if (!sms.supportsSms) {
      return 0;
    }
    if (!await sms.isPermissionGranted) {
      return 0;
    }
    // R-248: the install moment is recorded (and any historical
    // pending reasons pruned) before anything is applied, so a
    // transaction from an SMS that predates the install never asks
    // for a reason. Best-effort: the apply below must not depend
    // on it.
    try {
      final ledger = LedgerStore(backend: JsonStore());
      await ledger.recordInstallMomentIfAbsent();
      await ledger.pruneHistoricalPendingReasons();
    } catch (_) {
      // The moment is recorded again on the next launch or scan.
    }
    // Checkpoint-driven sweep (R-123): pages the inbox until the
    // last scan's checkpoint instead of stopping after the newest
    // 500, so no message is missed; only fresh messages are
    // returned and applied.
    final sweep = SmsSweep(
      readPage: ({required int limit, int? beforeDateMillis}) =>
          sms.readInbox(limit: limit, beforeDateMillis: beforeDateMillis),
      store: SharedPreferencesSmsCheckpointStore(),
    );
    // Load the durable outbox in THIS isolate before applying
    // (audit Batch 1, item 11): transactions captured here are
    // enqueued for sync below, and enqueueing into a
    // never-initialised in-memory queue would lose them when
    // the engine is destroyed. Loading first also means the
    // queue this isolate writes back still contains every
    // entry queued before it started. Best-effort: if the load
    // fails the SMS still applies to the ledger (the source of
    // truth) and the next foreground snapshot re-enqueues it.
    try {
      await PersistentOutbox.init();
    } catch (_) {
      // Apply anyway; the foreground snapshot rebuilds the queue.
    }
    // Checkpoint-after-apply (audit F-03): the sweep advances
    // the checkpoint only once applyInboxToLedger completes for
    // the whole batch. An apply failure (or this engine being
    // destroyed mid-apply) leaves the checkpoint untouched, so
    // the next sweep re-delivers and the ledger dedupe makes
    // that safe. The failure is caught here, not fatal: whatever
    // did apply still flushes and refreshes below.
    var changed = 0;
    final stopwatch = Stopwatch()..start();
    try {
      await sweep.run(
        apply: (inbox) async {
          changed = await applyInboxToLedger(
            inbox,
            outbox: PersistentOutbox.instance,
          );
        },
      );
    } on SmsApplyFailure catch (failure) {
      // Checkpoint held by the sweep; re-delivery next run.
      // Whatever did apply still counts for the refresh below.
      changed = failure.changed;
    } catch (_) {
      // Checkpoint held by the sweep; re-delivery next run.
    }
    // F-09: the engine must not report done until the queued
    // outbox writes are durable — the entries enqueued above
    // included. The engine never exits with a save still in
    // flight, so a captured transaction's sync entry survives
    // the engine's destruction and uploads on the next sync
    // run (connect, connectivity regain, or app open).
    await PersistentOutbox.instance.flush();
    if (changed > 0) {
      // New transactions landed while the app was closed (R-244):
      // the persistent notification must show the new count even
      // though no screen is open.
      //
      // R-255: this engine used to never initialise Supabase, so
      // its isolate always read isConnected == false and every
      // background refresh OVERWROTE a good connected
      // text with an "آفلاین" one — that is how the owner's
      // lock screen went back to offline after a bank SMS arrived
      // while the app was closed. So before refreshing, the engine
      // now attempts a best-effort Supabase connect (20-second
      // cap, never throws): when the network is up the refresh
      // honestly reports connected, and when it is not, the
      // offline text is honest too. The SMS work above never
      // waits for this. The cap is 20 seconds, not 5 (R-268):
      // on the owner's slow network path the 5-second cap cut
      // off almost every background connect before the probe
      // plus GoTrue restore could finish, so the refresh always
      // read offline. A dead network still fails fast through
      // the probe inside initialize().
      // Time budgets compose (audit F-03): the native watchdog
      // destroys this engine 60 s after start and the broadcast
      // fallback keeps the process for 50 s, so the connect gets
      // at most its usual 20 s AND at most what is left of a
      // 45-second Dart budget — a slow sweep/apply shrinks the
      // connect instead of silently overrunning both native
      // bounds. Skipping the connect only means the refresh
      // honestly reports offline this once.
      final connectTimeout = backgroundConnectTimeout(stopwatch.elapsed);
      try {
        if (connectTimeout > Duration.zero) {
          await SupabaseService.instance.initialize().timeout(
                connectTimeout,
              );
        }
      } catch (_) {
        // Offline: the refresh below reports offline honestly.
      }
      // Best-effort: the refresher never throws.
      await ServiceNotificationRefresher().refresh();
    }
    return changed;
  } catch (_) {
    return 0;
  }
}

/// Applies already-read inbox messages to the ledger (R-246):
/// oldest first, body-only bank detection, OTP/ad ignored, and —
/// since confirm-first discovery — a message for an unknown
/// account is recorded as a discovered candidate instead of
/// creating the account. The same shared path as the in-app
/// re-scan in BankAccountsPage, so both paths behave the same.
/// When [outbox] is given, every message that changed an
/// account is also enqueued for sync (audit Batch 1, item 11)
/// through the shared helper the foreground paths use.
/// Returns how many messages changed an account. [ledger] and
/// [discovery] are injectable for tests.
///
/// Per-message failures do not abort the batch, but they are NOT
/// swallowed (audit F-03): after every message was attempted, a
/// [SmsApplyFailure] is thrown when any failed, so the sweep
/// holds its checkpoint and the failed messages are re-delivered
/// next time instead of being skipped forever.
Future<int> applyInboxToLedger(
  List<SmsRecord> inbox, {
  LedgerStore? ledger,
  AccountDiscoveryStore? discovery,
  SyncOutbox? outbox,
}) async {
  final store = ledger ?? LedgerStore(backend: JsonStore());
  var changed = 0;
  var failures = 0;
  final sorted = List<SmsRecord>.from(inbox)
    ..sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
  for (final message in sorted) {
    try {
      if (await applySmsToLedger(
        store,
        message,
        discovery: discovery,
        outbox: outbox,
      )) {
        changed++;
      }
    } catch (_) {
      failures++;
      continue;
    }
  }
  if (failures > 0) {
    throw SmsApplyFailure(changed: changed, failures: failures);
  }
  return changed;
}

/// How long the background engine may spend connecting before
/// the notification refresh (audit F-03). The usual cap is 20 s
/// (R-268, slow network path), but the whole Dart run budgets
/// 45 s so it reports done inside the native bounds (50 s
/// broadcast fallback, 60 s watchdog — see BackgroundSmsEngine
/// and ParadiseSmsReceiver). Returns [Duration.zero] when the
/// sweep/apply already used the budget: skip the connect.
Duration backgroundConnectTimeout(Duration elapsed) {
  const budget = Duration(seconds: 45);
  const cap = Duration(seconds: 20);
  final remaining = budget - elapsed;
  if (remaining <= const Duration(seconds: 1)) {
    return Duration.zero;
  }
  return remaining < cap ? remaining : cap;
}

/// Applies one SMS to its account through the ledger. Returns true
/// when the account balance may have changed. OTP and advertising
/// messages are ignored; a message for an unknown account is
/// recorded as a discovered candidate (R-246) — no account is
/// created and no transaction is booked until the owner confirms
/// it on the discovery review page; a message that is neither a
/// transaction nor a balance statement changes nothing.
Future<bool> applySmsToLedger(
  LedgerStore ledger,
  SmsRecord message, {
  AccountDiscoveryStore? discovery,
  SyncOutbox? outbox,
}) async {
  final result = await applyOrDiscover(
    ledger: ledger,
    discovery: discovery ?? AccountDiscoveryStore(),
    message: message,
  );
  final changed =
      result.outcome == SmsApplyOutcome.applied && result.balanceChanged;
  if (changed && outbox != null && result.account != null) {
    // Queue the captured transaction (and the account's newest
    // balance) for upload, exactly like a live foreground SMS.
    // Without this the transaction reached the server only
    // after the next foreground re-scan snapshot.
    await enqueueSmsSync(
      ledger: ledger,
      outbox: outbox,
      account: result.account!,
      message: message,
    );
  }
  return changed;
}

/// Thrown by [applyInboxToLedger] when at least one message
/// failed to apply (audit F-03). Carries how many messages did
/// change an account, so the caller can still flush and refresh
/// for those while the sweep holds its checkpoint.
class SmsApplyFailure implements Exception {
  const SmsApplyFailure({required this.changed, required this.failures});

  final int changed;
  final int failures;

  @override
  String toString() => 'SmsApplyFailure: $failures message(s) failed to apply '
      '($changed changed); checkpoint must not advance';
}
