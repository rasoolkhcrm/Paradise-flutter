// Pure-Dart parsing of Iranian bank SMS texts. No plugin imports, so
// every function here is fully unit-testable.
//
// SOURCE: Locket SMS Engine v0.15.0 + fix R-151 (Mellat with no unit =
// Rial), 2026-12-09. Logic below is preserved verbatim from Locket
// EXCEPT for the money unit, see the Rial note.
//
// RIAL NOTE (Paradise, the one deliberate change): Locket stored every
// amount in TOMAN (int) and divided Rial values by 10. Paradise stores
// money as integer RIAL everywhere (bigint *_rial columns, 1 Toman =
// 10 Rial; src/shared/utils/money.ts in rasoolkhcrm/Paradise). So:
//   - `toToman(value, rial:)` is replaced by `toRial(value, rial:)`:
//     Rial values pass through unchanged, Toman values are multiplied
//     by 10. There is NO division anywhere in this file any more.
//   - `parseBalance` returns Rial (int). `ParsedTransaction.amount`
//     is a signed Rial amount (negative = money out).
//   - A Rial value that is not a whole number of Tomans keeps its
//     exact Rial remainder (e.g. 21,775,398 Rial stays 21,775,398,
//     it is NOT truncated to 2,177,539 Toman). Display in Toman
//     truncates toward zero (Paradise formatToman), never rounds,
//     and display values never feed back into calculations.
//
// Rules that matter for the ledger (R-032, R-037):
// - OTP and advertising messages must never create a transaction or an
//   account. [isOtpOrAd] identifies them, and the ledger refuses them.
// - Amounts and balances are in Rial, as integers, with no decimals.

const Map<String, String> _persianDigits = {
  '۰': '0',
  '۱': '1',
  '۲': '2',
  '۳': '3',
  '۴': '4',
  '۵': '5',
  '۶': '6',
  '۷': '7',
  '۸': '8',
  '۹': '9',
};

const Map<String, String> _arabicDigits = {
  '٠': '0',
  '١': '1',
  '٢': '2',
  '٣': '3',
  '٤': '4',
  '٥': '5',
  '٦': '6',
  '٧': '7',
  '٨': '8',
  '٩': '9',
};

/// Converts Persian digits (۰-۹) and Arabic digits (٠-٩) to Latin digits.
String toLatinDigits(String input) {
  final buffer = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    buffer.write(
      _persianDigits[input[i]] ?? _arabicDigits[input[i]] ?? input[i],
    );
  }
  return buffer.toString();
}

/// True when the message explicitly states amounts in Rial (ریال) and
/// nowhere states Toman (تومان). Iranian bank messages use one unit per
/// message; the ledger stores Rial, so Toman-denominated values must be
/// multiplied by 10. When both unit words appear (ambiguous), the message
/// is treated as Toman and no conversion is applied — a wrong 10x
/// balance is worse than an unchanged value, and real statements do not
/// mix units.
///
/// NOTE (2026-12-07, Rial/Toman mix-up): that whole-message rule is
/// only the FALLBACK now. Real bank messages DO mix the words: a
/// balance stated in Rial can sit next to a Toman fee line or an
/// "equivalent in Toman" line, and the old rule then stored the Rial
/// value undivided — 10x too large. [parseBalance] and
/// [parseTransaction] decide the unit per number from the unit word
/// that follows that number ([_unitAfterNumber]); this function is
/// used only when no unit follows the number.
///
/// NOTE (2026-12-09, R-151): when the message states NO unit word at
/// all — neither ریال nor تومان — it is Rial. Iranian banks state bare
/// amounts in Rial by convention; Mellat states no unit at all
/// ("مانده 20,221,016,250" with nothing after it), and treating that
/// as Toman stored the balance 10x too large.
bool isRialDenominated(String body) {
  final lower = body.toLowerCase();
  final hasRial = body.contains('ریال') || lower.contains('rial');
  final hasToman =
      body.contains('تومان') ||
      body.contains('تومن') ||
      lower.contains('toman');
  if (!hasRial && !hasToman) {
    return true;
  }
  return hasRial && !hasToman;
}

/// The unit of one parsed number, from the unit word that follows it
/// within a few characters: 'rial' when ریال/Rial comes first,
/// 'toman' when تومان/تومن/Toman comes first, null when neither
/// follows the number. The unit word normally sits right after the
/// amount ("۹٬۵۰۰٬۰۰۰ ریال"), so a short window keeps a unit word
/// belonging to a different number out.
String? _unitAfterNumber(String text, int numberEnd) {
  final end = numberEnd + 12 < text.length ? numberEnd + 12 : text.length;
  final after = text.substring(numberEnd, end).toLowerCase();
  final rialAt = _indexOfAny(after, const ['ریال', 'rial']);
  final tomanAt = _indexOfAny(after, const ['تومان', 'تومن', 'toman']);
  if (rialAt < 0) {
    return tomanAt < 0 ? null : 'toman';
  }
  if (tomanAt < 0) {
    return 'rial';
  }
  return rialAt < tomanAt ? 'rial' : 'toman';
}

int _indexOfAny(String text, List<String> words) {
  var found = -1;
  for (final word in words) {
    final at = text.indexOf(word);
    if (at >= 0 && (found < 0 || at < found)) {
      found = at;
    }
  }
  return found;
}

/// Converts a raw parsed value to the Rial ledger unit. Rial values
/// pass through unchanged; Toman values are multiplied by 10 (exact
/// integer math, 1 Toman = 10 Rial).
///
/// Paradise change: Locket's `toToman` divided Rial by 10. Here the
/// direction is reversed — nothing is ever divided, so no Rial
/// remainder is ever lost.
int toRial(int value, {required bool rial}) {
  return rial ? value : value * 10;
}

/// Keywords that mark a message as a bank transaction message.
const List<String> transactionKeywords = [
  'مانده',
  'موجودی',
  'برداشت',
  'واریز',
  'مبلغ',
  'تراکنش',
];

bool _hasTransactionKeyword(String body) {
  return transactionKeywords.any(body.contains);
}

int? _parseNumberToken(String token) {
  final digits = token.replaceAll(RegExp(r'[\s,٬،]'), '');
  if (digits.isEmpty) {
    return null;
  }
  return int.tryParse(digits);
}

/// True when a Toman or Rial unit word follows [end] within [text].
/// A bare count is not money: Blu's campaign message ends with the
/// link "campaign.blubank.com/2x", and the "2" in it sits after مبلغ
/// with no unit behind it, so without this check it parsed as a
/// 2-Toman deposit (R-104). A real amount always states its unit or
/// is a full amount of at least four digits.
bool _hasUnitAfter(String text, int end) {
  final after = text
      .substring(end, end + 12 < text.length ? end + 12 : text.length)
      .toLowerCase();
  return after.contains('تومان') ||
      after.contains('تومن') ||
      after.contains('ریال') ||
      after.contains('toman') ||
      after.contains('rial');
}

/// True when a parsed token is a plausible money amount: at least
/// four digits, or a smaller number followed by a Toman/Rial unit
/// ("موجودی: ۵۰۰ تومان" is a real balance; "۲ برابر" is not).
bool _isPlausibleAmount(String text, int tokenEnd, String token) {
  final digitCount = token.replaceAll(RegExp(r'\D'), '').length;
  return digitCount >= 4 || _hasUnitAfter(text, tokenEnd);
}

/// Amount and its distance in characters from [keyword], searching
/// after the keyword. [tokenEnd] is the absolute offset (in [latin])
/// just past the number token, so the caller can read the unit word
/// that follows this number.
({int amount, int distance, int tokenEnd})? _amountAfterKeyword(
  String latin,
  String keyword,
) {
  final index = latin.indexOf(keyword);
  if (index < 0) {
    return null;
  }
  final start = index + keyword.length;
  final tail = latin.substring(start);
  final window = tail.length > 60 ? tail.substring(0, 60) : tail;
  for (final match in RegExp(r'[-+]?[0-9][0-9 ,٬،]*').allMatches(window)) {
    // A sign (+/-) in front of the amount counts for the distance
    // (Refah writes "واریز +1,000,000": without it the account number
    // on the line above looks closer than the amount), but never for
    // the value: the keyword decides the direction, so the sign is
    // stripped before parsing.
    final token = match.group(0)!.replaceFirst(RegExp(r'^[-+]'), '');
    if (token.replaceAll(RegExp(r'\D'), '').length > 12) {
      continue;
    }
    if (!_isPlausibleAmount(window, match.end, token)) {
      continue;
    }
    final value = _parseNumberToken(token);
    if (value != null) {
      return (
        amount: value,
        distance: match.start,
        tokenEnd: start + match.end,
      );
    }
  }
  return null;
}

/// Amount and its distance in characters from [keyword], searching
/// before the keyword. The [window] bounds how far back the search
/// looks; the default 60 characters keeps nearby numbers (the amount)
/// in and distant numbers (an account number, a date) out. Callers
/// with a longer fixed phrase between the amount and the keyword pass
/// a wider window. [tokenEnd] is the absolute offset (in [latin])
/// just past the number token, so the caller can read the unit word
/// that follows this number.
({int amount, int distance, int tokenEnd})? _amountBeforeKeyword(
  String latin,
  String keyword, {
  int window = 60,
}) {
  final index = latin.indexOf(keyword);
  if (index < 0) {
    return null;
  }
  final start = index - window < 0 ? 0 : index - window;
  final head = latin.substring(start, index);
  final matches = RegExp(r'[0-9][0-9 ,٬،]*').allMatches(head).toList();
  for (final match in matches.reversed) {
    final token = match.group(0)!;
    if (token.replaceAll(RegExp(r'\D'), '').length > 12) {
      continue;
    }
    if (!_isPlausibleAmount(head, match.end, token)) {
      continue;
    }
    final value = _parseNumberToken(token);
    if (value != null) {
      return (
        amount: value,
        distance: head.length - match.end,
        tokenEnd: start + match.end,
      );
    }
  }
  return null;
}

/// The amount closest to [keyword], whether it follows the keyword
/// ("برداشت ۱۰۰٬۰۰۰ تومان") or precedes it ("۱۰۰٬۰۰۰ تومان برداشت شد").
({int amount, int distance, int tokenEnd})? _amountNearKeyword(
  String latin,
  String keyword,
) {
  final after = _amountAfterKeyword(latin, keyword);
  final before = _amountBeforeKeyword(latin, keyword);
  if (after == null) {
    return before;
  }
  if (before == null) {
    return after;
  }
  return after.distance <= before.distance ? after : before;
}

/// Converts one parsed amount to the Rial ledger unit using the unit
/// word that follows that number when there is one; otherwise falls
/// back to the whole-message unit ([rial]).
int _amountToRial(int amount, String latin, int tokenEnd, bool rial) {
  final unit = _unitAfterNumber(latin, tokenEnd);
  if (unit == 'rial') {
    return amount;
  }
  if (unit == 'toman') {
    return amount * 10;
  }
  return toRial(amount, rial: rial);
}

/// Finds the stated balance after مانده or موجودی. Handles thousand
/// separators (commas, Persian/Arabic separators ٬ ،), spaces, and
/// Persian/Arabic digits. A number token never spans a line break:
/// Refah messages put a date on the line after the balance, and a
/// token that swallowed newlines glued the date's digits onto the
/// balance. When several balances appear, the last one wins, because
/// it is the newest statement in the message.
///
/// Two guards (R-104) keep promo text from becoming a balance:
/// - The keyword must be a whole word. Blu's campaign message
///   "روی موجودیت ۲ بار حساب کن" contains موجودی inside موجودیت,
///   and the ۲ after it is a count, not money — so a keyword
///   immediately followed by a Persian letter is not a match.
/// - A bare count is not a balance: a candidate with fewer than
///   four digits must be followed by a Toman or Rial unit within
///   a few characters, or it is skipped. Real statements always
///   state the unit or a full amount; a wrong tiny balance is
///   worse than no balance.
///
/// Returns the balance in Rial.
int? parseBalance(String body) {
  final latin = toLatinDigits(body);
  final rial = isRialDenominated(latin);
  final matches = RegExp(
    r'(?:مانده|موجودی)(?![\u0600-\u06FF])[^0-9]{0,40}?([0-9][0-9 ,٬،]*)',
  ).allMatches(latin);
  int? result;
  for (final match in matches) {
    final token = match.group(1)!;
    if (!_isPlausibleAmount(latin, match.end, token)) {
      continue;
    }
    final value = _parseNumberToken(token);
    if (value != null) {
      // Per-number unit (Rial/Toman mix-up fix): the unit word
      // right after this balance decides; only when there is none
      // does the whole-message unit apply. The number group is the
      // last part of the match, so match.end is just past the number.
      final tokenEnd = match.end;
      result = _amountToRial(value, latin, tokenEnd, rial);
    }
  }
  return result;
}

/// A parsed transaction: a signed amount in Rial and whether the money
/// came in (deposit) or went out (withdrawal).
class ParsedTransaction {
  ParsedTransaction({required this.amount, required this.isDeposit});

  /// Signed Rial amount: positive = money in, negative = money out.
  final int amount;
  final bool isDeposit;
}

/// Parses the transaction amount from a bank SMS. The amount after
/// برداشت is a withdrawal (negative), after واریز a deposit (positive),
/// after خرید a purchase (negative: the amount always follows the word,
/// so only the following text is searched — the account number sits
/// right before خرید and must never be mistaken for the amount), and
/// after نشست a deposit (money that "landed" in the account, as in
/// Blu referral rewards that state no واریز; the amount precedes the
/// word behind a long phrase, so it is searched before it with a wide
/// window). After مبلغ it takes its sign from برداشت / خرید / واریز
/// elsewhere in the text, defaulting to positive. A dynamic-password
/// (رمز پویا) message is never a transaction, even though it quotes a
/// purchase amount. A bare count is never an amount: the "2" in a
/// campaign link after مبلغ has no unit behind it, so it is skipped
/// (R-104). Returns null when no amount keyword is present.
ParsedTransaction? parseTransaction(String body) {
  final latin = toLatinDigits(body);
  final rial = isRialDenominated(latin);
  if (_strongOtpKeywords.any(latin.contains)) {
    return null;
  }
  final hasWithdrawal = latin.contains('برداشت');
  final hasPurchase = latin.contains('خرید');
  final hasDeposit = latin.contains('واریز');

  // The amount usually follows the keyword; in messages such as
  // "حساب شما ۱۰۰٬۰۰۰ تومان برداشت شد" it precedes it.
  ({int amount, int distance, int tokenEnd})? found;
  bool isDeposit;
  if (hasWithdrawal) {
    found = _amountNearKeyword(latin, 'برداشت');
    isDeposit = false;
  } else if (hasPurchase) {
    found = _amountAfterKeyword(latin, 'خرید');
    isDeposit = false;
  } else if (hasDeposit) {
    found = _amountNearKeyword(latin, 'واریز');
    isDeposit = true;
  } else if (latin.contains('نشست')) {
    found = _amountBeforeKeyword(latin, 'نشست', window: 100);
    isDeposit = true;
  } else if (latin.contains('مبلغ')) {
    found = _amountNearKeyword(latin, 'مبلغ');
    isDeposit = !hasWithdrawal && !hasPurchase;
  } else {
    return null;
  }
  if (found == null) {
    return null;
  }
  // Per-number unit (Rial/Toman mix-up fix): the unit word right
  // after this amount decides; only when there is none does the
  // whole-message unit apply.
  final rialAmount = _amountToRial(found.amount, latin, found.tokenEnd, rial);
  return ParsedTransaction(
    amount: isDeposit ? rialAmount : -rialAmount,
    isDeposit: isDeposit,
  );
}

/// Finds a card or account number in the body: a 16-digit card number
/// (digits may be separated by spaces or dashes), or a number of 8 or
/// more digits after حساب / شماره / کارت. Returns the digit string,
/// or null when no clue is found.
String? extractAccountClue(String body) {
  final latin = toLatinDigits(body);
  final card = RegExp(r'[0-9](?:[\s\-]?[0-9]){15}').firstMatch(latin);
  if (card != null) {
    final digits = card.group(0)!.replaceAll(RegExp(r'\D'), '');
    if (digits.length == 16) {
      return digits;
    }
  }
  final keyed = RegExp(r'(?:حساب|شماره|کارت)[^0-9]{0,30}?([0-9][0-9\s\-]{7,})')
      .firstMatch(latin);
  if (keyed != null) {
    final digits = keyed.group(1)!.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 8) {
      return digits;
    }
  }
  return null;
}

const List<String> _otpKeywords = [
  'کد',
  'رمز یکبار مصرف',
  'رمز یکبارمصرف',
  'رمز یک بار مصرف',
  'OTP',
  'otp',
  'verification code',
  'کد تایید',
  'کد فعالسازی',
];

const List<String> _adKeywords = [
  'تبلیغات',
  'تخفیف',
  'جشنواره',
  'قرعه‌کشی',
  'قرعه کشی',
  'فروش ویژه',
  'حراج',
  'مسابقه',
  'برنده',
  // Blu's "2x" campaign ("روی موجودیت ۲ بار حساب کن ... مبلغ جایزه
  // خود را بالاتر ببرید", campaign.blubank.com/2x) is a promo, not a
  // statement (R-104). A real prize deposit still parses as a
  // transaction, so the ad branch in [isOtpOrAd] does not swallow it.
  'جایزه',
  'دو برابر',
  'campaign',
];

/// Markers that identify a one-time-code message even when it also
/// quotes an amount or a balance. A dynamic-password (رمز پویا) message
/// states the purchase amount and the code together, so the plain
/// transaction-keyword check below cannot be trusted for it: these
/// markers win first.
const List<String> _strongOtpKeywords = [
  'رمز پویا',
  'رمز:',
  'رمز یکبار مصرف',
  'رمز یکبارمصرف',
  'رمز یک بار مصرف',
  'کد تایید',
  'کد فعالسازی',
  'verification code',
  'OTP',
  'otp',
];

/// Returns true when the body looks like a one-time code or an
/// advertisement/promo and carries no balance or transaction keyword.
/// Such messages must never create a transaction or an account.
/// A message carrying a strong one-time-code marker is OTP even when
/// it also quotes an amount (dynamic-password messages do). A message
/// carrying a promo word is an ad when nothing in it parses as a
/// transaction or a balance: the word مانده also means "remains"
/// ("۳ روز تا پایان مسابقه مانده است"), so a promo sentence can
/// contain it without stating any balance.
bool isOtpOrAd(String body) {
  if (_strongOtpKeywords.any(body.contains)) {
    return true;
  }
  if (_adKeywords.any(body.contains) &&
      parseTransaction(body) == null &&
      parseBalance(body) == null) {
    return true;
  }
  if (_hasTransactionKeyword(body)) {
    return false;
  }
  return _otpKeywords.any(body.contains) || _adKeywords.any(body.contains);
}
