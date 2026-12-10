// Daily-rate summary card (R-244, D-043).
//
// A compact dashboard card showing the dollar and the 18-karat
// gold gram price from the TGJU live feed — the same source the
// assets page already uses (lib/phase5/tgju_prices.dart), never a
// new provider and never an invented price.
//
// Shape: two side-by-side tiles (dollar / gold) inside one
// ParadiseCard, each with an icon, a label, the price in Toman
// (Rial ~/ 10, truncated — the binding money rule) and a small
// sparkline drawn from the REAL price history
// (lib/phase5/price_history.dart, newest first, capped at 30).
// The sparkline only draws when the history holds at least two
// points for that rate; with fewer points there is no graphic at
// all — a trend is never faked. The trend chip compares the latest
// price with the previous one and shows the percent change in a
// neutral colour (a price move is neither good nor bad, so it
// never uses the success/danger financial colours).
//
// Offline: when [prices] is null the card shows the last known
// price from [history], clearly marked with an "آفلاین" tag and
// the time it was fetched. When neither live prices nor history
// exist, the card shows an empty state instead of a number.
library;

import 'package:flutter/material.dart';

import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_card.dart';
import 'package:paradise/ui/widgets/paradise_chip.dart';
import 'package:paradise/ui/widgets/paradise_empty_state.dart';

/// TGJU rate key for the US dollar (rial).
const String dollarRateKey = 'price_dollar_rl';

/// TGJU rate key for one gram of 18-karat gold (rial).
const String goldRateKey = 'geram18';

/// Compact daily-rate summary: dollar and gold with sparklines.
class ParadiseRateCard extends StatelessWidget {
  const ParadiseRateCard({
    super.key,
    required this.prices,
    required this.history,
  });

  /// Live prices from the last successful TGJU fetch, or null
  /// when offline / never fetched.
  final TgjuPrices? prices;

  /// Append-only price history, newest first.
  final List<TgjuPrices> history;

  /// The price to show for [rateKey]: the live quote when there
  /// is one, otherwise the newest history entry that has it.
  int? _priceFor(String rateKey) {
    final live = prices?.priceRialFor(rateKey);
    if (live != null) {
      return live;
    }
    for (final entry in history) {
      final past = entry.priceRialFor(rateKey);
      if (past != null) {
        return past;
      }
    }
    return null;
  }

  /// The history series for [rateKey], oldest first, newest
  /// last, at most the last 8 points. Empty when fewer than two
  /// points exist — the caller draws no sparkline then.
  List<int> _seriesFor(String rateKey) {
    final points = <int>[];
    for (final entry in history.reversed) {
      final price = entry.priceRialFor(rateKey);
      if (price != null) {
        points.add(price);
      }
    }
    if (points.length < 2) {
      return const [];
    }
    return points.length > 8 ? points.sublist(points.length - 8) : points;
  }

  /// When the shown price was fetched (live fetch time, else the
  /// newest history entry's time), or null when unknown.
  int? get _fetchedAtMillis {
    if (prices != null) {
      return prices!.fetchedAtMillis;
    }
    return history.isEmpty ? null : history.first.fetchedAtMillis;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final dollar = _priceFor(dollarRateKey);
    final gold = _priceFor(goldRateKey);
    if (dollar == null && gold == null) {
      return const ParadiseCard(
        child: ParadiseEmptyState(
          icon: Icons.currency_exchange,
          title: 'نرخ روز در دسترس نیست.',
        ),
      );
    }
    final isLive = prices != null;
    final fetchedAt = _fetchedAtMillis;
    return ParadiseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'نرخ روز',
                style: ParadiseTypography.cardTitle(palette),
              ),
              const Spacer(),
              ParadiseTag(
                label: isLive ? 'زنده' : 'آفلاین',
                role: isLive
                    ? ParadiseTagRole.primary
                    : ParadiseTagRole.warning,
                icon: isLive ? Icons.bolt : Icons.cloud_off_outlined,
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _RateTile(
                  icon: Icons.attach_money,
                  iconColor: palette.primary,
                  label: 'دلار',
                  unitLabel: 'هر دلار',
                  priceRial: dollar,
                  series: _seriesFor(dollarRateKey),
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: _RateTile(
                  icon: Icons.circle,
                  iconColor: palette.gold,
                  label: 'طلای ۱۸ عیار',
                  unitLabel: 'هر گرم',
                  priceRial: gold,
                  series: _seriesFor(goldRateKey),
                ),
              ),
            ],
          ),
          if (fetchedAt != null) ...[
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              isLive
                  ? 'TGJU — ${formatDateTimeMillis(fetchedAt, 'fa')}'
                  : 'TGJU — ${formatDateTimeMillis(fetchedAt, 'fa')} • آخرین قیمت شناخته‌شده',
              style: ParadiseTypography.caption(palette),
            ),
          ],
        ],
      ),
    );
  }
}

/// One rate tile: icon + label, price in Toman, sparkline and
/// trend chip from the real history. A null price renders a dash,
/// never a zero or a guessed number.
class _RateTile extends StatelessWidget {
  const _RateTile({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.unitLabel,
    required this.priceRial,
    required this.series,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final String unitLabel;
  final int? priceRial;
  final List<int> series;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final trend = _trendPercent();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: ParadiseIconSizes.md, color: iconColor),
            const SizedBox(width: ParadiseSpacing.xs),
            Expanded(
              child: Text(
                label,
                style: ParadiseTypography.label(palette),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (trend != null)
              _TrendChip(percent: trend),
          ],
        ),
        const SizedBox(height: ParadiseSpacing.xs),
        Text(
          priceRial == null
              ? '—'
              : formatTomanWithUnit(priceRial!),
          style: ParadiseTypography.balanceSmall(palette),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          unitLabel,
          style: ParadiseTypography.caption(palette),
        ),
        if (series.length >= 2) ...[
          const SizedBox(height: ParadiseSpacing.xs),
          SizedBox(
            height: 28,
            width: double.infinity,
            child: CustomPaint(
              painter: _SparklinePainter(
                points: series.map((p) => p.toDouble()).toList(),
                color: palette.primary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Percent change from the previous history point to the
  /// latest, or null when the series is too short or flat at
  /// zero. One decimal, Persian digits at display time.
  double? _trendPercent() {
    if (series.length < 2) {
      return null;
    }
    final previous = series[series.length - 2];
    final latest = series.last;
    if (previous == 0 || latest == previous) {
      return 0;
    }
    return (latest - previous) / previous * 100;
  }
}

/// Up / down / flat chip for a percent change. Neutral colours
/// only: a price move is not income or an expense.
class _TrendChip extends StatelessWidget {
  const _TrendChip({required this.percent});

  final double percent;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final IconData icon;
    final String sign;
    if (percent > 0) {
      icon = Icons.trending_up;
      sign = '+';
    } else if (percent < 0) {
      icon = Icons.trending_down;
      sign = '';
    } else {
      icon = Icons.trending_flat;
      sign = '';
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: ParadiseIconSizes.sm, color: palette.textSecondary),
        const SizedBox(width: 2),
        Text(
          toFaDigits('$sign${percent.abs().toStringAsFixed(1)}٪'),
          style: ParadiseTypography.caption(palette),
        ),
      ],
    );
  }
}

/// A minimal sparkline: a polyline through the points, normalised
/// to the painter's box, with a dot on the latest point. A flat
/// series draws a flat line. Pure presentation — no data is
/// invented, the points come from the real price history.
class _SparklinePainter extends CustomPainter {
  _SparklinePainter({required this.points, required this.color});

  final List<double> points;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2 || size.width <= 0 || size.height <= 0) {
      return;
    }
    var min = points.first;
    var max = points.first;
    for (final p in points) {
      if (p < min) min = p;
      if (p > max) max = p;
    }
    final range = max - min;
    final dx = size.width / (points.length - 1);
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final x = dx * i;
      final y = range == 0
          ? size.height / 2
          : size.height -
                3 -
                (points[i] - min) / range * (size.height - 6);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    final lastX = size.width;
    final lastY = range == 0
        ? size.height / 2
        : size.height - 3 - (points.last - min) / range * (size.height - 6);
    canvas.drawCircle(
      Offset(lastX - 2, lastY),
      3,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_SparklinePainter oldDelegate) {
    return oldDelegate.points != points || oldDelegate.color != color;
  }
}
