// Live TGJU market prices for personal assets (old R-036, R-067).
//
// The app fetches the TGJU JSON feed (https://call1.tgju.org/ajax.json,
// the same feed tgju.org itself loads) best-effort: an 8-second
// timeout, any failure returns null, and the caller falls back to
// the stored purchase price — the app must still work offline.
// Prices are stored verbatim from the provider with source and
// retrieval time, never recomputed or substituted (old R-006).
// TGJU quotes Iranian prices in Rial; the feed's `p` field carries
// commas and Persian digits are normalised before parsing.
//
// Pure Dart except for dart:io HttpClient, so the parsing is
// unit-tested with `dart test` (see test/phase5_models_test.dart).
library;

import 'dart:convert';
import 'dart:io';

/// TGJU feed URL (undocumented public feed; if TGJU changes it, the
/// fetch fails loudly and the app falls back to purchase prices).
const String tgjuFeedUrl = 'https://call1.tgju.org/ajax.json';

/// The source label shown beside a live price (old R-036, R-073).
const String tgjuSourceLabel = 'TGJU';

/// One live quote: unit price in Rial, verbatim from TGJU, with the
/// time TGJU itself reports for the quote.
class TgjuQuote {
  TgjuQuote({required this.rateKey, required this.priceRial, this.quotedAt = ''});

  final String rateKey;
  final int priceRial;
  final String quotedAt;
}

/// All live quotes from one fetch, with when they were retrieved.
class TgjuPrices {
  TgjuPrices({required this.quotes, required this.fetchedAtMillis});

  final Map<String, TgjuQuote> quotes;
  final int fetchedAtMillis;

  int? priceRialFor(String rateKey) => quotes[rateKey]?.priceRial;
}

/// Parses a TGJU price string: commas, spaces and Persian/Arabic
/// digits are normalised; a decimal price (ounce, silver) is kept
/// whole by rounding. Returns null when the text is not a number.
int? parseTgjuPrice(String? text) {
  if (text == null) return null;
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  var cleaned = text.trim();
  for (var i = 0; i < 10; i++) {
    cleaned = cleaned.replaceAll(fa[i], '$i').replaceAll(ar[i], '$i');
  }
  cleaned = cleaned.replaceAll(RegExp(r'[,\s٬]'), '');
  if (cleaned.isEmpty) return null;
  final value = double.tryParse(cleaned);
  if (value == null) return null;
  return value.round();
}

/// Parses the decoded TGJU feed JSON (`{'current': {key: {p, ts}}}`)
/// into quotes for the [wanted] rate keys only. Unknown keys are
/// ignored; a key with an unparsable price is skipped, never
/// defaulted to zero.
Map<String, TgjuQuote> parseTgjuFeed(
  Map<String, dynamic> feed,
  Iterable<String> wanted,
) {
  final result = <String, TgjuQuote>{};
  final current = feed['current'];
  if (current is! Map) return result;
  for (final key in wanted) {
    final entry = current[key];
    if (entry is! Map) continue;
    final price = parseTgjuPrice(entry['p']?.toString());
    if (price == null) continue;
    result[key] = TgjuQuote(
      rateKey: key,
      priceRial: price,
      quotedAt: entry['ts']?.toString() ?? '',
    );
  }
  return result;
}

/// Fetches live TGJU prices best-effort. Returns null on any failure
/// (no network, timeout, bad JSON): the caller must fall back to
/// purchase prices. Never throws.
Future<TgjuPrices?> fetchTgjuPrices({Iterable<String>? rateKeys}) async {
  final wanted = rateKeys ??
      const [
        'price_dollar_rl',
        'geram18',
        'sekee',
        'sekeb',
        'nim',
        'rob',
      ];
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client
        .getUrl(Uri.parse(tgjuFeedUrl))
        .timeout(const Duration(seconds: 8));
    request.headers.set('User-Agent', 'Paradise-Flutter/1.0');
    final response = await request.close().timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return null;
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 8));
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return null;
    final quotes = parseTgjuFeed(decoded, wanted);
    if (quotes.isEmpty) return null;
    return TgjuPrices(
      quotes: quotes,
      fetchedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}
