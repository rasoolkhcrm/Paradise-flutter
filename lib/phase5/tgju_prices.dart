// Live TGJU market prices for personal assets (old R-036, R-067).
//
// The app fetches the TGJU JSON feed (https://call1.tgju.org/ajax.json,
// the same feed tgju.org itself loads) best-effort. A single
// attempt used to be all there was: one slow or dropped request
// and the dashboard showed nothing, forever, because the price
// history only fills after a success — that is why v1.3.1 showed
// "نرخ روز در دسترس نیست" on the owner's phone even though the
// feed itself is alive (verified 2026-12-11 from this VM: HTTP
// 200, ~167 KB in ~1.8 s, all wanted keys present with a fresh
// 2026-12-10 quote). The fetch now retries through
// [TgjuPriceRefresher] (R-271): up to 3 attempts with 1 s then
// 2 s backoff, 8 seconds per attempt, so a transient failure on
// a slow mobile/VPN link no longer means "no rates at all". Any
// failure still returns null and the caller falls back to the
// stored history — the app must still work offline. Prices are
// stored verbatim from the provider with source and retrieval
// time, never recomputed or substituted (old R-006). TGJU quotes
// Iranian prices in Rial; the feed's `p` field carries commas
// and Persian digits are normalised before parsing.
//
// Pure Dart except for dart:io HttpClient, so the parsing is
// unit-tested with `dart test` (see test/phase5_models_test.dart).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// TGJU feed URL (undocumented public feed; if TGJU changes it, the
/// fetch fails loudly and the app falls back to purchase prices).
const String tgjuFeedUrl = 'https://call1.tgju.org/ajax.json';

/// The source label shown beside a live price (old R-036, R-073).
const String tgjuSourceLabel = 'بازار آزاد';

/// TGJU rate key for the US dollar (rial).
const String dollarRateKey = 'price_dollar_rl';

/// TGJU rate key for one gram of 18-karat gold (rial).
const String goldRateKey = 'geram18';

/// One live quote: unit price in Rial, verbatim from TGJU, with the
/// time TGJU itself reports for the quote.
class TgjuQuote {
  TgjuQuote(
      {required this.rateKey, required this.priceRial, this.quotedAt = ''});

  final String rateKey;
  final int priceRial;
  final String quotedAt;
}

/// All live quotes from one fetch, with when they were retrieved.
class TgjuPrices {
  TgjuPrices({required this.quotes, required this.fetchedAtMillis});

  final Map<String, TgjuQuote> quotes;
  final int fetchedAtMillis;

  int? priceRialFor(String rateKey) {
    final price = quotes[rateKey]?.priceRial;
    // F-34: a zero/negative quote is no quote — it used to
    // zero asset values and chart points.
    return (price == null || price <= 0) ? null : price;
  }
}

/// How old a quote may be and still read «زنده» (F-34).
const Duration liveQuoteWindow = Duration(minutes: 60);

/// The moment a quote was actually quoted, parsed from the
/// feed's `ts` when possible (F-34: quotedAt was carried but
/// never used, so «زنده» meant only "a quote exists").
/// TGJU timestamps arrive as `yyyy-MM-dd HH:mm:ss` (Tehran
/// wall time, read as local) or ISO; anything else falls
/// back to the fetch time.
DateTime quoteMoment(TgjuQuote quote, int fetchedAtMillis) {
  final raw = quote.quotedAt.trim();
  if (raw.isNotEmpty) {
    final parsed = DateTime.tryParse(raw.replaceFirst(' ', 'T'));
    if (parsed != null) return parsed;
  }
  return DateTime.fromMillisecondsSinceEpoch(fetchedAtMillis);
}

/// True when [prices] carries a quote for [rateKey] quoted
/// within [liveQuoteWindow] of [nowMillis] (F-34).
bool isLiveQuote(TgjuPrices? prices, String rateKey, int nowMillis) {
  final quote = prices?.quotes[rateKey];
  if (prices == null || quote == null || quote.priceRial <= 0) {
    return false;
  }
  final age = nowMillis -
      quoteMoment(quote, prices.fetchedAtMillis).millisecondsSinceEpoch;
  return age >= -liveQuoteWindow.inMilliseconds &&
      age <= liveQuoteWindow.inMilliseconds;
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
    // F-34: zero/negative prices are rejected, never stored.
    if (price == null || price <= 0) continue;
    result[key] = TgjuQuote(
      rateKey: key,
      priceRial: price,
      quotedAt: entry['ts']?.toString() ?? '',
    );
  }
  return result;
}

/// Fetches live TGJU prices best-effort: ONE attempt. Returns
/// null on any failure (no network, timeout, bad JSON): the
/// caller must fall back to the stored price history. Never
/// throws. Pages that want retries use [TgjuPriceRefresher],
/// which owns the backoff timers and cancels them when the page
/// goes away.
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

/// TGJU daily-history endpoint for one indicator (R-354): the
/// same summary table tgju.org itself loads. Rows are
/// `[open, low, high, close, change, changePercent, date, date]`
/// with comma-grouped Rial strings. The two date columns are
/// not consistent across indicators (verified live 2026-12-14):
/// dollar rows carry the Gregorian day in both columns
/// (`2026/12/13`, `2026-12-13`), while 18-karat gold rows carry
/// the Gregorian day first and the Jalali day last
/// (`2026/12/13`, `1405/09/22`). Reading only the last column
/// therefore parsed gold's Jalali year as Gregorian year 1405,
/// and the trailing-window filter discarded every gold close.
String tgjuDailyHistoryUrl(String rateKey) =>
    'https://api.tgju.org/v1/market/indicator/summary-table-data/'
    '$rateKey?lang=fa&order_dir=desc&start=0&length=60';

/// Parses a `yyyy/MM/dd` or `yyyy-MM-dd` Gregorian day, or null
/// when the text is not one. Jalali years (13xx/14xx) are
/// rejected instead of being read as ancient Gregorian years,
/// and impossible days (2026-02-31) are rejected instead of
/// rolling into the next month.
DateTime? _parseGregorianDay(Object? value) {
  final match = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$')
      .firstMatch(value?.toString().trim() ?? '');
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  if (year < 1900 || year > 2100) return null;
  final parsed = DateTime(year, month, day);
  if (parsed.year != year || parsed.month != month || parsed.day != day) {
    return null;
  }
  return parsed;
}

/// Parses one indicator's daily-history feed into day points
/// (close price in Rial), newest first. The Gregorian day is
/// taken from whichever of the two date columns carries it
/// (see [tgjuDailyHistoryUrl]). Malformed rows are skipped,
/// never defaulted. Pure, so it is unit-tested.
List<({int millis, int priceRial})> parseTgjuDailyHistory(
  Map<String, dynamic> feed,
) {
  final data = feed['data'];
  if (data is! List) return [];
  final points = <({int millis, int priceRial})>[];
  for (final row in data) {
    if (row is! List || row.length < 8) continue;
    final close = parseTgjuPrice(row[3]?.toString());
    final day = _parseGregorianDay(row[7]) ?? _parseGregorianDay(row[6]);
    if (close == null || close <= 0 || day == null) continue;
    points.add((
      millis: day.millisecondsSinceEpoch,
      priceRial: close,
    ));
  }
  points.sort((a, b) => b.millis.compareTo(a.millis));
  return points;
}

/// Fetches the last [days] of daily closes for [rateKeys]
/// (dollar + gold by default) and merges them into one
/// [TgjuPrices] per calendar day, newest first (R-354). This
/// is what makes the rate chart a real 30-day trend on a fresh
/// install instead of only the days the app happened to fetch.
/// Best-effort: any failure returns an empty list and the
/// caller keeps the stored local history. Never throws.
Future<List<TgjuPrices>> fetchTgjuDailyHistory({
  Iterable<String>? rateKeys,
  int days = 45,
  Future<Map<String, dynamic>?> Function(String rateKey)? fetchFeed,
  int? nowMillis,
}) async {
  final wanted = rateKeys ?? const [dollarRateKey, goldRateKey];
  final byDay = <int, Map<String, TgjuQuote>>{};
  for (final key in wanted) {
    final feed = fetchFeed != null
        ? await fetchFeed(key)
        : await _fetchJson(tgjuDailyHistoryUrl(key));
    if (feed == null) continue;
    for (final point in parseTgjuDailyHistory(feed)) {
      byDay.putIfAbsent(point.millis, () => {})[key] = TgjuQuote(
        rateKey: key,
        priceRial: point.priceRial,
      );
    }
  }
  if (byDay.isEmpty) return [];
  final entries = [
    for (final day in byDay.entries)
      TgjuPrices(quotes: day.value, fetchedAtMillis: day.key),
  ]..sort((a, b) => b.fetchedAtMillis.compareTo(a.fetchedAtMillis));
  // F-34: the window anchors at TODAY, not at the latest
  // point — a stale feed must not present an old month as
  // the trailing window.
  final now = DateTime.fromMillisecondsSinceEpoch(
    nowMillis ?? DateTime.now().millisecondsSinceEpoch,
  );
  final cutoff = DateTime(now.year, now.month, now.day)
      .subtract(Duration(days: days - 1))
      .millisecondsSinceEpoch;
  return entries.where((e) => e.fetchedAtMillis >= cutoff).toList();
}

/// One best-effort JSON GET; null on any failure. Never throws.
Future<Map<String, dynamic>?> _fetchJson(String url) async {
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 8);
  try {
    final request =
        await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 8));
    request.headers.set('User-Agent', 'Paradise-Flutter/1.0');
    final response = await request.close().timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return null;
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 8));
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

/// Retrying TGJU fetch owned by a page (R-271).
///
/// One attempt is not enough on a slow mobile or VPN link, so
/// [fetch] retries up to [maxAttempts] times (default 3) with
/// 1 s then 2 s backoff between attempts, 8 seconds per attempt.
///
/// The backoff delay is a CANCELLABLE [Timer], not
/// Future.delayed — the rule from supabase_bootstrap: the owner
/// (a page's State) calls [cancel] from dispose, so no timer can
/// outlive the page. A bare delayed retry inside the fetch broke
/// the widget tests two ways: a Future.delayed backoff left a
/// pending timer at teardown ("A Timer is still pending even
/// after the widget tree was disposed"), and a real wall-clock
/// timer kept the refresh spinner animating while pumpAndSettle
/// burned its whole fake-time budget waiting for it. A
/// cancellable fake timer has neither problem: pumpAndSettle
/// drives it to completion, and dispose cancels it. [fetchOnce]
/// and [delay] are seams for tests: a fake fetcher can fail
/// transiently and a fake clock can skip the waits.
class TgjuPriceRefresher {
  /// In-flight backoff waits, each a timer plus the completer
  /// it resolves. Tracked so [cancel] ends them all.
  final _pendingWaits = <({Timer timer, Completer<void> done})>[];

  /// True once [cancel] ran: no further attempt starts and any
  /// waiting fetch returns null.
  var _cancelled = false;

  /// Fetches live TGJU prices with retry. Returns null when
  /// every attempt fails or [cancel] ran. Never throws.
  Future<TgjuPrices?> fetch({
    Iterable<String>? rateKeys,
    int maxAttempts = 3,
    Future<TgjuPrices?> Function()? fetchOnce,
    Future<void> Function(Duration duration)? delay,
  }) async {
    final attempts = maxAttempts < 1 ? 1 : maxAttempts;
    final attempt = fetchOnce ?? (() => fetchTgjuPrices(rateKeys: rateKeys));
    final sleep = delay ?? _wait;
    for (var i = 0; i < attempts; i++) {
      if (_cancelled) {
        return null;
      }
      final result = await attempt();
      if (result != null || _cancelled) {
        return result;
      }
      if (i < attempts - 1) {
        // Backoff doubles: 1 s, then 2 s, then 4 s, ...
        await sleep(Duration(seconds: 1 << i));
        if (_cancelled) {
          return null;
        }
      }
    }
    return null;
  }

  /// One cancellable backoff wait. Completes when the timer
  /// fires, or at once when [cancel] runs.
  Future<void> _wait(Duration duration) {
    if (_cancelled) {
      return Future.value();
    }
    final done = Completer<void>();
    final timer = Timer(duration, () {
      if (!done.isCompleted) {
        done.complete();
      }
    });
    final wait = (timer: timer, done: done);
    _pendingWaits.add(wait);
    return done.future.whenComplete(() => _pendingWaits.remove(wait));
  }

  /// Cancels every in-flight backoff wait and stops any further
  /// attempt. Call from the owning page's dispose. Idempotent:
  /// a fetch started after [cancel] returns null at once.
  void cancel() {
    _cancelled = true;
    for (final wait in _pendingWaits.toList()) {
      wait.timer.cancel();
      if (!wait.done.isCompleted) {
        wait.done.complete();
      }
    }
    _pendingWaits.clear();
  }
}
