// Price history (old R-005): valuations are append-only.
//
// Every successful TGJU fetch is appended to a capped history
// list in SharedPreferences (newest first, at most 30 entries).
// Nothing is ever edited or removed by the app — a later fetch
// only adds a newer entry. The Assets page shows the last few
// entries under the live prices, so the owner can see how a price
// moved. A failed fetch records nothing.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/phase5/tgju_prices.dart';

/// SharedPreferences key holding the history as one JSON string.
const String tgjuHistoryKey = 'tgju_price_history_v1';

/// Maximum entries kept; older entries are dropped when a new one
/// is recorded.
const int tgjuHistoryMaxEntries = 30;

/// Appends one successful fetch to the history (newest first).
/// Never throws: a storage failure must not break the price
/// refresh that just succeeded.
Future<void> recordPriceHistory(TgjuPrices prices) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final history = await loadPriceHistory(prefs: prefs);
    history.insert(0, prices);
    final trimmed = history.take(tgjuHistoryMaxEntries).toList();
    await prefs.setString(
        tgjuHistoryKey,
        jsonEncode(
          trimmed.map(_priceEntryToJson).toList(),
        ));
  } catch (_) {
    // History is a record, never a gate.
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
    return entries;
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
    if (price == null) continue;
    quotes[entry.key.toString()] = TgjuQuote(
      rateKey: entry.key.toString(),
      priceRial: price,
      quotedAt: '',
    );
  }
  if (quotes.isEmpty) return null;
  return TgjuPrices(quotes: quotes, fetchedAtMillis: fetchedAt);
}
