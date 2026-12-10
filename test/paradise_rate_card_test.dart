// Daily-rate card widget tests (R-244, D-043).
//
// The card shows dollar and gold from TGJU with a sparkline from
// the REAL price history — never a faked trend — and the last
// known price, clearly marked offline, when there is no live
// fetch. Prices are shown in Toman (truncated, the money rule).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_rate_card.dart';

TgjuPrices _pricesAt(int atMillis, int dollarRial, int goldRial) {
  return TgjuPrices(
    quotes: {
      dollarRateKey: TgjuQuote(
        rateKey: dollarRateKey,
        priceRial: dollarRial,
      ),
      goldRateKey: TgjuQuote(rateKey: goldRateKey, priceRial: goldRial),
    },
    fetchedAtMillis: atMillis,
  );
}

Widget _wrap(Widget child) {
  return MaterialApp(
    locale: const Locale('fa'),
    theme: paradiseLightTheme(),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  testWidgets('live prices show dollar and gold in Toman', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          prices: _pricesAt(1796000000000, 10000000, 50000000),
          history: const [],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('نرخ روز'), findsOneWidget);
    expect(find.text('دلار'), findsOneWidget);
    expect(find.text('طلای ۱۸ عیار'), findsOneWidget);
    // 10,000,000 Rial = 1,000,000 Toman; 50,000,000 Rial =
    // 5,000,000 Toman — truncated, Persian digits, plain-comma
    // thousands separators (the formatToman rule).
    expect(find.text('۱,۰۰۰,۰۰۰ تومان'), findsOneWidget);
    expect(find.text('۵,۰۰۰,۰۰۰ تومان'), findsOneWidget);
    expect(find.text('زنده'), findsOneWidget);
    expect(find.textContaining('TGJU'), findsOneWidget);
  });

  testWidgets('offline shows the last known price, marked offline',
      (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          prices: null,
          history: [
            _pricesAt(1796000000000, 10000000, 50000000),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('۱,۰۰۰,۰۰۰ تومان'), findsOneWidget);
    expect(find.text('آفلاین'), findsOneWidget);
    // R-271: a stale price is never shown without its time — the
    // caption names the last known rate and its fetch time.
    expect(find.textContaining('آخرین نرخ'), findsOneWidget);
  });

  testWidgets('no prices and no history shows the empty state',
      (tester) async {
    await tester.pumpWidget(
      _wrap(const ParadiseRateCard(prices: null, history: [])),
    );
    await tester.pump();
    expect(find.text('نرخ روز در دسترس نیست.'), findsOneWidget);
  });

  testWidgets('history with two points draws the trend chip',
      (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          prices: _pricesAt(1796000000000, 11000000, 50000000),
          history: [
            _pricesAt(1796000000000, 11000000, 50000000),
            _pricesAt(1795900000000, 10000000, 50000000),
          ],
        ),
      ),
    );
    await tester.pump();
    // Dollar rose 10%: the trend chip shows +۱۰.۰٪ (the decimal
    // point stays ASCII, as in toFaDigits).
    expect(find.textContaining('۱۰.۰٪'), findsWidgets);
  });

  testWidgets('footer shows the fetch time, not just the date',
      (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          prices: _pricesAt(1796000000000, 10000000, 50000000),
          history: const [],
        ),
      ),
    );
    await tester.pump();
    // The footer is date + time ("۱۹ آبان ۱۴۰۵، ۲۱:۲۱"): the
    // Arabic comma separator only appears in the date-time form.
    expect(find.textContaining('،'), findsOneWidget);
  });

  testWidgets('one history point draws no trend chip', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          prices: _pricesAt(1796000000000, 10000000, 50000000),
          history: [
            _pricesAt(1796000000000, 10000000, 50000000),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.trending_up), findsNothing);
    expect(find.byIcon(Icons.trending_down), findsNothing);
  });
}
