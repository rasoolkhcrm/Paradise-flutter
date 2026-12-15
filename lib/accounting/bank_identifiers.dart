/// Bank identifier normalization and merge rules (R-353).
///
/// Full card numbers, account numbers and Sheba sync between the
/// owner's devices and are displayed complete in the app. This
/// file is pure Dart so the sync payload builders, the pull merge
/// and the display formatter all share one definition of the
/// canonical form and of "more complete".
library;

/// Canonical Latin-digit form of a bank identifier: Persian and
/// Arabic digits become Latin, spaces and hyphens are removed,
/// and Sheba letters are upper-cased. It never invents or drops
/// a known digit.
String normalizeBankIdentifier(String number) {
  final buffer = StringBuffer();
  for (final rune in number.runes) {
    if (rune >= 0x06F0 && rune <= 0x06F9) {
      buffer.write(rune - 0x06F0);
    } else if (rune >= 0x0660 && rune <= 0x0669) {
      buffer.write(rune - 0x0660);
    } else if (rune == 0x20 || rune == 0x2D || rune == 0x00A0) {
      continue;
    } else {
      buffer.write(String.fromCharCode(rune).toUpperCase());
    }
  }
  return buffer.toString();
}

/// How many decimal digits [number] carries, ignoring letters
/// and separators.
int bankIdentifierDigitCount(String number) =>
    normalizeBankIdentifier(number).replaceAll(RegExp(r'\D'), '').length;

/// True when [number] carries more than a last-four tail. A tail
/// is useful display information, but it is not a full identifier
/// and must never replace one during sync.
bool isFullBankIdentifier(String number) =>
    bankIdentifierDigitCount(number) > 4;

/// The card number as it may sync: canonical digits only, and
/// only when it is more than a last-four tail. A tail syncs as
/// empty here because account_number_last4 already carries it —
/// sending it as the full card number would let a device that
/// only knows the tail overwrite the real number.
String syncableCardNumber(String number) {
  final normalized = normalizeBankIdentifier(number);
  if (!RegExp(r'^\d{5,19}$').hasMatch(normalized)) {
    return '';
  }
  return normalized;
}

/// The account number as it may sync; same tail rule as
/// [syncableCardNumber]. Leading zeros are significant and kept.
String syncableAccountNumber(String number) {
  final normalized = normalizeBankIdentifier(number);
  if (!RegExp(r'^\d{5,34}$').hasMatch(normalized)) {
    return '';
  }
  return normalized;
}

/// The Sheba as it may sync: canonical IR + 24 digits only. A
/// partial or malformed local value stays local rather than
/// rejecting the whole sync batch on the server.
String syncableSheba(String number) {
  final normalized = normalizeBankIdentifier(number);
  if (!RegExp(r'^IR\d{24}$').hasMatch(normalized)) {
    return '';
  }
  return normalized;
}

/// Merges one identifier during sync-pull (R-353).
///
/// A known full identifier is never replaced by an empty value or
/// a last-four tail from the server (an older client, or a device
/// that had not pulled the full number yet). When both sides hold
/// full values, the newer details clock wins; a more complete
/// remote value also wins over an older local partial, so the
/// first backfill reaches a device whose local clock is newer for
/// unrelated reasons.
String mergeBankIdentifier({
  required String local,
  required String remote,
  required int localUpdatedMillis,
  required int remoteUpdatedMillis,
}) {
  final localNormalized = normalizeBankIdentifier(local);
  final remoteNormalized = normalizeBankIdentifier(remote);
  if (remoteNormalized.isEmpty) {
    return local;
  }
  if (localNormalized.isEmpty) {
    return remoteNormalized;
  }
  if (!isFullBankIdentifier(remoteNormalized)) {
    return local;
  }
  if (!isFullBankIdentifier(localNormalized)) {
    return remoteNormalized;
  }
  if (remoteUpdatedMillis >= localUpdatedMillis) {
    return remoteNormalized;
  }
  if (remoteNormalized.length > localNormalized.length) {
    return remoteNormalized;
  }
  return local;
}

/// Digits only, canonical form.
String bankIdentifierDigits(String number) =>
    normalizeBankIdentifier(number).replaceAll(RegExp(r'\D'), '');

/// True when an SMS [clue] names the same real account as one
/// stored identifier value (audit F-18): exact match, or one
/// side is a suffix of the other with at least 8 digits on the
/// shorter side (a bank may state the full card number in one
/// message and a shorter account number — or the account
/// number inside the card digits — in another). A masked clue
/// ('*1234') matches by its last four digits only; callers
/// must require a UNIQUE masked match before booking, since
/// last-four alone is weak identity.
bool bankClueMatchesIdentifier(String clue, String identifier) {
  if (clue.isEmpty || identifier.isEmpty) return false;
  if (clue.startsWith('*')) {
    final tail = bankIdentifierDigits(clue);
    final digits = bankIdentifierDigits(identifier);
    return tail.length == 4 && digits.length >= 4 && digits.endsWith(tail);
  }
  final clueDigits = bankIdentifierDigits(clue);
  final digits = bankIdentifierDigits(identifier);
  if (clueDigits.isEmpty || digits.isEmpty) {
    return normalizeBankIdentifier(clue) == normalizeBankIdentifier(identifier);
  }
  if (clueDigits == digits) return true;
  final shorter = clueDigits.length < digits.length ? clueDigits : digits;
  if (shorter.length < 8) return false;
  return clueDigits.endsWith(digits) || digits.endsWith(clueDigits);
}
