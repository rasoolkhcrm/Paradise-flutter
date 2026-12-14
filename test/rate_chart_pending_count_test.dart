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
      final points = parseTgjuDailyHistory({
        'data': [
          [
            '2,850,000',
            '2,840,000',
            '2,860,000',
            '2,852,000',
            '<span class="low">3,000</span>',
            '<span class="low">0.1%</span>',
            '1405/09/23',
            '2026-12-14',
          ],
          [
            '2,880,000',
            '2,870,000',
            '2,890,000',
            '2,885,000',
            '-',
            '-',
            '1405/09/22',
            '2026-12-13',
          ],
          ['bad', 'row'],
        ],
      });
      expect(points.length, 2);
      expect(points.first.priceRial, 2852000);
      expect(points.first.millis, _day(2026, 12, 14, 0));
      expect(points.last.priceRial, 2885000);
    });

    test('fetch merges dollar and gold into one entry per day', () async {
      Map<String, dynamic> feed(String close) => {
            'data': [
              ['0', '0', '0', close, '-', '-', '1405/09/23', '2026-12-14'],
              ['0', '0', '0', close, '-', '-', '1405/09/22', '2026-12-13'],
            ],
          };
      final daily = await fetchTgjuDailyHistory(
        fetchFeed: (key) async =>
            feed(key == dollarRateKey ? '2,852,000' : '25,000,000'),
      );
      expect(daily.length, 2);
      expect(daily.first.priceRialFor(dollarRateKey), 2852000);
      expect(daily.first.priceRialFor(goldRateKey), 25000000);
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
              child: ParadiseRateCard(prices: null, history: history),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('بیشترین · ۳۰ روز'), findsOneWidget);
      expect(find.text('کمترین · ۳۰ روز'), findsOneWidget);
      expect(find.text('میانگین · ۳۰ روز'), findsOneWidget);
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
