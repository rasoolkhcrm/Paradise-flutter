// Persistent service notification — what it says (R-244, D-043;
// premium layout R-250, D-049; owner-approved card redesign
// R-345, 2026-12-13).
//
// The owner iterated the design in the interactive prototype
// and approved the final card («خوب شد» + tweaks): a slim,
// compact, premium card — no big green header band, no green
// side line, a subtle dark gradient, the white palm icon, a
// live status line, the pending-transaction headline, an amber
// warning row when a due needs attention, dollar + gold as two
// small rate chips (no charts), and the standing «مشاهده» /
// «ثبت دلیل» actions. The word «سوپابیس» must NOT appear
// anywhere in the notification (owner's explicit order
// 2026-12-13 — the old text said «متصل به سوپابیس»); the status
// now says «متصل • در حال بررسی پیامک‌ها», with an honest
// offline variant when disconnected.
//
// The text is built here, in pure Dart, so tests can prove
// every state without Android; the native side
// (ParadiseForegroundService) renders these fields into the
// custom RemoteViews card and keeps title/body as the plain
// fallback text:
//
// - Connected, nothing pending:
//   title "پایش پیامک فعال است",
//   status "متصل • در حال بررسی پیامک‌ها"
// - Connected, N new transactions:
//   title "N تراکنش جدید", same status line
// - Offline, nothing pending:
//   title "آفلاین", status "آفلاین — به‌محض اتصال همگام می‌شود"
// - Offline, N new transactions:
//   title "N تراکنش جدید", same offline status line
//
// "Connected" means Supabase.initialize() really succeeded
// (SupabaseService.isConnected); before the first successful
// connect the status is honestly offline — the text never claims
// a connection that does not exist.
//
// "New transactions" is the existing pending-reason set: bank SMS
// transactions that arrived AFTER the app was installed and have
// no reason assigned yet (LedgerStore.pendingReasonDocuments,
// gated by the install moment, R-248). Historical SMS already in
// the inbox at install time never enqueue a pending reason, so
// they can never inflate this count. The owner corrected the
// wording on 2026-12-10: the line says "N تراکنش جدید" and never
// "بدون دلیل" — only the wording changed, the counted set is the
// same.
//
// The warning row (R-345) reuses the existing due-alert rule
// (due_alerts.dart: cheques alert at 3 days, other obligations
// at 7 days, overdue always) and names only the kind and the
// relative day — never an amount, a title or a cheque number.
//
// What never appears here: no amount of the owner's money, no
// account number, no card number, no Sheba. This builder takes
// only a count, a warning line and public market rates, so an
// amount cannot be passed by mistake — the same rule as
// ParadiseNotifications (R-020, D-020).
//
// Daily rates (R-271, chips R-345): the public dollar + gold
// summary as two compact chips when the dashboard knows one
// (fresh or cached-with-time). Those are market rates, not the
// owner's money, so the no-amount rule still holds — the chips
// are built from the fetched quotes only, a change arrow is
// shown only against a real previous quote, and a stale summary
// always carries its fetch time in the plain body.
library;

import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_format.dart';

/// The structured content of the persistent service
/// notification (R-345): the native card renders [title],
/// [statusLine], [warningLine] and the two rate chips;
/// [body] is the plain-text fallback (collapsed shade,
/// lock screen, RemoteViews failure) carrying the same facts.
class ServiceNotificationContent {
  const ServiceNotificationContent({
    required this.title,
    required this.body,
    required this.statusLine,
    required this.connected,
    required this.pendingCount,
    this.warningLine,
    this.dollarChip,
    this.goldChip,
  });

  final String title;
  final String body;
  final String statusLine;
  final bool connected;
  final int pendingCount;

  /// Amber warning row text (R-345), or null when no due needs
  /// attention. Kind + relative day only, never an amount.
  final String? warningLine;

  /// Compact rate chips (R-345), e.g. "دلار ۲۹۱٬۰۰۰ تومان ↑".
  /// Null when that quote is unknown; the chip row hides when
  /// both are null.
  final String? dollarChip;
  final String? goldChip;
}

/// The two rate chips for the notification card (R-345).
class NotificationRateChips {
  const NotificationRateChips({this.dollar, this.gold, this.staleNote});

  final String? dollar;
  final String? gold;

  /// "آخرین نرخ: …" when the quotes are cached, else null. It
  /// rides in the plain body so a stale rate is never shown
  /// without its fetch time (R-271).
  final String? staleNote;
}

/// Builds the persistent notification content for the given
/// state. [newTransactionCount] is the number of new bank SMS
/// transactions with no reason assigned yet — post-install only
/// (R-248), so historical inbox transactions never inflate it;
/// negative counts are treated as zero. The title is a headline
/// ("N تراکنش جدید", the monitoring line, or "آفلاین"), never a
/// repeated app name and never the technical service name; the
/// result never contains an amount of the owner's money or any
/// account identifier.
///
/// [warningLine] (R-345) is the due-warning row from
/// notificationWarningLine (due_alerts.dart) — shown as its own
/// amber line when present, omitted cleanly when null.
/// [rateChips] (R-345) carries the public dollar + gold chips
/// from [buildNotificationRateChips]; the plain [body] joins
/// status, warning, chips and the stale note so every fact on
/// the card also exists in the fallback text.
ServiceNotificationContent buildServiceNotificationContent({
  required bool connected,
  required int newTransactionCount,
  String? warningLine,
  NotificationRateChips? rateChips,
}) {
  final count = newTransactionCount < 0 ? 0 : newTransactionCount;
  final statusLine = connected
      ? 'متصل • در حال بررسی پیامک‌ها'
      : 'آفلاین — به‌محض اتصال همگام می‌شود';
  final title = count > 0
      ? '${toFaDigits('$count')} تراکنش جدید'
      : connected
          ? 'پایش پیامک فعال است'
          : 'آفلاین';
  final warning = (warningLine == null || warningLine.trim().isEmpty)
      ? null
      : warningLine.trim();
  final bodyParts = <String>[
    statusLine,
    if (warning != null) warning,
    if (rateChips?.dollar != null) rateChips!.dollar!,
    if (rateChips?.gold != null) rateChips!.gold!,
    if (rateChips?.staleNote != null) rateChips!.staleNote!,
  ];
  return ServiceNotificationContent(
    title: title,
    body: bodyParts.join(' • '),
    statusLine: statusLine,
    connected: connected,
    pendingCount: count,
    warningLine: warning,
    dollarChip: rateChips?.dollar,
    goldChip: rateChips?.gold,
  );
}

/// One rate chip, e.g. "دلار ۲۹۱٬۰۰۰ تومان ↑". The arrow is
/// shown only when a real [previousRial] quote exists and
/// differs — never a faked direction (R-345).
String _rateChip(String label, int priceRial, int? previousRial) {
  final arrow = previousRial == null || previousRial == priceRial
      ? ''
      : priceRial > previousRial
          ? ' ↑'
          : ' ↓';
  return '$label ${formatTomanWithUnit(priceRial)}$arrow';
}

/// Dollar + gold chips for the notification card (R-345),
/// replacing the old one-line rate summary (R-271) on the card
/// while keeping its rules: public market rates only, Persian
/// digits with the ٬ separator, تومان after the amount, no
/// charts. [previous] is the previous real quote set (price
/// history) for the change arrows; null omits the arrows.
/// Returns empty chips when [rates] is null or holds neither
/// quote, so the caller omits the row cleanly. A stale (cached,
/// [fresh] false) set always carries its fetch time in
/// [NotificationRateChips.staleNote] — "آخرین نرخ: ۱۹ آذر،
/// ۱۲:۳۴" — so a rate is never shown without its time when it
/// is stale. A fresh set needs no time: it was fetched a
/// moment ago.
NotificationRateChips buildNotificationRateChips({
  required TgjuPrices? rates,
  required bool fresh,
  TgjuPrices? previous,
}) {
  if (rates == null) {
    return const NotificationRateChips();
  }
  final dollar = rates.priceRialFor(dollarRateKey);
  final gold = rates.priceRialFor(goldRateKey);
  if (dollar == null && gold == null) {
    return const NotificationRateChips();
  }
  return NotificationRateChips(
    dollar: dollar == null
        ? null
        : _rateChip('دلار', dollar, previous?.priceRialFor(dollarRateKey)),
    gold: gold == null
        ? null
        : _rateChip(
            'طلای ۱۸ عیار',
            gold,
            previous?.priceRialFor(goldRateKey),
          ),
    staleNote: fresh
        ? null
        : 'آخرین نرخ: ${formatDateTimeMillis(rates.fetchedAtMillis, 'fa')}',
  );
}
