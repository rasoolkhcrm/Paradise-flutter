// Refreshes the persistent service notification (R-244, D-043).
//
// The native foreground service shows a fixed text unless Dart
// tells it otherwise, so this refresher rebuilds the text from
// the real state — Supabase connected or not, how many new bank
// SMS transactions have no reason assigned yet, and (R-271) the
// daily dollar + gold rates when the caller knows them — and
// pushes it to the service through BackgroundService. The text
// itself is built by buildServiceNotificationContent (see
// service_notification.dart), so no amount or account identifier
// can reach a notification through this path.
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
// Supabase connects, when a bank SMS is applied, and when the
// review queue changes. It is best-effort and never throws: a
// stale notification text must never break the app. On Windows
// (no foreground service) the native call is a silent no-op.
//
// Everything is injectable so tests can prove the refresh with a
// fake ledger, a fake connection reader and a recording updater,
// without Android and without Supabase.
library;

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/notifications/service_notification.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/supabase/supabase_service.dart';

/// Pushes a new persistent notification text to the native side.
/// Defaults to BackgroundService.updateServiceNotification.
typedef ServiceNotificationUpdater =
    Future<void> Function({
      required String title,
      required String body,
    });

/// Rebuilds the persistent service notification from the real
/// state and pushes it to the foreground service. Never throws.
class ServiceNotificationRefresher {
  ServiceNotificationRefresher({
    LedgerStore? ledger,
    bool Function()? isConnected,
    ServiceNotificationUpdater? update,
  }) : _ledger = ledger,
       _isConnected =
           isConnected ?? (() => SupabaseService.isConnected.value),
       _update =
           update ?? BackgroundService.updateServiceNotification;

  final LedgerStore? _ledger;
  final bool Function() _isConnected;
  final ServiceNotificationUpdater _update;

  /// Rebuilds and pushes the notification text. When
  /// [newTransactionCount] is given it is used as-is (callers that
  /// already counted, like the dashboard, pass it to avoid a
  /// second ledger read — those callers prune first, see
  /// DashboardPage and BankAccountsPage); otherwise the
  /// install moment is recorded and historical pending reasons
  /// are pruned first (R-256), then the pending-reason set is
  /// counted from the ledger. [rates] (R-271) is the daily-rate
  /// snapshot to show in the body — fresh when [ratesFresh] is
  /// true, otherwise the last known cached rates, which the
  /// summary marks with their fetch time; null omits the rates
  /// cleanly. Never throws.
  Future<void> refresh({
    int? newTransactionCount,
    TgjuPrices? rates,
    bool ratesFresh = true,
  }) async {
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
      final content = buildServiceNotificationContent(
        connected: _isConnected(),
        newTransactionCount: count,
        rateSummary: buildNotificationRateSummary(
          rates: rates,
          fresh: ratesFresh,
        ),
      );
      await _update(title: content.title, body: content.body);
    } catch (_) {
      // Best-effort: the notification keeps its previous text.
    }
  }
}
