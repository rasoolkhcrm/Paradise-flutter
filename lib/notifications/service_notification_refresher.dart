// Refreshes the persistent service notification (R-244, D-043;
// card redesign R-345).
//
// The native foreground service shows a fixed card unless Dart
// tells it otherwise, so this refresher rebuilds the content
// from the real state — connected or not, how many new bank SMS
// transactions have no reason assigned yet, the soonest due
// warning (R-345) and the daily dollar + gold rate chips
// (R-271, R-345) — and pushes it to the service through
// BackgroundService. The content itself is built by
// buildServiceNotificationContent (see service_notification.dart),
// so no amount or account identifier can reach a notification
// through this path.
//
// THE COUNT BUG (R-256, found 2026-12-10 from the owner's
// screenshot showing "۸۱ تراکنش جدید" on v1.2.0): the install
// moment was recorded and historical pending reasons were pruned
// ONLY in BankAccountsPage._load and in the background engine.
// The Dashboard — the first screen at every launch — counted the
// raw pending list and pushed it to the notification, and the
// Assets page never pruned either, so the 81 historical entries
// enqueued by v1.1.0's auto-scan were never pruned on the owner's
// phone and every launch re-pushed 81. The prune logic itself was
// correct; it just never ran on his path. So this refresher now
// records the install moment and prunes historical pending
// reasons BEFORE counting, whenever it counts from the ledger:
// every refresh path (dashboard launch, connect, background SMS,
// bank page) now counts the pruned set. Callers that pass an
// explicit count are responsible for pruning first (the Dashboard
// and BankAccountsPage do), so this step is skipped then.
// Best-effort: a prune failure never blocks the refresh.
//
// Call it whenever the state it shows may have changed: when
// the connection flips, when a bank SMS is applied, and when the
// review queue changes. It is best-effort and never throws: a
// stale notification must never break the app. On Windows
// (no foreground service) the native call is a silent no-op.
//
// Everything is injectable so tests can prove the refresh with a
// fake ledger, a fake connection reader and a recording updater,
// without Android and without the server.
library;

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/service_notification.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'dart:async';

import 'package:paradise/sync/data_epoch.dart';

/// Pushes new persistent notification content to the native
/// side. Defaults to BackgroundService.updateServiceNotification.
typedef ServiceNotificationUpdater = Future<void> Function(
  ServiceNotificationContent content,
);

/// Rebuilds the persistent service notification from the real
/// state and pushes it to the foreground service. Never throws.
class ServiceNotificationRefresher {
  ServiceNotificationRefresher({
    LedgerStore? ledger,
    bool Function()? isConnected,
    ServiceNotificationUpdater? update,
    Future<List<Obligation>> Function()? loadObligations,
    Future<List<TgjuPrices>> Function()? loadRatesHistory,
  })  : _ledger = ledger,
        _isConnected = isConnected ?? (() => SupabaseService.isConnected.value),
        _update = update ?? BackgroundService.updateServiceNotification,
        _loadObligations = loadObligations ??
            (() => Phase5Store(JsonStore()).loadObligations()),
        _loadRatesHistory = loadRatesHistory ?? loadPriceHistory;

  final LedgerStore? _ledger;
  final bool Function() _isConnected;
  final ServiceNotificationUpdater _update;
  final Future<List<Obligation>> Function() _loadObligations;
  final Future<List<TgjuPrices>> Function() _loadRatesHistory;

  /// Rebuilds and pushes the notification content. When
  /// [newTransactionCount] is given it is used as-is (callers that
  /// already counted, like the dashboard, pass it to avoid a
  /// second ledger read — those callers prune first, see
  /// DashboardPage and BankAccountsPage); otherwise the
  /// install moment is recorded and historical pending reasons
  /// are pruned first (R-256), then the pending-reason set is
  /// counted from the ledger.
  ///
  /// [obligations] (R-345) feeds the warning row; when omitted
  /// the refresher loads them itself, so every refresh path
  /// (connect flip, background SMS, bank page) keeps the warning
  /// honest instead of wiping it. [rates] (R-271) is the
  /// daily-rate snapshot for the chips — fresh when [ratesFresh]
  /// is true, otherwise the last known cached rates, which the
  /// content marks with their fetch time; when omitted, the
  /// newest price-history entry is used as the cached snapshot
  /// (and the next entry as the change-arrow base), so a refresh
  /// that knows nothing about rates never wipes the chips.
  /// [previousRates] overrides that arrow base. Never throws.
  /// Serialisation (audit F-34): refreshes from many callers
  /// (connect flip, dashboard, background SMS) used to race —
  /// a slow older refresh could overwrite a newer card. Runs
  /// now queue on one chain, and a generation counter drops
  /// a run that a newer refresh superseded before it wrote.
  static Future<void> _chain = Future<void>.value();
  static int _generation = 0;

  /// How old a fetch may be and still count as fresh (F-34):
  /// beyond this the chips carry their fetch time.
  static const Duration ratesFreshWindow = Duration(minutes: 30);

  Future<void> refresh({
    int? newTransactionCount,
    TgjuPrices? rates,
    bool ratesFresh = false,
    TgjuPrices? previousRates,
    List<Obligation>? obligations,
    int? nowMillis,
  }) {
    final generation = ++_generation;
    final run = _chain.then(
      (_) => _refreshNow(
        generation: generation,
        newTransactionCount: newTransactionCount,
        rates: rates,
        ratesFresh: ratesFresh,
        previousRates: previousRates,
        obligations: obligations,
        nowMillis: nowMillis,
      ),
    );
    _chain = run.catchError((_) {});
    return run;
  }

  Future<void> _refreshNow({
    required int generation,
    int? newTransactionCount,
    TgjuPrices? rates,
    bool ratesFresh = false,
    TgjuPrices? previousRates,
    List<Obligation>? obligations,
    int? nowMillis,
  }) async {
    final epoch = DataEpoch.capture();
    try {
      final int count;
      if (newTransactionCount != null) {
        count = newTransactionCount;
      } else {
        final ledger = _ledger ?? LedgerStore(backend: JsonStore());
        try {
          await ledger.recordInstallMomentIfAbsent();
          await ledger.pruneHistoricalPendingReasons();
        } catch (_) {
          // A prune failure must never block the refresh: the
          // count below is then the unpruned set, as before.
        }
        final pending = await ledger.pendingReasonDocuments();
        count = pending.length;
      }
      String? warning;
      try {
        final dues = obligations ?? await _loadObligations();
        warning = notificationWarningLine(
          dues,
          nowMillis ?? DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {
        // No warning row this refresh; the rest still updates.
      }
      var effectiveRates = rates;
      // F-34: fresh only with a real, recent fetch time. A
      // caller claiming fresh for cached/old rates (or the old
      // default) no longer hides the fetch time.
      final nowForRates = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
      var effectiveFresh = ratesFresh &&
          rates != null &&
          rates.fetchedAtMillis > 0 &&
          nowForRates - rates.fetchedAtMillis <=
              ratesFreshWindow.inMilliseconds &&
          rates.fetchedAtMillis - nowForRates <=
              ratesFreshWindow.inMilliseconds;
      var effectivePrevious = previousRates;
      if (effectiveRates == null || effectivePrevious == null) {
        try {
          final history = await _loadRatesHistory();
          if (effectiveRates == null && history.isNotEmpty) {
            effectiveRates = history.first;
            effectiveFresh = false;
            effectivePrevious ??= history.length > 1 ? history[1] : null;
          } else if (effectivePrevious == null && history.isNotEmpty) {
            // Fresh rates were just recorded at the head of the
            // history by the caller; the arrow base is the first
            // entry that is not the fresh snapshot itself.
            for (final entry in history) {
              if (entry.fetchedAtMillis != effectiveRates!.fetchedAtMillis) {
                effectivePrevious = entry;
                break;
              }
            }
          }
        } catch (_) {
          // No chips this refresh; the rest still updates.
        }
      }
      final content = buildServiceNotificationContent(
        connected: _isConnected(),
        newTransactionCount: count,
        warningLine: warning,
        rateChips: buildNotificationRateChips(
          rates: effectiveRates,
          fresh: effectiveFresh,
          previous: effectivePrevious,
        ),
      );
      // F-31: never re-store a pre-wipe card after the wipe
      // cleared the native stored content.
      if (!DataEpoch.isCurrent(epoch)) return;
      // F-34: a newer refresh superseded this one while it
      // loaded; its card wins, this stale write is dropped.
      if (generation != _generation) return;
      await _update(content);
    } catch (_) {
      // Best-effort: the notification keeps its previous content.
    }
  }
}
