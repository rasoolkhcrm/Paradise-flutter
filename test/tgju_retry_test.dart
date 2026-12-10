// TGJU fetch retry tests (R-271).
//
// A single slow or dropped request used to mean "no rates at
// all" on the owner's phone. The fetch now retries up to 3
// attempts with 1 s then 2 s backoff, through TgjuPriceRefresher
// — the backoff timers are owned by the page and cancelled in
// dispose, so no timer can outlive the page. The fake fetcher
// and fake clock below prove the retry behaviour without any
// network.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/phase5/tgju_prices.dart';

TgjuPrices _prices() {
  return TgjuPrices(
    quotes: {
      dollarRateKey: TgjuQuote(rateKey: dollarRateKey, priceRial: 2910000),
      goldRateKey: TgjuQuote(rateKey: goldRateKey, priceRial: 263392000),
    },
    fetchedAtMillis: 1796000000000,
  );
}

void main() {
  group('TgjuPriceRefresher retry', () {
    test('succeeds on the first attempt without waiting', () async {
      var calls = 0;
      final waits = <Duration>[];
      final refresher = TgjuPriceRefresher();
      final result = await refresher.fetch(
        fetchOnce: () async {
          calls++;
          return _prices();
        },
        delay: (d) async => waits.add(d),
      );
      expect(result, isNotNull);
      expect(result!.priceRialFor(dollarRateKey), 2910000);
      expect(calls, 1);
      expect(waits, isEmpty);
    });

    test('retries after transient failures and then succeeds', () async {
      var calls = 0;
      final waits = <Duration>[];
      final refresher = TgjuPriceRefresher();
      final result = await refresher.fetch(
        fetchOnce: () async {
          calls++;
          return calls < 3 ? null : _prices();
        },
        delay: (d) async => waits.add(d),
      );
      expect(result, isNotNull);
      expect(calls, 3);
      // Backoff doubles: 1 s after the first failure, 2 s after
      // the second.
      expect(waits, [const Duration(seconds: 1), const Duration(seconds: 2)]);
    });

    test('returns null after every attempt fails', () async {
      var calls = 0;
      final waits = <Duration>[];
      final refresher = TgjuPriceRefresher();
      final result = await refresher.fetch(
        fetchOnce: () async {
          calls++;
          return null;
        },
        delay: (d) async => waits.add(d),
      );
      expect(result, isNull);
      expect(calls, 3);
      expect(waits, [const Duration(seconds: 1), const Duration(seconds: 2)]);
    });

    test('maxAttempts: 1 means a single attempt, no retry', () async {
      var calls = 0;
      final refresher = TgjuPriceRefresher();
      final result = await refresher.fetch(
        maxAttempts: 1,
        fetchOnce: () async {
          calls++;
          return null;
        },
        delay: (_) async {},
      );
      expect(result, isNull);
      expect(calls, 1);
    });

    test('cancel ends a waiting fetch at once with null', () async {
      // The real backoff delay is a Timer: without cancel this
      // fetch would wait 1 s then 2 s in real time. Cancel ends
      // the wait immediately.
      final refresher = TgjuPriceRefresher();
      final future = refresher.fetch(fetchOnce: () async => null);
      refresher.cancel();
      expect(await future, isNull);
    });

    test('a fetch started after cancel returns null at once', () async {
      final refresher = TgjuPriceRefresher();
      refresher.cancel();
      expect(await refresher.fetch(fetchOnce: () async => _prices()), isNull);
    });
  });

  testWidgets('a page-owned refresher leaves no pending timer on dispose',
      (tester) async {
    // Regression: the first retry used a bare Future.delayed
    // backoff, and every widget test that pumped a page which
    // fetches prices failed at teardown with "A Timer is still
    // pending even after the widget tree was disposed" — and a
    // wall-clock timer instead kept the refresh spinner animating
    // while pumpAndSettle burned its fake-time budget. The
    // cancellable timer has neither problem: dispose cancels it,
    // so this test must complete cleanly even though the fetch
    // (which fails fast in the test binding) is still retrying
    // when the page goes away.
    await tester.pumpWidget(
      const MaterialApp(home: _RefresherOwnerPage()),
    );
    await tester.pump();
    // Disposing the page cancels the refresher.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
  });
}

/// A page that owns a refresher exactly like the dashboard and
/// the assets page do: it starts a fetch in initState and
/// cancels in dispose.
class _RefresherOwnerPage extends StatefulWidget {
  const _RefresherOwnerPage();

  @override
  State<_RefresherOwnerPage> createState() => _RefresherOwnerPageState();
}

class _RefresherOwnerPageState extends State<_RefresherOwnerPage> {
  final _refresher = TgjuPriceRefresher();

  @override
  void initState() {
    super.initState();
    unawaited(_refresher.fetch());
  }

  @override
  void dispose() {
    _refresher.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: SizedBox.shrink());
  }
}
