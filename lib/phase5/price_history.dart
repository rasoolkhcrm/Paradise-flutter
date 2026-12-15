// Price history (old R-005, R-354): one entry per calendar day.
//
// The history lives in SharedPreferences, newest first, one
// entry per calendar day, kept for 90 days. It used to append
// every successful fetch and cap the list at 30 ENTRIES: a few
// days of opening the app filled the cap with same-day fetches
// and evicted every older day, so the rate chart collapsed to
// a straight two-point line (owner report 2026-12-14). Now a
// fetch replaces its own day's entry, and the TGJU daily
// history (fetchTgjuDailyHistory) merges real past closes in,
// so the chart is a true trailing-30-day trend even on a fresh
// install. A failed fetch records nothing.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/phase5/tgju_prices.dart';

/// SharedPreferences key holding the history as one JSON string.
const String tgjuHistoryKey = 'tgju_price_history_v1';

/// Maximum daily entries kept (90 days); older days are dropped
/// when a new one is recorded.
const int tgjuHistoryMaxEntries = 90;

int _dayOf(int millis) {
  final at = DateTime.fromMillisecondsSinceEpoch(millis);
  return DateTime(at.year, at.month, at.day).millisecondsSinceEpoch;
}

/// One entry per calendar day, newest first: within a day the
/// newest fetch wins. Pure, so it is unit-tested.
List<TgjuPrices> dedupePriceHistoryByDay(List<TgjuPrices> entries) {
  final byDay = <int, TgjuPrices>{};
  for (final entry in entries) {
    final day = _dayOf(entry.fetchedAtMillis);
    final existing = byDay[day];
    if (existing == null || entry.fetchedAtMillis >= existing.fetchedAtMillis) {
      byDay[day] = entry;
    }
  }
  final days = byDay.values.toList()
    ..sort((a, b) => b.fetchedAtMillis.compareTo(a.fetchedAtMillis));
  return days.take(tgjuHistoryMaxEntries).toList();
}

/// Merges fetched daily closes into [history] (R-354), quote by
/// quote: for a past day the TGJU close wins for each instrument
/// it carries (the day's real final price, better than an
/// intraday fetch), today keeps the live/local fetch, and an
/// instrument missing from the fetched daily history keeps its
/// stored quote instead of being erased when only the other
/// instrument's endpoint answered. Pure.
List<TgjuPrices> mergeDailyPriceHistory(
  List<TgjuPrices> history,
  List<TgjuPrices> daily, {
  int? nowMillis,
}) {
  final today = _dayOf(nowMillis ?? DateTime.now().millisecondsSinceEpoch);
  final quotesByDay = <int, Map<String, TgjuQuote>>{};
  final fetchedAtByDay = <int, int>{};

  void rememberTimestamp(int day, int fetchedAtMillis) {
    final existing = fetchedAtByDay[day];
    if (existing == null || fetchedAtMillis > existing) {
      fetchedAtByDay[day] = fetchedAtMillis;
    }
  }

  for (final entry in dedupePriceHistoryByDay(history)) {
    final day = _dayOf(entry.fetchedAtMillis);
    quotesByDay[day] = {...entry.quotes};
    rememberTimestamp(day, entry.fetchedAtMillis);
  }
  for (final entry in daily) {
    final day = _dayOf(entry.fetchedAtMillis);
    final quotes = quotesByDay.putIfAbsent(day, () => {});
    for (final quote in entry.quotes.entries) {
      if (day < today || !quotes.containsKey(quote.key)) {
        quotes[quote.key] = quote.value;
      }
    }
    rememberTimestamp(day, entry.fetchedAtMillis);
  }
  return dedupePriceHistoryByDay([
    for (final day in quotesByDay.entries)
      TgjuPrices(
        quotes: day.value,
        fetchedAtMillis: fetchedAtByDay[day.key] ?? day.key,
      ),
  ]);
}

Future<void> _savePriceHistory(
  SharedPreferences prefs,
  List<TgjuPrices> history,
) {
  return prefs.setString(
    tgjuHistoryKey,
    jsonEncode(history.map(_priceEntryToJson).toList()),
  );
}

/// Records one successful fetch: it becomes its calendar day's
/// entry, replacing any earlier fetch of the same day instead
/// of pushing older days out (R-354). Never throws: a storage
/// failure must not break the price refresh that just succeeded.
Future<void> recordPriceHistory(TgjuPrices prices) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final history = await loadPriceHistory(prefs: prefs);
    await _savePriceHistory(
      prefs,
      dedupePriceHistoryByDay([prices, ...history]),
    );
  } catch (_) {
    // History is a record, never a gate.
  }
}

/// Merges TGJU daily closes into the stored history and returns
/// the merged list (newest first). Never throws; on a storage
/// failure the merged list is still returned for display.
Future<List<TgjuPrices>> mergeAndSaveDailyPriceHistory(
  List<TgjuPrices> daily,
) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final history = await loadPriceHistory(prefs: prefs);
    final merged = mergeDailyPriceHistory(history, daily);
    await _savePriceHistory(prefs, merged);
    return merged;
  } catch (_) {
    return dedupePriceHistoryByDay(daily);
  }
}

/// Loads the history, newest first. Returns an empty list when
/// nothing is stored or the stored JSON is unreadable.
Future<List<TgjuPrices>> loadPriceHistory({
  SharedPreferences? prefs,
}) async {
  final store = prefs ?? await SharedPreferences.getInstance();
  final raw = store.getString(tgjuHistoryKey);
  if (raw == null || raw.isEmpty) {
    return [];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    final entries = <TgjuPrices>[];
    for (final item in decoded) {
      final entry = _priceEntryFromJson(item);
      if (entry != null) entries.add(entry);
    }
    // Histories stored before R-354 hold many same-day fetches;
    // collapse them on read so the chart sees real days.
    return dedupePriceHistoryByDay(entries);
  } catch (_) {
    return [];
  }
}

Map<String, dynamic> _priceEntryToJson(TgjuPrices prices) {
  return {
    'fetchedAtMillis': prices.fetchedAtMillis,
    'quotes': {
      for (final entry in prices.quotes.entries)
        entry.key: entry.value.priceRial,
    },
  };
}

TgjuPrices? _priceEntryFromJson(Object? json) {
  if (json is! Map) return null;
  final fetchedAt = (json['fetchedAtMillis'] as num?)?.toInt();
  final quotesJson = json['quotes'];
  if (fetchedAt == null || quotesJson is! Map) return null;
  final quotes = <String, TgjuQuote>{};
  for (final entry in quotesJson.entries) {
    final price = (entry.value as num?)?.toInt();
    if (price == null || price <= 0) continue;
    quotes[entry.key.toString()] = TgjuQuote(
      rateKey: entry.key.toString(),
      priceRial: price,
      quotedAt: '',
    );
  }
  if (quotes.isEmpty) return null;
  return TgjuPrices(quotes: quotes, fetchedAtMillis: fetchedAt);
}
