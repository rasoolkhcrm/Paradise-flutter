// Due-date bell notifications (R-017, old R-104, old R-154, D-032).
//
// Obligations due soon must reach the owner without opening the
// app: the dashboard bell shows how many dues need attention, and
// one local notification fires for dues coming up. The alert rule
// is the old one (old R-104): deal payment plans due within 7 days
// or overdue, with cheque alerts re-firing at 3 days.
//
// One notification per day per obligation at most: notified
// obligations are recorded in SharedPreferences under
// [DueAlertService.storageKey] as {obligationId: 'yyyy-mm-dd'}, so
// opening the dashboard ten times does not notify ten times. A due
// that is still open tomorrow notifies again tomorrow — a reminder
// that stops repeating is not a reminder.
//
// Notification text follows the same discipline as the other
// notifications (D-020): no amounts ever appear. The body names
// only the count and the soonest title.
library;

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/ui/paradise_format.dart';

/// The alert rule (old R-104), pure and testable: cheques alert at
/// 3 days, everything else at 7 days; overdue always alerts;
/// settled never alerts. Mirrors Obligation.needsAlert, which reads
/// the clock itself.
bool dueAlertDue(Obligation obligation, int nowMillis) {
  if (obligation.isSettled || obligation.dueDateMillis == 0) {
    return false;
  }
  if (obligation.dueDateMillis < nowMillis) return true;
  final days =
      obligation.kind == 'cheque' ? chequeAlertDays : obligationDueSoonDays;
  return obligation.dueWithin(days, nowMillis);
}

/// Obligations needing an alert right now, soonest first.
List<Obligation> dueAlertCandidates(
  List<Obligation> obligations,
  int nowMillis,
) {
  final candidates =
      obligations.where((o) => dueAlertDue(o, nowMillis)).toList();
  candidates.sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
  return candidates;
}

/// The persistent-notification warning row (R-345): when a due
/// needs attention under the same alert rule as the bell
/// ([dueAlertCandidates]), the soonest one becomes one short
/// amber line on the notification card, e.g. «چک سررسید فردا
/// است». Kind + relative day only — never an amount, a title or
/// a cheque number (D-020). Null when nothing needs attention,
/// so the row hides cleanly. The relative day is a calendar-day
/// difference, so "tomorrow" means the next calendar day.
String? notificationWarningLine(
  List<Obligation> obligations,
  int nowMillis,
) {
  final candidates = dueAlertCandidates(obligations, nowMillis);
  if (candidates.isEmpty) return null;
  final soonest = candidates.first;
  final kindLabel = switch (soonest.kind) {
    'cheque' => 'چک',
    'installment' => 'قسط',
    _ => 'بدهی',
  };
  final now = DateTime.fromMillisecondsSinceEpoch(nowMillis);
  final due = DateTime.fromMillisecondsSinceEpoch(soonest.dueDateMillis);
  final days = DateTime(due.year, due.month, due.day)
      .difference(DateTime(now.year, now.month, now.day))
      .inDays;
  return switch (days) {
    < 0 => '$kindLabel سررسید گذشته است',
    0 => '$kindLabel سررسید امروز است',
    1 => '$kindLabel سررسید فردا است',
    _ => '$kindLabel تا ${toFaDigits('$days')} روز دیگر سررسید می‌شود',
  };
}

/// Due reminders (old R-167): not done and due now or earlier.
/// A reminder due in the future is not due yet.
int dueReminderCount(List<Reminder> reminders, int nowMillis) {
  return reminders.where((r) => !r.done && r.dueDateMillis <= nowMillis).length;
}

/// Bell badge total (old R-167, old R-104): obligation alerts
/// plus due reminders. The bell counts everything that needs the
/// owner's attention, not obligations alone.
int dueBadgeCount(
  List<Obligation> obligations,
  List<Reminder> reminders,
  int nowMillis,
) {
  return dueAlertCandidates(obligations, nowMillis).length +
      dueReminderCount(reminders, nowMillis);
}

/// Checks dues and notifies once per obligation per day.
class DueAlertService {
  DueAlertService(
      {SharedPreferences? prefs, ParadiseNotifications? notifications})
      : _prefs = prefs,
        _notifications = notifications ?? ParadiseNotifications.instance {
    _load();
  }

  /// SharedPreferences key holding {obligationId: 'yyyy-mm-dd'}.
  static const String storageKey = 'due_alerts_notified_v1';

  static DueAlertService? _instance;

  static DueAlertService get instance => _instance ??= DueAlertService();

  static Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _instance = DueAlertService(prefs: prefs);
  }

  final SharedPreferences? _prefs;
  final ParadiseNotifications _notifications;
  final Map<String, String> _notified = {};

  /// Obligation ids recorded as notified (test/diagnostic view).
  Map<String, String> get notifiedForTest => Map.unmodifiable(_notified);

  /// Clears the in-memory notified map AND its stored record
  /// (audit F-31): deleting only the stored key left the map
  /// alive, and the next check re-saved the wiped obligation
  /// ids back into SharedPreferences.
  Future<void> clearForWipe() async {
    _notified.clear();
    try {
      await _prefs?.remove(storageKey);
    } catch (_) {
      // The wipe also removes the key itself; the in-memory
      // clear above is the part only this service can do.
    }
  }

  /// Clears the shared instance when one exists, without
  /// creating it (the wipe must not instantiate services).
  static Future<void> clearInstanceForWipe() async {
    await _instance?.clearForWipe();
  }

  void _load() {
    final prefs = _prefs;
    if (prefs == null) return;
    try {
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      for (final entry in decoded.entries) {
        if (entry.value is String) {
          _notified[entry.key] = entry.value as String;
        }
      }
    } catch (_) {
      return;
    }
  }

  void _save() {
    final prefs = _prefs;
    if (prefs == null) return;
    try {
      prefs.setString(storageKey, jsonEncode(_notified));
    } catch (_) {
      // The in-memory record keeps working for this launch.
    }
  }

  static String _dayKey(int nowMillis) {
    final date = DateTime.fromMillisecondsSinceEpoch(nowMillis);
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  /// Notifies once for the dues that need an alert and have not
  /// been notified today. Sends a single summary notification
  /// (count + soonest title, never an amount) and records every
  /// candidate as notified today. Returns how many dues the
  /// notification covered. Never throws.
  Future<int> checkAndNotify(
    List<Obligation> obligations, {
    int? nowMillis,
  }) async {
    final epoch = DataEpoch.capture();
    try {
      final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
      final candidates = dueAlertCandidates(obligations, now);
      final today = _dayKey(now);
      final fresh = candidates.where((o) => _notified[o.id] != today).toList();
      if (fresh.isEmpty) return 0;
      // F-31: a wipe began; post no alert for wiped dues and
      // record nothing back.
      if (!DataEpoch.isCurrent(epoch)) return 0;
      // One notification per obligation (F-35): distinct ids,
      // kind + relative day only, never the user title.
      for (final obligation in fresh) {
        await _notifications.showDueAlert(
          body:
              notificationWarningLine([obligation], now) ?? 'سررسید نزدیک است',
          itemKey: obligation.id,
        );
      }
      if (!DataEpoch.isCurrent(epoch)) return 0;
      for (final obligation in fresh) {
        _notified[obligation.id] = today;
      }
      _save();
      return fresh.length;
    } catch (_) {
      return 0;
    }
  }
}

/// Background due-alert schedule (audit F-35): due alerts
/// used to fire only from dashboard load, so a phone that
/// never opened the dashboard never warned. This timer
/// checks on start and then periodically while the process
/// lives (the foreground service keeps it alive); the
/// once-per-day-per-obligation record still applies.
/// Started after gate+PIN (main onUnlocked), stopped on
/// permission revocation (F-33).
class DueAlertScheduler {
  DueAlertScheduler({
    DueAlertService? service,
    Future<List<Obligation>> Function()? loadObligations,
    this.interval = const Duration(hours: 6),
  })  : _service = service,
        _loadObligations = loadObligations ??
            (() => Phase5Store(JsonStore()).loadObligations());

  static final DueAlertScheduler instance = DueAlertScheduler();

  final DueAlertService? _service;
  final Future<List<Obligation>> Function() _loadObligations;
  final Duration interval;
  Timer? _timer;

  bool get isRunning => _timer != null;

  /// Starts (idempotent) and checks once immediately.
  void start() {
    if (_timer != null) return;
    unawaited(checkNow());
    _timer = Timer.periodic(interval, (_) => unawaited(checkNow()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// One check; never throws.
  Future<void> checkNow() async {
    try {
      final obligations = await _loadObligations();
      await (_service ?? DueAlertService.instance).checkAndNotify(obligations);
    } catch (_) {
      // Best-effort: the dashboard check remains a fallback.
    }
  }
}
