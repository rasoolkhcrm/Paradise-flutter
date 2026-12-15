// Iranian bank detection from an SMS body only. The sender is
// NEVER consulted (owner rule): SMS sender identity is
// unauthenticated, so a spoofed sender must not decide the bank.
//
// SOURCE: Locket SMS Engine v0.15.0, logic preserved verbatim. The only
// change is the isFaLocale helper (see the note at the top of the file):
// Locket imported it from core/utils/format.dart, which is outside the
// engine bundle, so it is defined locally here instead.
// PARADISE CHANGE: Locket imported isFaLocale from its core/format.dart,
// which is not part of the SMS engine bundle. The helper is defined
// locally here with the same meaning (locale starts with 'fa').
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';

/// True when [locale] is Persian (starts with 'fa').
bool isFaLocale(String locale) => locale.toLowerCase().startsWith('fa');

/// One Iranian bank that the app can recognise in an SMS body.
/// To add a bank, add one entry here with its English name, Persian name
/// and Latin/brand keywords; no other code changes are needed.
class BankEntry {
  const BankEntry({
    required this.englishName,
    required this.persianName,
    required this.keywords,
  });

  final String englishName;
  final String persianName;
  final List<String> keywords;
}

const List<BankEntry> iranianBanks = [
  BankEntry(
    englishName: 'Melli',
    persianName: 'ملی',
    keywords: ['melli', 'ملی', 'bankmelli'],
  ),
  BankEntry(
    englishName: 'Mellat',
    persianName: 'ملت',
    // Mellat's older format names no bank in the body; it is
    // recognised by its bare body shape alone (see
    // [_isMellatBareFormat]), never by the 300033 sender short code.
    keywords: ['mellat', 'ملت', 'bankmellat'],
  ),
  BankEntry(
    englishName: 'Saderat',
    persianName: 'صادرات',
    keywords: ['saderat', 'صادرات'],
  ),
  BankEntry(
    englishName: 'Tejarat',
    persianName: 'تجارت',
    keywords: ['tejarat', 'تجارت'],
  ),
  BankEntry(
    englishName: 'Sepah',
    persianName: 'سپه',
    keywords: ['sepah', 'سپه'],
  ),
  BankEntry(
    englishName: 'Pasargad',
    persianName: 'پاسارگاد',
    keywords: ['pasargad', 'پاسارگاد'],
  ),
  BankEntry(
    englishName: 'Parsian',
    persianName: 'پارسیان',
    keywords: ['parsian', 'پارسیان'],
  ),
  BankEntry(
    englishName: 'Saman',
    persianName: 'سامان',
    keywords: ['saman', 'سامان'],
  ),
  BankEntry(englishName: 'Dey', persianName: 'دی', keywords: ['dey', 'دی']),
  BankEntry(
    englishName: 'Keshavarzi',
    persianName: 'کشاورزی',
    keywords: ['keshavarzi', 'کشاورزی'],
  ),
  BankEntry(
    englishName: 'Maskan',
    persianName: 'مسکن',
    keywords: ['maskan', 'مسکن'],
  ),
  BankEntry(
    englishName: 'Refah',
    persianName: 'رفاه',
    keywords: ['refah', 'رفاه'],
  ),
  BankEntry(
    englishName: 'Sina',
    persianName: 'سینا',
    keywords: ['sina', 'سینا'],
  ),
  BankEntry(
    englishName: 'Shahr',
    persianName: 'شهر',
    keywords: ['shahr', 'شهر'],
  ),
  BankEntry(
    englishName: 'Gardeshgari',
    persianName: 'گردشگری',
    keywords: ['gardeshgari', 'گردشگری'],
  ),
  BankEntry(
    englishName: 'Ansar',
    persianName: 'انصار',
    keywords: ['ansar', 'انصار'],
  ),
  BankEntry(
    englishName: 'Eghtesad Novin',
    persianName: 'اقتصاد نوین',
    keywords: [
      'eghtesad novin',
      'eghtesadnovin',
      'اقتصاد نوین',
      'اقتصادنوین',
      'enbank'
    ],
  ),
  BankEntry(
    englishName: 'Karafarin',
    persianName: 'کارآفرین',
    keywords: ['karafarin', 'کارآفرین'],
  ),
  BankEntry(
    englishName: 'Middle East',
    persianName: 'خاورمیانه',
    keywords: ['middle east', 'middleeast', 'خاورمیانه'],
  ),
  BankEntry(
    englishName: 'Post Bank',
    persianName: 'پست بانک',
    keywords: ['post bank', 'postbank', 'پست بانک', 'پستبانک'],
  ),
  BankEntry(
    englishName: 'Iran Zamin',
    persianName: 'ایران زمین',
    keywords: ['iran zamin', 'iranzamin', 'ایران زمین', 'ایرانزمین'],
  ),
  BankEntry(
    englishName: 'Sarmaye',
    persianName: 'سرمایه',
    keywords: ['sarmaye', 'سرمایه'],
  ),
  BankEntry(
    englishName: 'Ghavamin',
    persianName: 'قوامین',
    keywords: ['ghavamin', 'قوامین'],
  ),
  BankEntry(
    englishName: 'Blu',
    persianName: 'بلو',
    // Blu (BluBank, Saman's digital bank) heads its messages with the
    // bare name "بلو" and never writes the word "بانک", and its
    // transaction messages carry no card or account number at all —
    // detection relies on the first-line header alone, and routing
    // on the single account for the bank (R-062).
    keywords: ['blu', 'بلو', 'blubank'],
  ),
];

/// True when [ch] is a Persian/Arabic-script letter (U+0600–U+06FF).
/// R-366 generalization (owner 2026-12-15 «ممکنه بانک‌های دیگه هم
/// باشن که این مدلی باشن»): Persian/Arabic DIGITS (U+0660–U+0669,
/// U+06F0–U+06F9) are not letters — a bank may glue the number
/// straight onto its name or a label («تجارت۱۲۳», «مانده۱۰۹۰…»),
/// and a glued digit must not disqualify the word-boundary checks
/// that keep common-noun names («دی» in «اردیبهشت») from matching
/// inside longer words.
bool _isPersianLetter(String ch) {
  final code = ch.codeUnitAt(0);
  if (code < 0x0600 || code > 0x06FF) {
    return false;
  }
  if (code >= 0x0660 && code <= 0x0669) {
    return false;
  }
  if (code >= 0x06F0 && code <= 0x06F9) {
    return false;
  }
  return true;
}

/// True when [ch] is a digit in any script banks use (Latin,
/// Persian, Arabic-Indic) — the glue character of R-366.
bool _isAnyDigit(String ch) {
  final code = ch.codeUnitAt(0);
  return (code >= 0x30 && code <= 0x39) ||
      (code >= 0x0660 && code <= 0x0669) ||
      (code >= 0x06F0 && code <= 0x06F9);
}

const Set<String> _commonNounBanks = {
  'Melli',
  'Mellat',
  'Saderat',
  'Tejarat',
  'Sepah',
  'Saman',
  'Dey',
  'Keshavarzi',
  'Maskan',
  'Refah',
  'Sina',
  'Shahr',
  'Gardeshgari',
  'Ansar',
  'Karafarin',
  'Sarmaye',
};

/// Words that mark the bank named next to them as the OTHER side of
/// a transfer (destination/source/counterparty), not the bank that
/// sent the message. Audit F-06: a Tejarat transfer naming the
/// destination «بانک ملی» was detected as Melli, and a Blu transfer
/// mentioning «بانک ملی» lost to Melli despite Blu's header.
const List<String> _counterpartyMarkers = [
  'مقصد',
  'مبدا',
  'مبدأ',
  'گیرنده',
  'فرستنده',
  'به حساب',
  'از حساب',
  'به کارت',
  'از کارت',
  'انتقال به',
  'واریز به',
  'حواله به',
  'destination',
  'beneficiary',
];

/// All start offsets of the Persian [keyword] standing as its own
/// word in [text]: a Persian letter immediately before or after
/// disqualifies the match, so 'دی' (Dey) never matches inside
/// 'اردیبهشت' (SMS-PACK 2026-12-09: that stole a Refah pension
/// message for Dey).
List<int> _persianWordOffsets(String text, String keyword) {
  final offsets = <int>[];
  var start = 0;
  while (true) {
    final at = text.indexOf(keyword, start);
    if (at < 0) {
      return offsets;
    }
    final beforeOk = at == 0 || !_isPersianLetter(text[at - 1]);
    final afterAt = at + keyword.length;
    final afterOk = afterAt >= text.length || !_isPersianLetter(text[afterAt]);
    if (beforeOk && afterOk) {
      offsets.add(at);
    }
    start = at + 1;
  }
}

/// All start offsets of the Latin [keyword] as a WHOLE word/token
/// in [lowerText] (already lower-cased). Audit F-06: Latin
/// keywords were substring-matched, so 'dey' matched inside other
/// Latin words and 'sina' inside longer tokens. A match must not
/// be flanked by a Latin letter or digit; brand tokens such as
/// 'bankmelli' / 'blubank' / 'enbank' are keywords of their own.
List<int> _latinWordOffsets(String lowerText, String keyword) {
  final offsets = <int>[];
  var start = 0;
  while (true) {
    final at = lowerText.indexOf(keyword, start);
    if (at < 0) {
      return offsets;
    }
    bool isLatinAlnum(String ch) {
      final code = ch.codeUnitAt(0);
      return (code >= 0x61 && code <= 0x7A) || (code >= 0x30 && code <= 0x39);
    }

    final beforeOk = at == 0 || !isLatinAlnum(lowerText[at - 1]);
    final afterAt = at + keyword.length;
    final afterOk =
        afterAt >= lowerText.length || !isLatinAlnum(lowerText[afterAt]);
    if (beforeOk && afterOk) {
      offsets.add(at);
    }
    start = at + 1;
  }
}

/// True when the mention at [offset] sits in a counterparty phrase:
/// a marker such as مقصد/گیرنده/به حساب within the ~40 characters
/// before it (or «بانک مقصد»-style wording right around it). The
/// sending bank names ITSELF in a header/signature; the other bank
/// is named as the destination or source of the money.
bool _isCounterpartyMention(String body, int offset) {
  final from = offset - 40 < 0 ? 0 : offset - 40;
  final window = body.substring(from, offset).toLowerCase();
  // R-366 generalization: a marker may glue its words together
  // («بهحساب», «انتقالبه») the same way Mellat glues numbers to
  // labels, so spaced, glued and ZWNJ forms all count.
  return _counterpartyMarkers.any(
    (marker) =>
        window.contains(marker) ||
        window.contains(marker.replaceAll(' ', '')) ||
        window.contains(marker.replaceAll(' ', '\u200C')),
  );
}

/// True when [line] (trimmed) is just the bank's name, optionally
/// decorated: «بلو», «بلو 💙», «*بانک تجارت*», «Bank Melli». This is
/// the header/footer signature shape. Audit F-29: Blu's header had
/// to be EXACTLY «بلو» as the first line; a decorated header now
/// counts too, as long as the name leads the line as its own word.
bool _isBankNameLine(String line, BankEntry bank) {
  var text = line.trim();
  // Strip decorative wrapping banks put around headers.
  text = text.replaceAll(RegExp(r'^[\*\-\=\#\s]+'), '');
  text = text.replaceAll(RegExp(r'[\*\-\=\#\s]+$'), '');
  if (text.isEmpty) {
    return false;
  }
  final lower = text.toLowerCase();
  for (final name in [bank.persianName, ...bank.keywords]) {
    final candidate = name.toLowerCase();
    if (lower == candidate || lower == 'بانک $candidate') {
      return true;
    }
    // Name leads the line and what follows is not a letter of a
    // longer word («بلو 💙», «بلو:», «Tejarat Bank» is handled by
    // the adjacency rule, not here).
    if (lower.startsWith(candidate) && lower.length > candidate.length) {
      final next = lower[candidate.length];
      // R-366 generalization: a header glued to a number («بلو123»,
      // «تجارت۱۲۳») is still a header when the rest of the line
      // carries no letters.
      if (_isAnyDigit(next) &&
          !RegExp(r'[\u0600-\u06FFa-zA-Z]')
              .hasMatch(lower.substring(candidate.length))) {
        return true;
      }
      if (!_isPersianLetter(next) && !RegExp(r'[a-z]').hasMatch(next)) {
        // «بلو 💙» / «بلو:» count; «بلو عزیز …» (a sentence that
        // merely starts with the name) does not: after a space the
        // rest of the line must carry no letters at all.
        if (next != ' ' ||
            !RegExp(r'[\u0600-\u06FFa-zA-Z]')
                .hasMatch(lower.substring(candidate.length))) {
          return true;
        }
      }
    }
  }
  return false;
}

/// Scores how strongly [body] names [bank] as the SENDING bank
/// (audit F-06). Structural signals beat passing mentions, and a
/// counterparty mention never beats a header/signature:
///
/// - 100: first line is the bank's name (header, e.g. Blu «بلو»)
/// -  95: last line is the bank's name (signature/footer)
/// -  90: «بانک X» / «X بانک» adjacency (or Latin "Bank X"/"X Bank")
/// -  80: the name alone on any line
/// -  50: a distinctive (non-common-noun) name mentioned as a word
///   while «بانک» appears somewhere, or a Latin brand keyword
/// -  10: any of the above but in a counterparty phrase
///   (مقصد/گیرنده/به حساب …) — the other side of a transfer
/// -   0: no usable evidence. In particular a bare common-noun
///   mention («دی ماه», «شهر تهران», «سرمایه‌گذاری») scores 0.
///
/// Returns the best score and the offset of the mention that
/// earned it (earliest wins ties between banks).
({int score, int offset}) _bankScore(String body, BankEntry bank) {
  var bestScore = 0;
  var bestOffset = body.length + 1;
  void offer(int score, int offset) {
    if (score > bestScore || (score == bestScore && offset < bestOffset)) {
      bestScore = score;
      bestOffset = offset;
    }
  }

  final lines = body.split('\n');
  var lineStart = 0;
  final nonEmpty = <({String text, int offset})>[];
  for (final line in lines) {
    if (line.trim().isNotEmpty) {
      nonEmpty.add((text: line.trim(), offset: lineStart));
    }
    lineStart += line.length + 1;
  }
  if (nonEmpty.isNotEmpty) {
    if (_isBankNameLine(nonEmpty.first.text, bank)) {
      offer(100, nonEmpty.first.offset);
    }
    if (nonEmpty.length > 1 && _isBankNameLine(nonEmpty.last.text, bank)) {
      offer(95, nonEmpty.last.offset);
    }
    for (final line in nonEmpty) {
      if (_isBankNameLine(line.text, bank)) {
        offer(80, line.offset);
      }
    }
  }

  final lower = body.toLowerCase();
  // Adjacency: «بانک X», «X بانک» (پست بانک), with space or ZWNJ,
  // and the Latin forms. The mention offset points at the name.
  // R-366 generalization: «بانک» may also glue straight onto the
  // name («بانکملت») or the name onto «بانک» («ملتبانک»), the same
  // no-separator shape Mellat uses for numbers. The glued prefix
  // form additionally requires a non-letter before «بانک» so a
  // longer word cannot fake adjacency.
  for (final name in {bank.persianName, ...bank.keywords}) {
    final isLatin = name.contains(RegExp(r'[a-z]'));
    final needle = isLatin ? name.toLowerCase() : name;
    final haystack = isLatin ? lower : body;
    for (final prefix in isLatin
        ? const ['bank ', 'bank-']
        : const ['بانک ', 'بانک‌', 'بانک']) {
      var start = 0;
      while (true) {
        final at = haystack.indexOf('$prefix$needle', start);
        if (at < 0) break;
        final nameAt = at + prefix.length;
        final afterAt = nameAt + needle.length;
        final afterOk = afterAt >= haystack.length ||
            (isLatin
                ? !RegExp(r'[a-z0-9]').hasMatch(haystack[afterAt])
                : !_isPersianLetter(haystack[afterAt]));
        final beforeOk =
            prefix != 'بانک' || at == 0 || !_isPersianLetter(haystack[at - 1]);
        if (afterOk && beforeOk) {
          offer(_isCounterpartyMention(body, at) ? 10 : 90, nameAt);
        }
        start = at + 1;
      }
    }
    for (final suffix in isLatin ? const [' bank'] : const [' بانک', 'بانک']) {
      var start = 0;
      while (true) {
        final at = haystack.indexOf('$needle$suffix', start);
        if (at < 0) break;
        final beforeOk = at == 0 ||
            (isLatin
                ? !RegExp(r'[a-z0-9]').hasMatch(haystack[at - 1])
                : !_isPersianLetter(haystack[at - 1]));
        final suffixAfterAt = at + needle.length + suffix.length;
        final suffixAfterOk = suffix != 'بانک' ||
            suffixAfterAt >= haystack.length ||
            !_isPersianLetter(haystack[suffixAfterAt]);
        if (beforeOk && suffixAfterOk) {
          offer(_isCounterpartyMention(body, at) ? 10 : 90, at);
        }
        start = at + 1;
      }
    }
  }

  // Bare mentions: only distinctive names and Latin brand keywords
  // count, and only when «بانک»/bank appears somewhere (the old
  // rule), so an ordinary sentence naming e.g. پاسارگاد as a place
  // in a non-bank text still needs the transaction keyword gate in
  // detectBank plus the word بانک.
  final mentionsBankWord = body.contains('بانک') || lower.contains('bank');
  if (mentionsBankWord) {
    for (final keyword in bank.keywords) {
      if (keyword.contains(RegExp(r'[a-z]'))) {
        for (final at in _latinWordOffsets(lower, keyword.toLowerCase())) {
          offer(_isCounterpartyMention(body, at) ? 10 : 50, at);
        }
      } else if (!_commonNounBanks.contains(bank.englishName)) {
        for (final at in _persianWordOffsets(body, keyword)) {
          offer(_isCounterpartyMention(body, at) ? 10 : 50, at);
        }
      }
    }
  }
  return (score: bestScore, offset: bestOffset);
}

/// The display name of a bank for a saved account, for the locale.
/// In Persian mode the name is the Persian bank name with the word
/// "bank" in front, for example "بانک تجارت" for a stored "Tejarat";
/// in English mode the stored English name is shown. The stored name
/// is never changed — this is display only, and it never affects SMS
/// bank detection or parsing (R-060, D-038). A name that matches no
/// registry entry (a hand-edited name, or a name already in Persian)
/// is shown unchanged.
String bankDisplayName(String storedName, String locale) {
  final trimmed = storedName.trim();
  if (trimmed.isEmpty) {
    return trimmed;
  }
  if (isFaLocale(locale)) {
    for (final bank in iranianBanks) {
      if (bank.englishName.toLowerCase() == trimmed.toLowerCase()) {
        return 'بانک ${bank.persianName}';
      }
      if (bank.persianName == trimmed) {
        return 'بانک $trimmed';
      }
    }
    return trimmed;
  }
  for (final bank in iranianBanks) {
    if (bank.persianName == trimmed) {
      return bank.englishName;
    }
  }
  return trimmed;
}

/// Detects the bank behind one SMS from the BODY alone (owner
/// rule: never the sender — SMS sender identity is
/// unauthenticated, so a misleading sender is ignored entirely).
/// [sender] is accepted only so existing call sites keep
/// compiling; it is never read.
///
/// Audit F-06: detection used to return the first bank in list
/// order whose name appeared as a word anywhere (provided «بانک»
/// appeared anywhere), so a counterparty mention («به بانک ملی» in
/// a Tejarat transfer) or a common noun («دی ماه» in a Refah
/// pension SMS) stole the message — and a clue-less message then
/// booked onto the wrong bank's single account. Now every bank is
/// scored by [_bankScore]: header/signature lines and «بانک X»
/// adjacency beat bare mentions, counterparty mentions score
/// lowest, common-noun bank names need a structural signal, and
/// Latin keywords match as whole words. The highest score wins;
/// ties go to the earliest mention. A transaction keyword
/// (مانده، موجودی، برداشت، واریز، مبلغ، تراکنش) is still required,
/// so OTP codes and ads never detect a bank from a name alone —
/// except that a header/signature still identifies the bank of an
/// OTP/ad message for candidate grouping, exactly as before: the
/// keyword gate below is what the samples rely on, and booking is
/// separately refused for OTP/ad bodies.
///
/// When no bank scores, the Mellat bare-format fallback
/// ([_isMellatBareFormat]) runs last: it can only add a Mellat
/// match, never override a body match found earlier.
BankEntry? detectBank(String sender, String body) {
  if (!transactionKeywords.any(body.contains)) {
    return null;
  }
  BankEntry? best;
  var bestScore = 0;
  var bestOffset = body.length + 1;
  for (final bank in iranianBanks) {
    final scored = _bankScore(body, bank);
    if (scored.score > bestScore ||
        (scored.score == bestScore &&
            scored.score > 0 &&
            scored.offset < bestOffset)) {
      best = bank;
      bestScore = scored.score;
      bestOffset = scored.offset;
    }
  }
  if (best != null) {
    return best;
  }
  if (_isMellatBareFormat(body)) {
    return iranianBanks.firstWhere((bank) => bank.englishName == 'Mellat');
  }
  return null;
}

/// True when the body has Mellat's old format, which names no bank
/// anywhere: a bare "حساب `<digits>`" first line, a bare
/// "برداشت|واریز `<number>`" line (no sign, no unit word, no colon —
/// Refah signs its amounts, Tejarat/Sepah use colons and bank
/// headers), and a bare "مانده `<number>`" line, with no word "بانک"
/// anywhere in the message. SMS-PACK (2026-12-09): two messages for
/// account …3014 and the Mellat message sent in chat (account …2223)
/// all have this shape, and with the sender hidden there is no other
/// way to recognise them — Locket (R-062) relied on the sender
/// short code 300033 for these, which the owner rule forbids.
/// Only Mellat is known to send this shape,
/// and the fallback runs only after every other rule has failed, so
/// it cannot steal a message that names another bank.
///
/// Audit F-29: the shape was ASCII-digit-only, so the same format
/// with Persian digits was invisible. Digits are normalised first,
/// and an optional colon after the label is accepted; the shape
/// (three bare lines, no «بانک») is unchanged.
///
/// R-366 (owner 2026-12-15): the REAL Mellat message puts NO space
/// between the label and the number — the account, withdrawal
/// and balance lines each glue the digits straight onto the
/// Persian label. The
/// fallback required whitespace, so it never matched a real
/// message — sender-based detection masked that until the sender
/// branch was removed, after which Mellat SMS detected no bank
/// and were ignored entirely while other banks kept applying.
/// The separator is therefore optional: nothing, a colon, spaces
/// or a ZWNJ between label and digits all count.
bool _isMellatBareFormat(String body) {
  if (body.contains('بانک')) {
    return false;
  }
  final lines = toLatinDigits(body)
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  if (lines.length < 3) {
    return false;
  }
  final hasAccountLine =
      RegExp(r'^حساب[:：]?[\s\u200C]*\d{7,13}$').hasMatch(lines[0]);
  final hasAmountLine = RegExp(
    r'^(برداشت|واریز)[:：]?[\s\u200C]*[0-9][0-9,٬، ]*$',
  ).hasMatch(lines[1]);
  final hasBalanceLine = lines.any(
    (line) => RegExp(r'^مانده[:：]?[\s\u200C]*[0-9][0-9,٬، ]*$').hasMatch(line),
  );
  return hasAccountLine && hasAmountLine && hasBalanceLine;
}

/// One inbox sender that looks like a bank and needs the owner's
/// confirmation before the app monitors it (R-014).
class DetectedSender {
  DetectedSender({
    required this.sender,
    required this.bankName,
    required this.sampleBody,
    required this.sampleDateMillis,
    required this.messageCount,
  });

  final String sender;
  final String bankName;
  final String sampleBody;
  final int sampleDateMillis;
  final int messageCount;
}

/// Groups inbox messages by the bank detected from their BODIES
/// and builds the candidate senders: banks whose messages detect
/// a bank. Audit F-05: grouping used to key on the sender string,
/// so the same bank arriving under two sender forms (short code
/// vs +98 form, a gateway change) produced two candidates for one
/// bank. The sender is now only recorded (from the newest
/// message) for the monitored-senders list; identity is the bank
/// from the body. OTP/ad-only groups are never candidates. The
/// newest message of each bank is the sample, and candidates are
/// sorted newest first.
List<DetectedSender> buildCandidates(List<SmsRecord> messages) {
  final byBank = <String, List<SmsRecord>>{};
  for (final message in messages) {
    final bank = detectBank('', message.body);
    if (bank == null) {
      continue;
    }
    byBank.putIfAbsent(bank.englishName, () => []).add(message);
  }
  final candidates = <DetectedSender>[];
  for (final entry in byBank.entries) {
    final group = List<SmsRecord>.of(entry.value)
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    if (group.every((m) => isOtpOrAd(m.body))) {
      continue;
    }
    candidates.add(
      DetectedSender(
        sender: group.first.sender,
        bankName: entry.key,
        sampleBody: group.first.body,
        sampleDateMillis: group.first.dateMillis,
        messageCount: group.length,
      ),
    );
  }
  candidates.sort((a, b) => b.sampleDateMillis.compareTo(a.sampleDateMillis));
  return candidates;
}
