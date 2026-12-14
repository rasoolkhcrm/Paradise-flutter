// Presentation formatting for Paradise, ported from the TypeScript
// originals in rasoolkhcrm/Paradise (src/shared/utils/money.ts,
// src/shared/utils/jalali.ts, src/shared/utils/today.ts).
//
// MONEY RULE (Paradise, binding): amounts are stored and calculated
// as integer Rial. 1 Toman = 10 Rial. Display is in whole Toman via
// [formatToman]: Rial ~/ 10 truncated toward zero, never rounded.
// A sub-Toman negative displays as plain "۰", never "−۰". Display
// values never feed back into calculations.
//
// R-332 display rules (approved prototype): Persian digits, the
// thousands separator is ٬ (U+066C, never a Latin comma), the
// decimal separator in compact prices is ٫ (U+066B), the currency
// unit always follows the amount ("۲٬۴۵۹٬۰۵۹ تومان"), and a
// negative sign sits adjacent to the number in RTL reading order
// ("۹۹٬۰۰۰−" on screen, unit following or below it).
//
// JALALI RULE: the conversion is the arithmetic Persian calendar
// (33-year-cycle break table, the same math as the public-domain
// jalaali-js reference), exact for 1900–2100 Gregorian, pure integer
// math, no dependencies. Ported from jalali.ts (jalCal / g2d / d2g /
// j2d / d2j). Dates are date-only; times are shown from the device
// local clock (Tehran on the owner's devices — see the note on
// [formatDateTimeMillis]).

import 'package:paradise/accounting/bank_identifiers.dart';

export 'package:paradise/accounting/bank_identifiers.dart'
    show normalizeBankIdentifier;

const String _faDigits = '۰۱۲۳۴۵۶۷۸۹';

/// Latin digits 0-9 in [text] become Persian digits.
String toFaDigits(String text) {
  return text.replaceAllMapped(
    RegExp(r'[0-9]'),
    (m) => _faDigits[int.parse(m.group(0)!)],
  );
}

/// True when [locale] is Persian (starts with 'fa').
bool isFaLocale(String locale) => locale.toLowerCase().startsWith('fa');

/// Whole Tomans for a Rial amount, truncated toward zero, with
/// Persian digits and ٬ thousands separators. Never rounds.
String formatToman(int rial) {
  final whole = rial ~/ 10;
  final abs = whole.abs().toString();
  final grouped = _groupThousands(abs);
  final digits = toFaDigits(grouped);
  if (whole < 0) {
    // The fa-IR negative prefix (LRM + U+2212 minus), as in
    // Paradise money.ts: a sub-Toman negative is 0, never "−۰".
    return '\u200e−$digits';
  }
  return digits;
}

/// Whole number with Persian digits and ٬ thousands separators.
/// Used for display-only equivalents (for example whole dollars);
/// the caller owns any conversion/truncation before formatting.
String formatWholeNumberFa(int value) {
  final sign = value < 0 ? '\u200e−' : '';
  return '$sign${toFaDigits(_groupThousands(value.abs().toString()))}';
}

/// Rial amount with Persian digits, separators and the unit word.
String formatRial(int rial) {
  final sign = rial < 0 ? '\u200e−' : '';
  return '$sign${toFaDigits(_groupThousands(rial.abs().toString()))} ریال';
}

/// Toman amount with the unit word, for display (e.g. "۱۲٬۳۴۵ تومان").
/// The unit always follows the amount.
String formatTomanWithUnit(int rial) => '${formatToman(rial)} تومان';

/// Compact Toman price for file cards and summaries (R-332):
/// "۳٫۸۵ میلیارد تومان", "۱۸ میلیون تومان", "۴۵۰ هزار تومان".
/// [perMonth] appends the rent suffix: "۱۸ میلیون تومان / ماه".
///
/// The Rial amount is first truncated to whole Toman (the money
/// rule), then scaled; the fraction keeps at most two decimals,
/// TRUNCATED toward zero — never rounded — and trailing zeros are
/// dropped. Amounts under one thousand Toman fall back to the
/// full [formatTomanWithUnit]. A sub-Toman negative is plain
/// "۰ تومان", never "−۰".
String formatCompactToman(int rial, {bool perMonth = false}) {
  final whole = rial ~/ 10;
  final suffix = perMonth ? ' / ماه' : '';
  if (whole.abs() < 1000) {
    return '${formatTomanWithUnit(rial)}$suffix';
  }
  final (scale, unit) = switch (whole.abs()) {
    >= 1000000000 => (1000000000, 'میلیارد'),
    >= 1000000 => (1000000, 'میلیون'),
    _ => (1000, 'هزار'),
  };
  // Hundredths of the scaled value, truncated toward zero with
  // integer math only: (whole / scale) kept to two decimals.
  final hundredths = (whole.abs() * 100) ~/ scale;
  final integerPart = hundredths ~/ 100;
  var fraction = (hundredths % 100).toString().padLeft(2, '0');
  fraction = fraction.replaceAll(RegExp(r'0+$'), '');
  final number = fraction.isEmpty
      ? toFaDigits(_groupThousands(integerPart.toString()))
      : '${toFaDigits(_groupThousands(integerPart.toString()))}'
          '\u066b${toFaDigits(fraction)}';
  final sign = whole < 0 ? '\u200e−' : '';
  return '$sign$number $unit تومان$suffix';
}

/// Area in square metres (M-2, screenshot review V2): a whole area
/// shows with no fractional part ("۱۲۰", never "۱۲۰.۰" — the tiny
/// ".۰" reads as "۱۲۰۰" at a glance); a real fraction keeps only
/// its significant decimals ("۱۲۰.۵" stays, "۱۲۰.۵۰" becomes
/// "۱۲۰.۵"). The "." mark matches the coordinates display
/// elsewhere in the app.
String formatAreaSqm(double area) {
  if (area == area.truncateToDouble()) {
    return toFaDigits('${area.toInt()}');
  }
  var text = area.toString();
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return toFaDigits(text);
}

String _groupThousands(String digits) {
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) {
      buffer.write('\u066c');
    }
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

/// Groups a number in fours for display ("1234 5678 ...", old
/// R-071): card, account and Sheba numbers are all shown this
/// way, at one unified size and weight (old R-074).
String groupInFours(String number) {
  final normalized = normalizeBankIdentifier(number);
  if (normalized.isEmpty) {
    return '';
  }
  final groups = <String>[];
  for (var i = 0; i < normalized.length; i += 4) {
    final end = i + 4 <= normalized.length ? i + 4 : normalized.length;
    groups.add(normalized.substring(i, end));
  }
  return groups.join(' ');
}

/// Full bank identifier for display (R-353): a known card,
/// account or Sheba number is shown COMPLETE — grouped in fours,
/// Persian digits in the Persian UI, rendered LTR by the caller.
/// Nothing known is masked. The one exception is a value that is
/// only a known last-four tail (four digits or fewer, no
/// letters): it is shown as the incomplete tail it is
/// ("•••• ۶۷۸۹") so the app never invents the unknown digits or
/// presents a tail as a complete number.
String formatBankIdentifier(String number, String locale) {
  final normalized = normalizeBankIdentifier(number);
  if (normalized.isEmpty) {
    return '';
  }
  final digitCount = normalized.replaceAll(RegExp(r'\D'), '').length;
  final hasLetters = normalized.contains(RegExp(r'[A-Z]'));
  if (!hasLetters && digitCount <= 4) {
    final tail = isFaLocale(locale) ? toFaDigits(normalized) : normalized;
    return '•••• $tail';
  }
  final grouped = groupInFours(normalized);
  return isFaLocale(locale) ? toFaDigits(grouped) : grouped;
}

// ---------------------------------------------------------------------------
// Jalali conversion (ported from Paradise jalali.ts).
// ---------------------------------------------------------------------------

const List<int> _breaks = [
  -61,
  9,
  38,
  199,
  426,
  686,
  756,
  818,
  1111,
  1181,
  1210,
  1635,
  2060,
  2097,
  2192,
  2262,
  2324,
  2394,
  2456,
  3178,
];

int _div(int a, int b) => (a / b).truncate();
int _mod(int a, int b) => a - (a / b).truncate() * b;

({int leap, int gy, int march}) _jalCal(int jy) {
  final gy = jy + 621;
  var leapJ = -14;
  var jp = _breaks[0];
  var jump = 0;
  for (var i = 1; i < _breaks.length; i++) {
    final jm = _breaks[i];
    jump = jm - jp;
    if (jy < jm) break;
    leapJ += _div(jump, 33) * 8 + _div(_mod(jump, 33), 4);
    jp = jm;
  }
  var n = jy - jp;
  leapJ += _div(n, 33) * 8 + _div(_mod(n, 33) + 3, 4);
  if (_mod(jump, 33) == 4 && jump - n == 4) leapJ += 1;
  final leapG = _div(gy, 4) - _div((_div(gy, 100) + 1) * 3, 4) - 150;
  final march = 20 + leapJ - leapG;
  if (jump - n < 6) n = n - jump + _div(jump + 4, 33) * 33;
  var leap = _mod(_mod(n + 1, 33) - 1, 4);
  if (leap == -1) leap = 4;
  return (leap: leap, gy: gy, march: march);
}

int _g2d(int gy, int gm, int gd) {
  final d = _div((gy + _div(gm - 8, 6) + 100100) * 1461, 4) +
      _div(153 * _mod(gm + 9, 12) + 2, 5) +
      gd -
      34840408;
  return d - _div(_div(gy + 100100 + _div(gm - 8, 6), 100) * 3, 4) + 752;
}

({int gy, int gm, int gd}) _d2g(int jdn) {
  var j = 4 * jdn + 139361631;
  j += _div(_div(4 * jdn + 183187720, 146097) * 3, 4) * 4 - 3908;
  final i = _div(_mod(j, 1461), 4) * 5 + 308;
  final gd = _div(_mod(i, 153), 5) + 1;
  final gm = _mod(_div(i, 153), 12) + 1;
  final gy = _div(j, 1461) - 100100 + _div(8 - gm, 6);
  return (gy: gy, gm: gm, gd: gd);
}

({int jy, int jm, int jd}) _d2j(int jdn) {
  final g = _d2g(jdn);
  var jy = g.gy - 621;
  final r = _jalCal(jy);
  final jdn1f = _g2d(g.gy, 3, r.march);
  var k = jdn - jdn1f;
  if (k >= 0) {
    if (k <= 185) {
      return (jy: jy, jm: 1 + _div(k, 31), jd: _mod(k, 31) + 1);
    }
    k -= 186;
  } else {
    jy -= 1;
    k += 179;
    if (r.leap == 1) k += 1;
  }
  return (jy: jy, jm: 7 + _div(k, 30), jd: _mod(k, 30) + 1);
}

/// Gregorian (gy, gm, gd) -> Jalali (jy, jm, jd).
({int jy, int jm, int jd}) toJalali(int gy, int gm, int gd) {
  return _d2j(_g2d(gy, gm, gd));
}

const List<String> jalaliMonthNamesFa = [
  'فروردین',
  'اردیبهشت',
  'خرداد',
  'تیر',
  'مرداد',
  'شهریور',
  'مهر',
  'آبان',
  'آذر',
  'دی',
  'بهمن',
  'اسفند',
];

/// Gregorian epoch millis -> Jalali date parts, using the device local
/// calendar day (Tehran on the owner's devices).
({int jy, int jm, int jd}) jalaliFromMillis(int millis) {
  final d = DateTime.fromMillisecondsSinceEpoch(millis);
  return toJalali(d.year, d.month, d.day);
}

/// Display format used by the Paradise accounting UI: "۱۹ آبان ۱۴۰۵"
/// with Persian digits.
String formatJalaliDateMillis(int millis) {
  final j = jalaliFromMillis(millis);
  return toFaDigits('${j.jd} ${jalaliMonthNamesFa[j.jm - 1]} ${j.jy}');
}

/// Date + time for a transaction row: "۱۹ آبان ۱۴۰۵، ۲۱:۲۱".
///
/// NOTE: the time comes from the device local clock. Paradise's web
/// app renders Tehran time explicitly (todayInTehran / Intl with
/// timeZone Asia/Tehran); a Flutter build that must be exact on a
/// non-Tehran device needs a timezone package — this is a known gap,
/// see README.md.
String formatDateTimeMillis(int millis, String locale) {
  final date = formatJalaliDateMillis(millis);
  final d = DateTime.fromMillisecondsSinceEpoch(millis);
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  final time = isFaLocale(locale) ? toFaDigits('$hh:$mm') : '$hh:$mm';
  return '$date، $time';
}
