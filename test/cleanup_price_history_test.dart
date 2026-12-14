// Photo cleanup + price history tests (old R-013, R-014, R-005).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/storage/photo_cleanup.dart';

TgjuPrices _prices(int atMillis, int dollarRial) {
  return TgjuPrices(
    quotes: {
      'price_dollar_rl': TgjuQuote(
        rateKey: 'price_dollar_rl',
        priceRial: dollarRial,
        quotedAt: '',
      ),
    },
    fetchedAtMillis: atMillis,
  );
}

void main() {
  group('findOrphanPhotoPaths', () {
    test('a referenced photo is never an orphan', () {
      expect(
        findOrphanPhotoPaths(
          referencedPaths: ['/data/paradise_photos/123_0.jpg'],
          diskPaths: ['/data/paradise_photos/123_0.jpg'],
        ),
        isEmpty,
      );
    });

    test('an unreferenced photo is an orphan', () {
      expect(
        findOrphanPhotoPaths(
          referencedPaths: ['/data/paradise_photos/123_0.jpg'],
          diskPaths: [
            '/data/paradise_photos/123_0.jpg',
            '/data/paradise_photos/999_0.jpg',
          ],
        ),
        ['/data/paradise_photos/999_0.jpg'],
      );
    });

    test('matching is by file name, not full path', () {
      expect(
        findOrphanPhotoPaths(
          referencedPaths: ['C:\\old\\paradise_photos\\123_0.jpg'],
          diskPaths: ['/data/paradise_photos/123_0.jpg'],
        ),
        isEmpty,
      );
    });

    test('empty references orphan everything on disk', () {
      expect(
        findOrphanPhotoPaths(
          referencedPaths: [],
          diskPaths: ['/data/paradise_photos/a.jpg'],
        ),
        ['/data/paradise_photos/a.jpg'],
      );
    });
  });

  group('price history', () {
    test('records one entry per day, newest-first, capped at 90 days',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      const day = Duration(days: 1);
      final base = DateTime(2026, 12, 14, 12).millisecondsSinceEpoch;
      for (var i = 94; i >= 0; i--) {
        await recordPriceHistory(
          _prices(base - day.inMilliseconds * i, 1000000 + (94 - i)),
        );
      }
      final history = await loadPriceHistory(prefs: prefs);
      expect(history.length, tgjuHistoryMaxEntries);
      expect(history.first.fetchedAtMillis, base);
      expect(history.first.priceRialFor('price_dollar_rl'), 1000094);
      expect(
        history.last.fetchedAtMillis,
        base - day.inMilliseconds * 89,
      );
    });

    test('empty storage loads an empty history', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(await loadPriceHistory(prefs: prefs), isEmpty);
    });

    test('corrupt stored JSON loads an empty history', () async {
      SharedPreferences.setMockInitialValues({
        tgjuHistoryKey: 'not json',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(await loadPriceHistory(prefs: prefs), isEmpty);
    });
  });
}
