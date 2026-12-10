// Refreshes the persistent service notification (R-244, D-043).
//
// The native foreground service shows a fixed text unless Dart
// tells it otherwise, so this refresher rebuilds the text from
// the real state — Supabase connected or not, and how many new
// bank SMS transactions have no reason assigned yet — and pushes
// it to the service through BackgroundService. The text itself is
// built by buildServiceNotificationContent (see
// service_notification.dart), so no amount or account identifier
// can reach a notification through this path.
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
  /// second ledger read); otherwise the pending-reason set is
  /// counted from the ledger. Never throws.
  Future<void> refresh({int? newTransactionCount}) async {
    try {
      final int count;
      if (newTransactionCount != null) {
        count = newTransactionCount;
      } else {
        final pending = await (_ledger ?? LedgerStore(backend: JsonStore()))
            .pendingReasonDocuments();
        count = pending.length;
      }
      final content = buildServiceNotificationContent(
        connected: _isConnected(),
        newTransactionCount: count,
      );
      await _update(title: content.title, body: content.body);
    } catch (_) {
      // Best-effort: the notification keeps its previous text.
    }
  }
}
