// Persistent service notification — what it says (R-244, D-043;
// premium layout R-250, D-049).
//
// The owner saw the old text on his lock screen ("پارادایس در حال
// اجراست — پیامک‌های بانکی بررسی می‌شوند") and said he does not
// want it: the persistent notification must instead show a live
// status element proving the app is monitoring and connected to
// Supabase, plus how many new transactions are waiting.
//
// The title is a real headline, not a repeated app name (R-250):
// Android already shows "Paradise" in the notification header,
// so repeating it as the title wastes the one line the owner
// actually reads. The text is built here, in pure Dart, so tests
// can prove every state without Android:
//
// - Connected, nothing pending:
//   title "متصل به سوپابیس", body "در حال بررسی پیامک‌ها"
// - Connected, N new transactions:
//   title "N تراکنش جدید", body "متصل به سوپابیس • در حال بررسی پیامک‌ها"
// - Offline, nothing pending:
//   title "آفلاین", body "به‌محض اتصال همگام می‌شود"
// - Offline, N new transactions:
//   title "N تراکنش جدید", body "آفلاین — به‌محض اتصال همگام می‌شود"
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
// they can never inflate this count — the "۸۱ تراکنش جدید" the
// owner saw on v1.1.0 was that old-transactions bug, and this
// count uses the same post-install rule. The owner corrected the
// wording on 2026-12-10: the line says "N تراکنش جدید" and never
// "بدون دلیل" — only the wording changed, the counted set is the
// same.
//
// What never appears here: no amount, no account number, no card
// number, no Sheba. This builder takes only a count, so an amount
// cannot be passed by mistake — the same rule as
// ParadiseNotifications (R-020, D-020). The native side
// (ParadiseForegroundService) renders this title/body with the
// white palm small icon, the brand emerald accent, BigTextStyle
// and a "مشاهده" action (R-250, R-257). No large icon is set:
// the owner said the green-and-gold palm logo on the right of
// the expanded notification is extra (R-257).
//
// Daily rates (R-271): the body also carries the public
// dollar + gold summary when the dashboard knows one (fresh or
// cached-with-time). Those are market rates, not the owner's
// money, so the no-amount rule still holds — the summary is
// built from the fetched quotes only, and a stale summary
// always carries its fetch time.
library;

import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_format.dart';

/// The title and body of the persistent service notification.
class ServiceNotificationContent {
  const ServiceNotificationContent({
    required this.title,
    required this.body,
  });

  final String title;
  final String body;
}

/// Builds the persistent notification text for the given state.
/// [newTransactionCount] is the number of new bank SMS
/// transactions with no reason assigned yet — post-install only
/// (R-248), so historical inbox transactions never inflate it;
/// negative counts are treated as zero. The title is a headline
/// (status, or "N تراکنش جدید"), never a repeated app name; the
/// result never contains an amount or any account identifier.
///
/// [rateSummary] (R-271) is the public market-rate summary from
/// [buildNotificationRateSummary] — dollar + gold, never the
/// owner's money — appended to the body when known, omitted
/// cleanly when null. A stale (cached) summary always carries
/// its fetch time inside the summary itself, so a rate is never
/// shown without its time when it is stale.
ServiceNotificationContent buildServiceNotificationContent({
  required bool connected,
  required int newTransactionCount,
  String? rateSummary,
}) {
  final count = newTransactionCount < 0 ? 0 : newTransactionCount;
  final pending =
      count == 0 ? '' : '${toFaDigits('$count')} تراکنش جدید';
  final rates = rateSummary == null || rateSummary.trim().isEmpty
      ? ''
      : ' • ${rateSummary.trim()}';
  if (connected) {
    if (count == 0) {
      return ServiceNotificationContent(
        title: 'متصل به سوپابیس',
        body: 'در حال بررسی پیامک‌ها$rates',
      );
    }
    return ServiceNotificationContent(
      title: pending,
      body: 'متصل به سوپابیس • در حال بررسی پیامک‌ها$rates',
    );
  }
  if (count == 0) {
    return ServiceNotificationContent(
      title: 'آفلاین',
      body: 'به‌محض اتصال همگام می‌شود$rates',
    );
  }
  return ServiceNotificationContent(
    title: pending,
    body: 'آفلاین — به‌محض اتصال همگام می‌شود$rates',
  );
}

/// Short dollar + gold summary for the persistent notification
/// (R-271), e.g. "دلار ۲۹۱٬۰۰۰ تومان • طلای ۱۸ عیار
/// ۲۶٬۳۳۹٬۲۰۰ تومان". These are public market rates, not the
/// owner's money, so they are allowed in a notification; no
/// account identifier can appear here because the input is only
/// the fetched quotes. Returns null when [rates] is null or
/// holds neither quote, so the caller omits the line cleanly.
/// A stale (cached, [fresh] false) summary always carries its
/// fetch time — "آخرین نرخ: ۱۹ آذر، ۱۲:۳۴" — so a rate is never
/// shown without its time when it is stale. A fresh summary
/// needs no time: it was fetched a moment ago.
String? buildNotificationRateSummary({
  required TgjuPrices? rates,
  required bool fresh,
}) {
  if (rates == null) {
    return null;
  }
  final dollar = rates.priceRialFor(dollarRateKey);
  final gold = rates.priceRialFor(goldRateKey);
  if (dollar == null && gold == null) {
    return null;
  }
  final parts = <String>[];
  if (dollar != null) {
    parts.add('دلار ${formatTomanWithUnit(dollar)}');
  }
  if (gold != null) {
    parts.add('طلای ۱۸ عیار ${formatTomanWithUnit(gold)}');
  }
  final summary = parts.join(' • ');
  if (fresh) {
    return summary;
  }
  return '$summary • آخرین نرخ: ${formatDateTimeMillis(rates.fetchedAtMillis, 'fa')}';
}
