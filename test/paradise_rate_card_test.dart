// Daily-rate market card widget tests (R-244, R-332 stage 3).
//
// The card shows one market at a time (dollar/gold switch
// recolours the whole card) from TGJU, with the daily change and
// a scrub-able trend from the REAL price history — never a faked
// trend — and the last known price, clearly marked offline, when
// there is no live fetch. Prices are shown in Toman (truncated,
// the money rule).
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
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: child,
      ),
    ),
  );
}

LinearGradient _cardGradient(WidgetTester tester) {
  final container = tester.widget<AnimatedContainer>(
    find.byKey(const ValueKey('paradise-rate-card')),
  );
  return (container.decoration! as BoxDecoration).gradient! as LinearGradient;
}

void main() {
  testWidgets('live dollar shows, gold toggle recolours the card',
      (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          nowMillis: 1796000000000,
          prices: _pricesAt(1796000000000, 10000000, 50000000),
          history: const [],
        ),
      ),
    );
    await tester.pump();
    // Dollar first: label, truncated Toman price, live badge,
    // TGJU source. 10,000,000 Rial = 1,000,000 Toman.
    expect(find.text('دلار آمریکا · هر دلار'), findsOneWidget);
    expect(find.text('۱٬۰۰۰٬۰۰۰'), findsWidgets);
    expect(find.text('زنده'), findsOneWidget);
    expect(find.textContaining('بازار آزاد'), findsOneWidget);
    expect(_cardGradient(tester), ParadiseColors.rateDollarGradient);

    await tester.tap(find.byKey(const ValueKey('rate-card-gold-toggle')));
    await tester.pumpAndSettle();
    // Gold: 50,000,000 Rial = 5,000,000 Toman, and the WHOLE
    // card takes the golden gradient.
    expect(find.text('طلای ۱۸ عیار · هر گرم'), findsOneWidget);
    expect(find.text('۵٬۰۰۰٬۰۰۰'), findsWidgets);
    expect(_cardGradient(tester), ParadiseColors.rateGoldGradient);
  });

  testWidgets('offline shows the last known price, marked offline',
      (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          nowMillis: 1796000000000,
          prices: null,
          history: [
            _pricesAt(1796000000000, 10000000, 50000000),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('۱٬۰۰۰٬۰۰۰'), findsWidgets);
    expect(find.text('آفلاین'), findsOneWidget);
    // R-271: a stale price is never shown without its time.
    expect(find.textContaining('آخرین نرخ'), findsOneWidget);
  });

  testWidgets('no prices and no history shows the empty state', (tester) async {
    await tester.pumpWidget(
      _wrap(const ParadiseRateCard(prices: null, history: [])),
    );
    await tester.pump();
    expect(find.text('نرخ روز در دسترس نیست.'), findsOneWidget);
  });

  testWidgets('two daily points draw the change badge and line',
      (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          nowMillis: 1796000000000,
          prices: _pricesAt(1796000000000, 11000000, 50000000),
          history: [
            _pricesAt(1796000000000, 11000000, 50000000),
            _pricesAt(1795900000000, 10000000, 50000000),
          ],
        ),
      ),
    );
    await tester.pump();
    // Dollar rose 10%: the badge shows +۱۰٫۰٪ with an up arrow,
    // and the change amount is named against the previous day.
    expect(find.text('+۱۰٫۰٪'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
    // The signed amount is wrapped in an LTR isolate so the
    // sign renders at its left inside the Persian sentence.
    expect(
      find.textContaining('\u2066+۱۰۰٬۰۰۰\u2069 تومان'),
      findsOneWidget,
    );
  });

  testWidgets('footer shows the fetch time, not just the date', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          nowMillis: 1796000000000,
          prices: _pricesAt(1796000000000, 10000000, 50000000),
          history: const [],
        ),
      ),
    );
    await tester.pump();
    expect(
      find.textContaining(
        RegExp(r'به‌روزرسانی .+، [۰-۹]{2}:[۰-۹]{2}'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('one history point draws no change badge', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ParadiseRateCard(
          nowMillis: 1796000000000,
          prices: _pricesAt(1796000000000, 10000000, 50000000),
          history: [
            _pricesAt(1796000000000, 10000000, 50000000),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.arrow_upward_rounded), findsNothing);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);
    expect(find.text('سابقهٔ کافی برای نمودار روند نیست.'), findsOneWidget);
  });

  testWidgets('dragging the trend shows that day price', (tester) async {
    final base = DateTime(2026, 12, 10, 12).millisecondsSinceEpoch;
    const day = Duration(days: 1);
    final history = [
      for (var i = 20; i >= 0; i--)
        _pricesAt(
          base - day.inMilliseconds * i,
          10000000 + (20 - i) * 100000,
          50000000 + (20 - i) * 200000,
        ),
    ];
    await tester.pumpWidget(
      _wrap(ParadiseRateCard(prices: null, history: history)),
    );
    await tester.pump();
    // 21 daily points: the stats name the 21-day window.
    expect(find.text('بیشترین · ۲۱ روز'), findsOneWidget);
    expect(find.text('کمترین · ۲۱ روز'), findsOneWidget);
    expect(find.text('میانگین · ۲۱ روز'), findsOneWidget);

    final chart = find.byKey(const ValueKey('paradise-rate-chart'));
    await tester.ensureVisible(chart);
    await tester.pumpAndSettle();
    await tester.drag(chart, const Offset(-160, 0));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('paradise-rate-chart-tooltip')),
      findsOneWidget,
    );
  });
}
