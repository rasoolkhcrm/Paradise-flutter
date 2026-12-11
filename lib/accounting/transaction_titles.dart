// Display titles for ledger documents (R-270).
//
// The ledger stores four English descriptions as internal keys
// (written by LedgerStore when a document is created: 'Bank SMS',
// 'Adjustment to stated bank balance', 'Opening balance from
// SMS', 'Manual transaction'). Those keys are data, never text
// the owner should read — on v1.3.1 they leaked into the account
// history titles, so the owner saw "Bank SMS" and a truncated
// "Adjustment to stated b..." with the RTL ellipsis at the wrong
// end.
//
// The fix is display-time only, on purpose: stored rows are
// never rewritten (a migration that rewrites history could lose
// data, and the same keys sync to other devices), so old rows
// already on the owner's phone map to Persian here, exactly like
// new rows. New writes keep the same stored keys; only what the
// screen shows changes. A description that is not a known key —
// for example a reason the owner typed himself — is shown
// verbatim, never reformatted.
library;

/// Stored English description key -> Persian display title.
const Map<String, String> storedTransactionTitles = {
  'Bank SMS': 'پیامک بانکی',
  'Adjustment to stated bank balance': 'تعدیل به موجودی اعلام‌شده',
  'Opening balance from SMS': 'موجودی اولیه',
  'Manual transaction': 'تراکنش دستی',
};

/// Persian title for a ledger document. [description] is the
/// stored description (possibly a legacy English key, possibly
/// empty, possibly text the owner typed); [kind] is the document
/// kind ('transaction', 'adjustment', 'opening'). An empty
/// description falls back to the Persian kind label; a known
/// stored key maps to its Persian title; anything else is shown
/// exactly as stored.
String displayTransactionTitle(String? description,
    {String kind = 'transaction'}) {
  final raw = description?.trim() ?? '';
  if (raw.isEmpty) {
    return transactionKindLabel(kind);
  }
  return storedTransactionTitles[raw] ?? raw;
}

/// Persian label for a document kind, matching the labels the
/// account history page already used.
String transactionKindLabel(String kind) {
  switch (kind) {
    case 'opening':
      return 'موجودی اولیه';
    case 'adjustment':
      return 'اصلاحیه';
    case 'transaction':
    default:
      return 'تراکنش';
  }
}
