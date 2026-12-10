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
const String tgjuSourceLabel = 'TGJU';

/// TGJU rate key for the US dollar (rial).
const String dollarRateKey = 'price_dollar_rl';

/// TGJU rate key for one gram of 18-karat gold (rial).
const String goldRateKey = 'geram18';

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
    final attempt =
        fetchOnce ?? (() => fetchTgjuPrices(rateKeys: rateKeys));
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
