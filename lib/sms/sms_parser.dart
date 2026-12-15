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

/// Whole-message unit fallback, used only for a number with no
/// unit word immediately after it (the per-number unit in
/// [_unitAfterNumber] always wins). True means Rial: the value
/// passes through unchanged; false means Toman: it is multiplied
/// by 10.
///
/// The message is Toman ONLY when it states تومان and nowhere
/// states ریال. Every other case is Rial:
/// - ریال stated (with or without تومان elsewhere): a mixed-unit
///   message — e.g. a bare balance next to a Toman fee line —
///   must never multiply the bare amount by 10; Iranian banks
///   state bare amounts in Rial by convention (R-151).
/// - No unit word at all: Rial (R-151; Mellat states no unit,
///   "مانده 20,221,016,250" with nothing after it, and treating
///   that as Toman stored the balance 10x too large).
bool isRialDenominated(String body) {
  final lower = body.toLowerCase();
  final hasRial = body.contains('ریال') || lower.contains('rial');
  final hasToman = body.contains('تومان') ||
      body.contains('تومن') ||
      lower.contains('toman');
  return hasRial || !hasToman;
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
  // Audit F-07/F-29: fee, transfer and bill-payment messages may
  // carry none of the words above («کارمزد ۱۰٬۰۰۰ تومان کسر شد»,
  // «انتقال وجه …», «پرداخت قبض …») and were invisible to bank
  // detection. They are transaction words too.
  'کارمزد',
  'انتقال',
  'پرداخت',
  'کسر',
  'بدهکار',
  'بستانکار',
  'خرید',
];

bool _hasTransactionKeyword(String body) {
  return transactionKeywords.any(body.contains);
}

/// One number token found in a message: its integer part, an
/// optional decimal fraction (digits after a decimal separator,
/// kept as text so no floating point ever touches money), the
/// digit count of the integer part, and where the token sits.
/// Audit F-29: decimals used to be truncated silently — the token
/// regex simply stopped at the '.' — so «۱۰۰٫۵ تومان» booked as
/// 100 Toman. The fraction now converts exactly (see
/// [_tokenToRial]).
typedef _NumberToken = ({
  int value,
  String fraction,
  int digitCount,
  int start,
  int end,
});

/// Number-token pattern (audit F-29). A token is digit groups
/// joined by thousand separators (`,` `٬` `،` `.` when the group
/// after it has three digits), an optional decimal fraction
/// (`.`/`٫` plus 1–2 digits), or space-separated thousand groups
/// («1 234 567»). The old pattern `[0-9][0-9 ,٬،]*` merged ANY
/// following space-separated number into the amount («مبلغ 100000
/// 5000» became 1,000,005,000): a space now only joins a group of
/// exactly three digits, and only after a 1–3 digit first group,
/// so a following date, count or second amount stays separate.
final RegExp _numberTokenPattern = RegExp(
  r'[0-9]{1,3}(?:[,٬،.][0-9]{3})+(?:[٫.][0-9]{1,2})?'
  r'|[0-9]{1,3}(?: [0-9]{3})+(?![0-9])'
  r'|[0-9]+(?:[٫.][0-9]{1,2})?',
);

/// Parses one raw token matched by [_numberTokenPattern].
_NumberToken? _parseToken(String raw, int start) {
  var text = raw.trim();
  if (text.isEmpty) {
    return null;
  }
  var fraction = '';
  // Decimal fraction: a '.'/'٫' whose following group is 1–2
  // digits at the very end. A 3-digit group is a thousand
  // separator («100.000» = 100,000), never a fraction.
  final decimal = RegExp(r'[٫.]([0-9]{1,2})$').firstMatch(text);
  if (decimal != null) {
    fraction = decimal.group(1)!;
    text = text.substring(0, decimal.start);
  }
  final digits = text.replaceAll(RegExp(r'[\s,٬،.]'), '');
  if (digits.isEmpty) {
    return null;
  }
  final value = int.tryParse(digits);
  if (value == null) {
    return null;
  }
  return (
    value: value,
    fraction: fraction,
    digitCount: digits.length,
    start: start,
    end: start + raw.length,
  );
}

/// All number tokens in [text] (offsets relative to [text]).
List<_NumberToken> _numberTokens(String text) {
  final tokens = <_NumberToken>[];
  for (final match in _numberTokenPattern.allMatches(text)) {
    final token = _parseToken(match.group(0)!, match.start);
    if (token != null) {
      tokens.add(token);
    }
  }
  return tokens;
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
/// More than twelve digits is a card/account number, never money
/// (audit F-29: the balance path had no such guard, so a 16-digit
/// card number after «موجودی کارت» parsed as the balance).
bool _isPlausibleAmount(String text, _NumberToken token) {
  if (token.digitCount > 12) {
    return false;
  }
  return token.digitCount >= 4 || _hasUnitAfter(text, token.end);
}

/// Converts one parsed token to the Rial ledger unit. The unit
/// word right after the number decides; failing that, a unit word
/// on the same line; failing that, the whole-message unit
/// ([rial]) — with one guard (audit F-29): a BARE number of 11+
/// digits is Rial whatever the rest of the message says. A fee
/// line in Toman («کارمزد ۵۰۰ تومان») used to flip the
/// whole-message fallback to Toman and store a bare Rial balance
/// («مانده 20,221,016,250») ten times too large; banks state bare
/// amounts in Rial by convention (R-151), and an 11-digit Toman
/// figure stated with no unit word is not a real format.
///
/// A decimal fraction converts exactly: in Toman, 0.5 Toman is
/// 5 Rial; in Rial, a fraction below 1 Rial rounds to the nearest
/// Rial (the ledger unit is whole Rial). No floating point.
int _tokenToRial(_NumberToken token, String latin, bool rial) {
  var unit = _unitAfterNumber(latin, token.end);
  if (unit == null) {
    // Same-line unit («تومان ۱۰۰٬۰۰۰» orderings, or the unit stated
    // once for the line) beats the whole-message fallback.
    final lineStart =
        token.start == 0 ? 0 : latin.lastIndexOf('\n', token.start - 1) + 1;
    var lineEnd = latin.indexOf('\n', token.end);
    if (lineEnd < 0) {
      lineEnd = latin.length;
    }
    final line = latin.substring(lineStart, lineEnd).toLowerCase();
    final rialAt = _indexOfAny(line, const ['ریال', 'rial']);
    final tomanAt = _indexOfAny(line, const ['تومان', 'تومن', 'toman']);
    if (rialAt >= 0 && (tomanAt < 0 || rialAt < tomanAt)) {
      unit = 'rial';
    } else if (tomanAt >= 0) {
      unit = 'toman';
    }
  }
  final isRial =
      unit == 'rial' || (unit == null && (rial || token.digitCount >= 11));
  if (isRial) {
    if (token.fraction.isEmpty) {
      return token.value;
    }
    final scale = token.fraction.length == 1 ? 10 : 100;
    final fractionValue = int.parse(token.fraction);
    // Round half up to the nearest whole Rial.
    return token.value + (fractionValue * 2 >= scale ? 1 : 0);
  }
  var result = token.value * 10;
  if (token.fraction.isNotEmpty) {
    final scale = token.fraction.length == 1 ? 10 : 100;
    // fraction of a Toman, in Rial: fraction/scale * 10, rounded.
    result += (int.parse(token.fraction) * 10 * 2 + scale) ~/ (scale * 2);
  }
  return result;
}

/// Finds the stated balance after مانده or موجودی. Handles thousand
/// separators (commas, Persian/Arabic separators ٬ ،, grouped
/// spaces), Persian/Arabic digits, a leading or trailing minus
/// sign (overdraft — audit F-29: the sign used to be eaten by the
/// regex and an overdraft parsed as a positive balance), and
/// decimals. A number token never spans a line break: Refah
/// messages put a date on the line after the balance, and a token
/// that swallowed newlines glued the date's digits onto the
/// balance. When several balances appear, the last one wins,
/// because it is the newest statement in the message.
///
/// Guards (R-104, audit F-29):
/// - The keyword must be a whole word. Blu's campaign message
///   "روی موجودیت ۲ بار حساب کن" contains موجودی inside موجودیت,
///   and the ۲ after it is a count, not money — so a keyword
///   immediately followed by a Persian letter is not a match.
/// - A bare count is not a balance: a candidate with fewer than
///   four digits must be followed by a Toman or Rial unit.
/// - More than twelve digits is a card/account number, never a
///   balance: «موجودی کارت <16-digit>» names the card, and the
///   scan continues past it for the real balance on the line.
///
/// Returns the balance in Rial (negative for an overdraft).
int? parseBalance(String body) {
  final latin = toLatinDigits(body);
  final rial = isRialDenominated(latin);
  int? result;
  var resultOffset = -1;
  for (final keyword in const ['مانده', 'موجودی']) {
    var searchFrom = 0;
    while (true) {
      final at = latin.indexOf(keyword, searchFrom);
      if (at < 0) {
        break;
      }
      searchFrom = at + keyword.length;
      final afterKeyword = at + keyword.length;
      // Whole-word rule: موجودیت is not موجودی.
      if (afterKeyword < latin.length &&
          latin.codeUnitAt(afterKeyword) >= 0x0600 &&
          latin.codeUnitAt(afterKeyword) <= 0x06FF) {
        continue;
      }
      // Scan the rest of the line (at most ~40 chars) for the
      // first plausible money token.
      var lineEnd = latin.indexOf('\n', afterKeyword);
      if (lineEnd < 0 || lineEnd > afterKeyword + 40) {
        lineEnd =
            afterKeyword + 40 < latin.length ? afterKeyword + 40 : latin.length;
      }
      final segment = latin.substring(afterKeyword, lineEnd);
      for (final token in _numberTokens(segment)) {
        final absolute = (
          value: token.value,
          fraction: token.fraction,
          digitCount: token.digitCount,
          start: afterKeyword + token.start,
          end: afterKeyword + token.end,
        );
        if (!_isPlausibleAmount(latin, absolute)) {
          // A card/account number naming the account («موجودی
          // کارت 6037…»): skip it and keep scanning the line for
          // the balance itself.
          continue;
        }
        // Sign: a '-' right before the token (allowing spaces and
        // a colon), or a trailing '-' right after it (RTL style
        // «۵۰۰٬۰۰۰- تومان»), means overdraft.
        final before = latin.substring(afterKeyword, absolute.start);
        var negative = RegExp(r'-\s*$').hasMatch(before) ||
            RegExp(r'^-\s*$').hasMatch(before.trim());
        if (!negative &&
            absolute.end < latin.length &&
            latin[absolute.end] == '-') {
          negative = true;
        }
        final value = _tokenToRial(absolute, latin, rial);
        // Several balances: the one latest in the message wins.
        // Keyword loop order (مانده before موجودی) must not let an
        // earlier موجودی overwrite a later مانده, so track position.
        if (absolute.start >= resultOffset) {
          resultOffset = absolute.start;
          result = negative ? -value : value;
        }
        break;
      }
    }
  }
  return result;
}

/// Start offsets of the tokens [parseBalance] would read as a
/// stated balance. The transaction parser excludes them: a
/// balance is not a movement amount, and «واریز به حساب شما انجام
/// شد\nمانده: ۱٬۰۰۰٬۰۰۰» must not book the balance as the deposit.
Set<int> _balanceTokenOffsets(String latin) {
  final offsets = <int>{};
  for (final keyword in const ['مانده', 'موجودی']) {
    var searchFrom = 0;
    while (true) {
      final at = latin.indexOf(keyword, searchFrom);
      if (at < 0) {
        break;
      }
      searchFrom = at + keyword.length;
      final afterKeyword = at + keyword.length;
      if (afterKeyword < latin.length &&
          latin.codeUnitAt(afterKeyword) >= 0x0600 &&
          latin.codeUnitAt(afterKeyword) <= 0x06FF) {
        continue;
      }
      var lineEnd = latin.indexOf('\n', afterKeyword);
      if (lineEnd < 0 || lineEnd > afterKeyword + 40) {
        lineEnd =
            afterKeyword + 40 < latin.length ? afterKeyword + 40 : latin.length;
      }
      final segment = latin.substring(afterKeyword, lineEnd);
      for (final token in _numberTokens(segment)) {
        final absolute = (
          value: token.value,
          fraction: token.fraction,
          digitCount: token.digitCount,
          start: afterKeyword + token.start,
          end: afterKeyword + token.end,
        );
        if (_isPlausibleAmount(latin, absolute)) {
          offsets.add(absolute.start);
          break;
        }
      }
    }
  }
  return offsets;
}

/// True when [token] is an identifier or a date/time fragment,
/// not money: immediately after حساب/کارت/شماره/پیگیری/مرجع (only
/// spaces/colons between), or flanked by '/' or ':' with digits
/// (1405/08/28, 19:27). «برداشت از حساب 0000009484 …» must not
/// book the account number as the withdrawal amount; «برداشت از
/// حساب شما ۱۰۰٬۰۰۰ تومان» still books, because شما stands
/// between حساب and the amount.
bool _isIdentifierOrDateToken(String latin, _NumberToken token) {
  if (token.start > 0 && token.end < latin.length) {
    final before = latin[token.start - 1];
    final after = latin[token.end];
    if ((before == '/' || before == ':') &&
        RegExp(r'[0-9]')
            .hasMatch(latin[token.start - 2 < 0 ? 0 : token.start - 2])) {
      return true;
    }
    if ((after == '/' || after == ':') &&
        token.end + 1 < latin.length &&
        RegExp(r'[0-9]').hasMatch(latin[token.end + 1])) {
      return true;
    }
    // Dotted date fragment: «1405.08.25» tokenises as 1405.08
    // followed by .25 — a money decimal is never followed by
    // another dotted group.
    if (after == '.' &&
        token.fraction.isNotEmpty &&
        token.end + 1 < latin.length &&
        RegExp(r'[0-9]').hasMatch(latin[token.end + 1])) {
      return true;
    }
  }
  final from = token.start - 16 < 0 ? 0 : token.start - 16;
  final window = latin.substring(from, token.start);
  for (final word in const [
    'حساب',
    'کارت',
    'شماره',
    'پیگیری',
    'مرجع',
    'شناسه'
  ]) {
    final at = window.lastIndexOf(word);
    if (at >= 0 &&
        RegExp(r'^[\s:：]*$').hasMatch(window.substring(at + word.length))) {
      return true;
    }
  }
  return false;
}

/// A parsed transaction: a signed amount in Rial and whether the money
/// came in (deposit) or went out (withdrawal).
class ParsedTransaction {
  ParsedTransaction({required this.amount, required this.isDeposit});

  /// Signed Rial amount: positive = money in, negative = money out.
  final int amount;
  final bool isDeposit;
}

/// One movement-direction signal in a message: a keyword/phrase
/// occurrence and whether it means money in or out. [penalty]
/// deprioritises weak signals (a کارمزد fee line inside a deposit
/// message must not outrank the واریز itself when both carry
/// amounts and there is no مبلغ anchor).
typedef _Signal = ({
  int start,
  int end,
  bool isDeposit,
  int penalty,
  bool amountAfterOnly,
  int window,
});

/// Direction signals, strongest phrases first. Audit F-07: the old
/// parser knew only برداشت/خرید/واریز/نشست and defaulted مبلغ-only
/// messages to DEPOSIT, so «کارمزد مبلغ ۱۰٬۰۰۰ تومان کسر شد» booked
/// as money IN. Fees, deductions, transfers out and bill payments
/// are withdrawals; credits (بستانکار) and money landing (نشست)
/// are deposits.
const List<({String phrase, bool isDeposit, int penalty, bool afterOnly})>
    _directionPhrases = [
  // Own-account movement phrases are the strongest context: in a
  // message naming both sides («از حساب شما کسر شد و به حساب
  // مقصد واریز شد مبلغ …») the side that names YOUR account is
  // the movement that books here. Negative penalty = bonus.
  (phrase: 'از حساب شما کسر', isDeposit: false, penalty: -50, afterOnly: false),
  (
    phrase: 'از حساب شما برداشت',
    isDeposit: false,
    penalty: -50,
    afterOnly: false
  ),
  (
    phrase: 'به حساب شما واریز',
    isDeposit: true,
    penalty: -50,
    afterOnly: false
  ),
  (
    phrase: 'به حساب شما افزوده',
    isDeposit: true,
    penalty: -50,
    afterOnly: false
  ),
  (
    phrase: 'انتقال به حساب شما',
    isDeposit: true,
    penalty: -10,
    afterOnly: false
  ),
  (phrase: 'کسر شد', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'کسر گردید', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'کسر از حساب', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'برداشت شد', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'برداشت', isDeposit: false, penalty: 0, afterOnly: false),
  // خرید: the amount always follows the word; the account number
  // sits right before خرید and must never be the amount.
  (phrase: 'خرید', isDeposit: false, penalty: 0, afterOnly: true),
  (phrase: 'پرداخت قبض', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'پرداخت شد', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'پرداخت', isDeposit: false, penalty: 5, afterOnly: false),
  (phrase: 'انتقال وجه', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'انتقال به', isDeposit: false, penalty: 0, afterOnly: false),
  (phrase: 'انتقال', isDeposit: false, penalty: 5, afterOnly: false),
  (phrase: 'بدهکار', isDeposit: false, penalty: 0, afterOnly: false),
  // A fee is money out, but a fee LINE inside a bigger movement
  // message is the weak signal (see _Signal.penalty).
  (phrase: 'کارمزد', isDeposit: false, penalty: 30, afterOnly: true),
  (phrase: 'واریز شد', isDeposit: true, penalty: 0, afterOnly: false),
  (phrase: 'واریز', isDeposit: true, penalty: 0, afterOnly: false),
  (phrase: 'بستانکار', isDeposit: true, penalty: 0, afterOnly: false),
  (phrase: 'افزوده شد', isDeposit: true, penalty: 0, afterOnly: false),
  (phrase: 'اضافه شد', isDeposit: true, penalty: 0, afterOnly: false),
  // نشست: money that "landed" (Blu referral rewards state no
  // واریز); the amount precedes it behind a long phrase, so it
  // gets a wide search window.
  (phrase: 'نشست', isDeposit: true, penalty: 0, afterOnly: false),
];

/// Spaced, glued and ZWNJ forms of a Persian phrase. R-366
/// generalization (owner 2026-12-15): Mellat glues numbers onto
/// labels with no separator, and another bank may glue the words
/// of a phrase the same way («کسرشد», «بهحساب شما واریز»), so
/// every multi-word phrase is matched in all three shapes.
List<String> _phraseVariants(String phrase) {
  if (!phrase.contains(' ')) {
    return [phrase];
  }
  return [
    phrase,
    phrase.replaceAll(' ', ''),
    phrase.replaceAll(' ', '\u200C'),
  ];
}

/// True when [body] contains any of [phrases] in spaced, glued or
/// ZWNJ form (see [_phraseVariants]).
bool _containsAnyVariant(String body, List<String> phrases) {
  return phrases.any(
    (phrase) => _phraseVariants(phrase).any(body.contains),
  );
}

List<_Signal> _directionSignals(String latin) {
  final signals = <_Signal>[];
  for (final entry in _directionPhrases) {
    for (final variant in _phraseVariants(entry.phrase)) {
      var searchFrom = 0;
      while (true) {
        final at = latin.indexOf(variant, searchFrom);
        if (at < 0) {
          break;
        }
        searchFrom = at + variant.length;
        // Skip an occurrence already covered by a longer phrase at
        // the same spot («برداشت» inside «برداشت شد»).
        final covered = signals.any(
          (s) => at >= s.start && at < s.end && s.isDeposit == entry.isDeposit,
        );
        if (covered) {
          continue;
        }
        signals.add((
          start: at,
          end: at + variant.length,
          isDeposit: entry.isDeposit,
          penalty: entry.penalty,
          amountAfterOnly: entry.afterOnly,
          window: entry.phrase == 'نشست' ? 100 : 60,
        ));
      }
    }
  }
  return signals;
}

/// The plausible amount token nearest to [signal], searching after
/// it (and before it unless the signal is amount-after-only), over
/// EVERY occurrence the caller passes — audit F-07: only the first
/// keyword occurrence within 60 chars used to be searched, so a
/// second, amount-carrying occurrence was invisible. Returns the
/// token and its character distance from the signal.
({_NumberToken token, int distance})? _amountNearSignal(
  String latin,
  _Signal signal, {
  required Set<int> balanceOffsets,
}) {
  ({_NumberToken token, int distance})? best;
  for (final token in _numberTokens(latin)) {
    if (!_isPlausibleAmount(latin, token) ||
        balanceOffsets.contains(token.start) ||
        _isIdentifierOrDateToken(latin, token)) {
      continue;
    }
    int? distance;
    if (token.start >= signal.end) {
      distance = token.start - signal.end;
      if (distance > signal.window) {
        continue;
      }
    } else if (token.end <= signal.start && !signal.amountAfterOnly) {
      distance = signal.start - token.end;
      if (distance > signal.window) {
        continue;
      }
    } else {
      continue;
    }
    if (best == null || distance < best.distance) {
      best = (token: token, distance: distance);
    }
  }
  return best;
}

/// Parses the transaction amount from a bank SMS.
///
/// Audit F-07 redesign. Direction comes from the movement context,
/// never from a fixed keyword priority:
/// - With a مبلغ anchor, the amount is the plausible token nearest
///   مبلغ (every مبلغ occurrence is considered), and the direction
///   is the signal nearest that amount — so «کارمزد مبلغ ۱۰٬۰۰۰
///   تومان کسر شد» is a withdrawal, a transfer/bill payment with
///   مبلغ is a withdrawal, and a message containing both واریز and
///   برداشت is decided by which movement the amount belongs to,
///   not by which keyword outranks the other. An explicit sign on
///   the amount («مبلغ: -۵۰٬۰۰۰») decides when no signal is near.
///   With no signal and no sign, مبلغ alone keeps the historical
///   deposit default («مبلغ تراکنش: ۵۰٬۰۰۰ تومان»).
/// - Without مبلغ, every direction-signal occurrence is paired
///   with its nearest plausible amount and the closest pair wins
///   (earliest amount breaks ties, so the first-stated movement
///   books when a message states two). Fee lines are penalised so
///   a کارمزد line inside a واریز message does not steal it.
/// - A bare signed amount line («-۱۵۰٬۰۰۰» alone on a line, no
///   keyword anywhere — audit F-29 invisible transfer formats)
///   books with its stated sign.
///
/// A dynamic-password (رمز پویا) message is never a transaction,
/// even though it quotes a purchase amount. A bare count is never
/// an amount (R-104). Returns null when nothing parses.
ParsedTransaction? parseTransaction(String body) {
  final latin = toLatinDigits(body);
  final rial = isRialDenominated(latin);
  if (_isStrongOtp(latin)) {
    return null;
  }
  final signals = _directionSignals(latin);
  final balanceOffsets = _balanceTokenOffsets(latin);

  // مبلغ-anchored path.
  final mablaghOffsets = <int>[];
  var searchFrom = 0;
  while (true) {
    final at = latin.indexOf('مبلغ', searchFrom);
    if (at < 0) {
      break;
    }
    mablaghOffsets.add(at);
    searchFrom = at + 'مبلغ'.length;
  }
  if (mablaghOffsets.isNotEmpty) {
    ({_NumberToken token, int distance})? best;
    for (final at in mablaghOffsets) {
      final anchor = (
        start: at,
        end: at + 'مبلغ'.length,
        isDeposit: true,
        penalty: 0,
        amountAfterOnly: false,
        window: 60,
      );
      final found =
          _amountNearSignal(latin, anchor, balanceOffsets: balanceOffsets);
      if (found != null && (best == null || found.distance < best.distance)) {
        best = found;
      }
    }
    if (best != null) {
      final token = best.token;
      // Direction: the signal nearest the amount token.
      _Signal? nearest;
      var nearestDistance = 1 << 30;
      for (final signal in signals) {
        final distance = signal.end <= token.start
            ? token.start - signal.end
            : (signal.start >= token.end ? signal.start - token.end : 0);
        final scored = distance + signal.penalty;
        if (scored < nearestDistance ||
            (scored == nearestDistance &&
                nearest != null &&
                signal.end - signal.start > nearest.end - nearest.start)) {
          nearestDistance = scored;
          nearest = signal;
        }
      }
      // مبلغ does not always name THIS movement («مبلغ قبلی
      // ۱٬۰۰۰ ریال بود» after a برداشت line): when no movement
      // signal is tied to the مبلغ token but a strong signal
      // carries its own amount right next to it, that pair is
      // the transaction and مبلغ is a bystander.
      if (nearestDistance > 30) {
        var tightPairExists = false;
        for (final signal in signals) {
          if (signal.penalty > 5) {
            continue;
          }
          final found = _amountNearSignal(
            latin,
            signal,
            balanceOffsets: balanceOffsets,
          );
          if (found != null &&
              found.token.start != token.start &&
              found.distance + signal.penalty <= 12) {
            tightPairExists = true;
            break;
          }
        }
        if (tightPairExists) {
          // Fall through to the signal-paired path below.
          return _parseBySignalPair(latin, rial, signals, balanceOffsets);
        }
      }
      bool isDeposit;
      if (nearest != null && nearestDistance <= 80) {
        isDeposit = nearest.isDeposit;
      } else {
        // Explicit sign right before the amount decides; otherwise
        // the historical مبلغ-only deposit default.
        final before = latin.substring(
          token.start - 3 < 0 ? 0 : token.start - 3,
          token.start,
        );
        isDeposit = !before.contains('-');
      }
      final rialAmount = _tokenToRial(token, latin, rial);
      return ParsedTransaction(
        amount: isDeposit ? rialAmount : -rialAmount,
        isDeposit: isDeposit,
      );
    }
  }

  return _parseBySignalPair(latin, rial, signals, balanceOffsets);
}

/// Signal-paired path (no مبلغ anchor, or مبلغ was a bystander):
/// closest signal↔amount pair wins, then the bare signed-line
/// fallback. See [parseTransaction].
ParsedTransaction? _parseBySignalPair(
  String latin,
  bool rial,
  List<_Signal> signals,
  Set<int> balanceOffsets,
) {
  // Signal-paired path: closest signal↔amount pair wins.
  ({_NumberToken token, bool isDeposit, int score})? bestPair;
  for (final signal in signals) {
    final found =
        _amountNearSignal(latin, signal, balanceOffsets: balanceOffsets);
    if (found == null) {
      continue;
    }
    final score = found.distance + signal.penalty;
    if (bestPair == null ||
        score < bestPair.score ||
        (score == bestPair.score && found.token.start < bestPair.token.start)) {
      bestPair = (
        token: found.token,
        isDeposit: signal.isDeposit,
        score: score,
      );
    }
  }
  if (bestPair != null) {
    final rialAmount = _tokenToRial(bestPair.token, latin, rial);
    return ParsedTransaction(
      amount: bestPair.isDeposit ? rialAmount : -rialAmount,
      isDeposit: bestPair.isDeposit,
    );
  }

  // Bare signed amount line fallback (audit F-29): a line that is
  // only a signed number (plus an optional unit) is a movement
  // with that sign, in a message that also states a balance —
  // the balance requirement keeps stray signed numbers in other
  // texts from booking.
  if (latin.contains('مانده') || latin.contains('موجودی')) {
    for (final line in latin.split('\n')) {
      final match = RegExp(
        r'^\s*([-+])([0-9][0-9,٬،. ]*?)\s*(تومان|تومن|ریال)?\s*$',
      ).firstMatch(line.trim());
      if (match == null) {
        continue;
      }
      final token = _parseToken(match.group(2)!.trim(), 0);
      if (token == null || token.digitCount < 4 || token.digitCount > 12) {
        continue;
      }
      final isDeposit = match.group(1) == '+';
      final unitWord = match.group(3);
      final rialAmount = unitWord == null
          ? _tokenToRial(token, latin, rial)
          : (unitWord == 'ریال' ? token.value : token.value * 10);
      return ParsedTransaction(
        amount: isDeposit ? rialAmount : -rialAmount,
        isDeposit: isDeposit,
      );
    }
  }
  return null;
}

/// Every account clue the body states (audit F-18), labelled
/// numbers first: a number after حساب / شماره حساب / کارت is
/// the account identity the bank itself labels, so it wins
/// over any bare 16-digit run elsewhere in the text (a
/// tracking/reference number must not pose as the card). Bare
/// 16-digit card numbers are accepted only with digit
/// boundaries — not as a slice of a longer digit run. The
/// list is deduplicated, labelled clues before bare ones, so
/// a message stating both card and account numbers carries
/// both and either form can route to the one real account.
List<String> extractAccountClues(String body) {
  final latin = toLatinDigits(body);
  final clues = <String>[];
  void add(String digits) {
    if (digits.length >= 8 && !clues.contains(digits)) {
      clues.add(digits);
    }
  }

  // Labelled: حساب/شماره/کارت followed (within a short gap) by
  // a digit run. The run stops at the first non-digit
  // separator group that is not between digits, and a run
  // longer than 34 digits is not an account number.
  for (final match in RegExp(
    r'(?:حساب|شماره|کارت)[^0-9*]{0,30}?([0-9](?:[ \-]?[0-9]){7,33})(?![0-9])',
  ).allMatches(latin)) {
    final digits = match.group(1)!.replaceAll(RegExp(r'\D'), '');
    // A labelled run that is really an amount/balance tail
    // (very long) is not identity.
    if (digits.length <= 34) add(digits);
  }
  // Bare card numbers: exactly 16 digits, optionally grouped,
  // with non-digit boundaries on both sides so a 16-digit
  // slice of a longer reference number never matches.
  for (final match in RegExp(
    r'(?<![0-9])([0-9]{4}(?:[ \-][0-9]{4}){3}|[0-9]{16})(?![0-9])',
  ).allMatches(latin)) {
    add(match.group(1)!.replaceAll(RegExp(r'\D'), ''));
  }
  return clues;
}

/// The primary account clue: the first labelled number, else
/// a bare card number, else null. See [extractAccountClues].
String? extractAccountClue(String body) {
  final clues = extractAccountClues(body);
  return clues.isEmpty ? null : clues.first;
}

/// A masked account/card clue ('*1234') when the body states
/// only a masked number (audit F-18): stars followed by the
/// last four digits, or a partly shown number ending in four
/// digits. Returns '*dddd' or null. Masked identity is weak:
/// routing requires a unique same-bank account ending in
/// those digits, otherwise the message is held as a
/// candidate — it must never fall through to a clue-less
/// guess onto a different account.
String? extractMaskedAccountClue(String body) {
  final latin = toLatinDigits(body);
  final match = RegExp(r'\*{2,}[ \-]?([0-9]{4})(?![0-9])').firstMatch(latin) ??
      RegExp(r'[0-9]{2,}\*{2,}([0-9]{4})(?![0-9])').firstMatch(latin);
  if (match == null) return null;
  return '*${match.group(1)}';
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
/// Strong one-time-code markers, in spaced/glued/ZWNJ forms, plus
/// «رمز» glued straight onto the code digits («رمز123456» — the
/// R-366 no-separator shape). «رمز کارت …» with no digits after it
/// is not a code and does not match.
bool _isStrongOtp(String body) {
  if (_containsAnyVariant(body, _strongOtpKeywords)) {
    return true;
  }
  return RegExp(r'رمز[:：]?[\s\u200C]*[0-9۰-۹٠-٩]{4,}').hasMatch(body);
}

bool isOtpOrAd(String body) {
  if (_isStrongOtp(body)) {
    return true;
  }
  if (_containsAnyVariant(body, _adKeywords) &&
      parseTransaction(body) == null &&
      parseBalance(body) == null) {
    return true;
  }
  if (_hasTransactionKeyword(body)) {
    return false;
  }
  return _containsAnyVariant(body, _otpKeywords) ||
      _containsAnyVariant(body, _adKeywords);
}
