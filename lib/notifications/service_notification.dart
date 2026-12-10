// Persistent service notification — what it says (R-244, D-043).
//
// The owner saw the old text on his lock screen ("پارادایس در حال
// اجراست — پیامک‌های بانکی بررسی می‌شوند") and said he does not
// want it: the persistent notification must instead show a live
// status element proving the app is monitoring and connected to
// Supabase, plus how many new transactions are waiting.
//
// The text is built here, in pure Dart, so tests can prove every
// state without Android:
//
// - Connected, nothing pending:
//   "متصل به سوپابیس • در حال بررسی پیامک‌ها"
// - Connected, N new transactions:
//   "متصل به سوپابیس • ۲ تراکنش جدید"
// - Offline, nothing pending:
//   "آفلاین — به‌محض اتصال همگام می‌شود"
// - Offline, N new transactions:
//   "۲ تراکنش جدید • آفلاین — به‌محض اتصال همگام می‌شود"
//
// "Connected" means Supabase.initialize() really succeeded
// (SupabaseService.isConnected); before the first successful
// connect the status is honestly offline — the text never claims
// a connection that does not exist.
//
// "New transactions" is the existing pending-reason set: bank SMS
// transactions that arrived and have no reason assigned yet
// (LedgerStore.pendingReasonDocuments). The owner corrected the
// wording on 2026-12-10: the line says "N تراکنش جدید" and never
// "بدون دلیل" — only the wording changed, the counted set is the
// same.
//
// What never appears here: no amount, no account number, no card
// number, no Sheba. This builder takes only a count, so an amount
// cannot be passed by mistake — the same rule as
// ParadiseNotifications (R-020, D-020). The title is always
// "پارادایس".
library;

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
/// transactions with no reason assigned yet; negative counts are
/// treated as zero. The result never contains an amount or any
/// account identifier.
ServiceNotificationContent buildServiceNotificationContent({
  required bool connected,
  required int newTransactionCount,
}) {
  const title = 'پارادایس';
  final count = newTransactionCount < 0 ? 0 : newTransactionCount;
  final pending = count == 0
      ? ''
      : '${toFaDigits('$count')} تراکنش جدید';
  if (connected) {
    if (count == 0) {
      return const ServiceNotificationContent(
        title: title,
        body: 'متصل به سوپابیس • در حال بررسی پیامک‌ها',
      );
    }
    return ServiceNotificationContent(
      title: title,
      body: 'متصل به سوپابیس • $pending',
    );
  }
  if (count == 0) {
    return const ServiceNotificationContent(
      title: title,
      body: 'آفلاین — به‌محض اتصال همگام می‌شود',
    );
  }
  return ServiceNotificationContent(
    title: title,
    body: '$pending • آفلاین — به‌محض اتصال همگام می‌شود',
  );
}
