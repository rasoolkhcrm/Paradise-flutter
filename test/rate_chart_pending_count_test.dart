// R-354/R-355 regressions (owner report 2026-12-14).
//
// R-354: the dollar/gold chart was a straight two-point line
// because price history appended every fetch and capped at 30
// entries, evicting older days. History is now one entry per
// calendar day merged with TGJU daily closes, and the card
// shows the trailing 30 days.
//
// R-355: the dashboard banner said «۱ تراکنش در انتظار ثبت
// دلیل» while the review list was empty. Pending now has one
// definition (LedgerStore.needsReason) for banner, notification
// and review list.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_rate_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

TgjuPrices _at(int millis, int dollarRial, [int goldRial = 50000000]) {
  return TgjuPrices(
    quotes: {
      dollarRateKey: TgjuQuote(rateKey: dollarRateKey, priceRial: dollarRial),
      goldRateKey: TgjuQuote(rateKey: goldRateKey, priceRial: goldRial),
    },
    fetchedAtMillis: millis,
  );
}

int _day(int year, int month, int day, [int hour = 12]) =>
    DateTime(year, month, day, hour).millisecondsSinceEpoch;

void main() {
  group('R-354 rate history', () {
    test('daily-history feed parses close prices by day', () {
      // Captured dollar shape (live TGJU, 2026-12-14): both date
      // columns are Gregorian.
      final points = parseTgjuDailyHistory({
        'data': [
          [
            '2,881,300',
            '2,870,000',
            '2,930,000',
            '2,885,000',
            '<span class="high" dir="ltr">7500</span>',
            '<span class="high" dir="ltr">0.26%</span>',
            '2026/12/13',
            '2026-12-13',
          ],
          [
            '2,869,600',
            '2,850,000',
            '2,888,000',
            '2,877,500',
            '<span class="low" dir="ltr">32500</span>',
            '<span class="low" dir="ltr">1.13%</span>',
            '2026/12/12',
            '2026-12-12',
          ],
          ['bad', 'row'],
        ],
      });
      expect(points.length, 2);
      expect(points.first.priceRial, 2885000);
      expect(points.first.millis, _day(2026, 12, 13, 0));
      expect(points.last.priceRial, 2877500);
      expect(points.last.millis, _day(2026, 12, 12, 0));
    });

    test('gold daily history reads the Gregorian date column', () {
      // Captured geram18 shape (live TGJU, 2026-12-14): the first
      // date column is Gregorian, the last is Jalali. Reading the
      // last column as Gregorian put every gold close in year
      // 1405, so the 30-day window discarded all of them and the
      // gold tab showed only today (owner report on v1.9.11).
      final points = parseTgjuDailyHistory({
        'data': [
          [
            '256,016,000',
            '255,448,000',
            '259,206,000',
            '255,725,000',
            '<span class="low" dir="ltr">282000</span>',
            '<span class="low" dir="ltr">0.11%</span>',
            '2026/12/13',
            '1405/09/22',
          ],
          [
            '263,396,000',
            '255,081,000',
            '263,396,000',
            '256,007,000',
            '<span class="low" dir="ltr">7385000</span>',
            '<span class="low" dir="ltr">2.88%</span>',
            '2026/12/12',
            '1405/09/21',
          ],
        ],
      });
      expect(points.length, 2);
      expect(points.first.priceRial, 255725000);
      expect(points.first.millis, _day(2026, 12, 13, 0));
      expect(points.last.priceRial, 256007000);
      expect(points.last.millis, _day(2026, 12, 12, 0));
    });

    test('fetch merges dollar and gold into one entry per day', () async {
      // Each feed in its captured shape: dollar dates Gregorian in
      // both columns, gold Gregorian first and Jalali last.
      final feeds = <String, Map<String, dynamic>>{
        dollarRateKey: {
          'data': [
            [
              '2,881,300',
              '2,870,000',
              '2,930,000',
              '2,885,000',
              '-',
              '-',
              '2026/12/13',
              '2026-12-13',
            ],
            [
              '2,869,600',
              '2,850,000',
              '2,888,000',
              '2,877,500',
              '-',
              '-',
              '2026/12/12',
              '2026-12-12',
            ],
          ],
        },
        goldRateKey: {
          'data': [
            [
              '256,016,000',
              '255,448,000',
              '259,206,000',
              '255,725,000',
              '-',
              '-',
              '2026/12/13',
              '1405/09/22',
            ],
            [
              '263,396,000',
              '255,081,000',
              '263,396,000',
              '256,007,000',
              '-',
              '-',
              '2026/12/12',
              '1405/09/21',
            ],
          ],
        },
      };
      final daily = await fetchTgjuDailyHistory(
        fetchFeed: (key) async => feeds[key],
      );
      expect(daily.length, 2);
      expect(daily.first.fetchedAtMillis, _day(2026, 12, 13, 0));
      expect(daily.first.priceRialFor(dollarRateKey), 2885000);
      expect(daily.first.priceRialFor(goldRateKey), 255725000);
      expect(daily.last.priceRialFor(dollarRateKey), 2877500);
      expect(daily.last.priceRialFor(goldRateKey), 256007000);
    });

    test('same-day fetches collapse; older days survive', () {
      final entries = [
        for (var i = 0; i < 40; i++)
          _at(_day(2026, 12, 14, 8) + i * 60000, 2852000 + i),
        _at(_day(2026, 12, 13), 2885000),
        _at(_day(2026, 11, 20), 2700000),
      ];
      final deduped = dedupePriceHistoryByDay(entries);
      expect(deduped.length, 3);
      expect(deduped.first.priceRialFor(dollarRateKey), 2852000 + 39);
      expect(deduped.last.priceRialFor(dollarRateKey), 2700000);
    });

    test('merge: past day takes TGJU close, today keeps live fetch', () {
      final now = _day(2026, 12, 14, 21);
      final merged = mergeDailyPriceHistory(
        [_at(_day(2026, 12, 14, 21), 2852000), _at(_day(2026, 12, 13, 9), 1)],
        [_at(_day(2026, 12, 14, 0), 999), _at(_day(2026, 12, 13, 0), 2885000)],
        nowMillis: now,
      );
      expect(merged.length, 2);
      expect(merged.first.priceRialFor(dollarRateKey), 2852000);
      expect(merged.last.priceRialFor(dollarRateKey), 2885000);
    });

    test('partial daily history never erases the other instrument', () {
      final now = _day(2026, 12, 14, 21);
      TgjuPrices only(String key, int priceRial, int millis) => TgjuPrices(
            quotes: {
              key: TgjuQuote(rateKey: key, priceRial: priceRial),
            },
            fetchedAtMillis: millis,
          );
      final merged = mergeDailyPriceHistory(
        [
          _at(_day(2026, 12, 13, 9), 2885000, 255000000),
          _at(_day(2026, 12, 12, 9), 2877500, 254000000),
        ],
        [
          only(goldRateKey, 255725000, _day(2026, 12, 13, 0)),
          only(dollarRateKey, 2877000, _day(2026, 12, 12, 0)),
        ],
        nowMillis: now,
      );
      expect(merged.length, 2);
      // Gold close replaced, stored dollar kept.
      expect(merged.first.priceRialFor(dollarRateKey), 2885000);
      expect(merged.first.priceRialFor(goldRateKey), 255725000);
      // Dollar close replaced, stored gold kept.
      expect(merged.last.priceRialFor(dollarRateKey), 2877000);
      expect(merged.last.priceRialFor(goldRateKey), 254000000);
    });

    test('recorded same-day fetches never evict older days', () async {
      SharedPreferences.setMockInitialValues({});
      await recordPriceHistory(_at(_day(2026, 11, 20), 2700000));
      for (var i = 0; i < 40; i++) {
        await recordPriceHistory(
            _at(_day(2026, 12, 14, 8) + i * 60000, 2852000 + i));
      }
      final history = await loadPriceHistory();
      expect(history.length, 2);
      expect(history.last.priceRialFor(dollarRateKey), 2700000);
    });

    testWidgets('card stats cover the trailing 30 days', (tester) async {
      final base = _day(2026, 12, 14);
      final history = [
        for (var i = 34; i >= 0; i--)
          _at(base - Duration(days: i).inMilliseconds,
              2700000 + (34 - i) * 5000),
      ];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: ParadiseRateCard(
                prices: null,
                history: history,
                nowMillis: base,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('بیشترین · ۳۰ روز'), findsOneWidget);
      expect(find.text('کمترین · ۳۰ روز'), findsOneWidget);
      expect(find.text('میانگین · ۳۰ روز'), findsOneWidget);
    });

    testWidgets('gold card stats and change use the 30-day history',
        (tester) async {
      final base = _day(2026, 12, 14);
      final history = [
        for (var i = 0; i < 30; i++)
          _at(
            base - Duration(days: i).inMilliseconds,
            2852000,
            269000000 - i * 1000000,
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: ParadiseRateCard(
                prices: null,
                history: history,
                initialAsset: ParadiseRateAsset.gold,
                nowMillis: base,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('سابقهٔ کافی برای نمودار روند نیست.'), findsNothing);
      expect(
        find.text('برای تغییر روزانه، سابقهٔ کافی ثبت نشده است.'),
        findsNothing,
      );
      expect(find.text('بیشترین · ۳۰ روز'), findsOneWidget);
      expect(find.text('کمترین · ۳۰ روز'), findsOneWidget);
      expect(find.text('میانگین · ۳۰ روز'), findsOneWidget);
      expect(find.text('۲۶٬۹۰۰٬۰۰۰'), findsWidgets);
      expect(find.text('۲۴٬۰۰۰٬۰۰۰'), findsOneWidget);
      expect(find.text('۲۵٬۴۵۰٬۰۰۰'), findsOneWidget);
    });
  });

  group('R-355 pending-reason single source of truth', () {
    LedgerDocument doc(
      String id, {
      int smsDateMillis = 5000,
      String reason = '',
      String reasonKind = '',
      bool rejected = false,
      bool isOwnTransfer = false,
      String dealId = '',
      String dueId = '',
      String source = 'sms',
    }) {
      return LedgerDocument(
        id: id,
        accountId: 'acc',
        kind: 'transaction',
        amountRial: -1000000,
        smsDateMillis: smsDateMillis,
        description: 'پیامک بانکی',
        createdAtMillis: smsDateMillis,
        reason: reason,
        reasonKind: reasonKind,
        rejected: rejected,
        isOwnTransfer: isOwnTransfer,
        dealId: dealId,
        dueId: dueId,
        source: source,
      );
    }

    test('banner count excludes handled and historical entries', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
      final docs = [
        doc('genuine'),
        doc('reasoned', reason: 'خرید روزانه'),
        doc('kind-only', reasonKind: 'fee'),
        doc('rejected', rejected: true),
        doc('own', isOwnTransfer: true),
        doc('deal', dealId: 'deal-1'),
        doc('due', dueId: 'due-1'),
        doc('historical', smsDateMillis: 1000),
        doc('manual', source: 'manual'),
      ];
      await ledger.saveDocuments(docs);
      for (final d in docs) {
        await ledger.enqueuePendingReason(d.id);
      }
      // A duplicated stale id must not double-count either.
      await ledger.enqueuePendingReason('genuine');

      final pending = await ledger.pendingReasonDocuments();
      expect(pending.map((d) => d.id), ['genuine']);
    });

    test('reported state: all handled means zero pending', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
      final docs = [
        for (var i = 0; i < 5; i++) doc('done-$i', reason: 'دلیل $i'),
      ];
      await ledger.saveDocuments(docs);
      for (final d in docs) {
        await ledger.enqueuePendingReason(d.id);
      }
      expect(await ledger.pendingReasonDocuments(), isEmpty);
    });
  });
}
