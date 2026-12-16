// Local notifications — what the owner is told, and what never
// leaves the app (R-020, D-020).
//
// Two notifications exist:
// - A new bank transaction: bank name and direction (money in /
//   money out) ONLY. No amount ever appears in a notification title
//   or body — amounts stay inside the app, never on the lock screen.
//   The caller passes only the bank display name and the direction;
//   this class has no amount parameter at all, so an amount cannot
//   be passed by mistake.
// - A sync problem: the outbox upload failed repeatedly (one entry
//   reached 3 failed attempts). The body says sync is failing and
//   the data is still safely queued on the device — it never names
//   an amount, an account, or a bank.
//
// Delivery is the platform channel already in the project
// (BackgroundService.showNotification -> the native notification
// manager), not a new plugin: the notification needs no scheduling,
// no actions and no payload, only "show this text now", and the
// channel already exists for the foreground service. The sender is
// injectable so tests can record exactly what would be shown —
// including proving no amount ever appears.
//
// Text the owner sees is Persian. All project files stay in English
// except user-visible strings, which live here as literals on purpose:
// the app is Persian-only and hardcoded Persian strings are the
// accepted design (owner decision D-051, 2026-12-10); there is no
// locale-file refactor and no locales/fa.json.

import 'package:paradise/background/background_service.dart';
import 'package:paradise/ui/paradise_format.dart';

/// Sends a notification. The default sender is the native platform
/// channel; tests inject a recording fake.
typedef NotificationSender = Future<void> Function({
  required String title,
  required String body,
  required String kind,
  String? itemKey,
});

/// Local notifications for new bank transactions and sync problems.
class ParadiseNotifications {
  ParadiseNotifications({NotificationSender? sender})
      : _sender = sender ?? _defaultSender;

  /// The default sender: posts through the native channel.
  static Future<void> _defaultSender({
    required String title,
    required String body,
    required String kind,
    String? itemKey,
  }) {
    return BackgroundService.showNotification(
      title: title,
      body: body,
      kind: kind,
      itemKey: itemKey,
    );
  }

  /// The shared notifications. The default sender posts through the
  /// native channel; before the service exists it is a silent no-op.
  static final ParadiseNotifications instance = ParadiseNotifications();

  final NotificationSender _sender;

  /// A new bank transaction arrived. [bankName] is the display name
  /// (for example 'بانک تجارت'), [moneyIn] is true for a deposit and
  /// false for a withdrawal. There is deliberately no amount
  /// parameter: no amount may ever appear in a notification.
  /// The title is the headline "تراکنش جدید" (R-250): Android
  /// already shows the app name in the notification header, so
  /// repeating "Paradise" as the title wastes the line.
  Future<void> showTransaction({
    required String bankName,
    required bool moneyIn,
    String? itemKey,
  }) {
    final direction = moneyIn ? 'واریز' : 'برداشت';
    return _sender(
      title: 'تراکنش جدید',
      body: '$bankName • $direction',
      kind: 'transaction',
      // Distinct notification id per transaction (F-35): a
      // second alert must not overwrite the first.
      itemKey: itemKey,
    );
  }

  /// The outbox upload failed repeatedly: one entry reached 3 failed
  /// attempts. The data is still safely queued on the device; the
  /// owner is told sync is failing so they can check the internet,
  /// not that anything was lost.
  Future<void> showSyncProblem({required int failedCount}) {
    final count =
        failedCount == 1 ? 'یک مورد' : '${toFaDigits('$failedCount')} مورد';
    return _sender(
      title: 'همگام‌سازی',
      body:
          'همگام‌سازی با مشکل روبرو شد؛ $count هنوز ارسال نشده، روی گوشی محفوظ است و خودش دوباره تلاش می‌کند.',
      kind: 'sync',
    );
  }

  /// One obligation is due soon (old R-104, D-032, audit
  /// F-35). The body is the kind + relative day line only —
  /// never the user-typed title, which can carry an amount or
  /// a number onto the lock screen. [itemKey] gives each
  /// obligation its own notification id.
  Future<void> showDueAlert({
    required String body,
    required String itemKey,
  }) {
    return _sender(
      title: 'سررسید نزدیک است',
      body: body,
      kind: 'due',
      itemKey: itemKey,
    );
  }
}
