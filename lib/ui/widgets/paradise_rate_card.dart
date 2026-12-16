// Daily-rate market card (R-244, R-332 stage 3).
//
// One reusable dark market surface for the dashboard and the
// Assets personal tab: a dollar/gold switch that recolours the
// whole card, the live (or clearly marked last-known) TGJU price,
// the change against the previous recorded day, a smooth 30-day
// trend the owner can scrub, and the period high/low/average.
//
// Data honesty rules are unchanged from R-244/R-271: prices come
// only from the TGJU fetch or the stored price history, a stale
// price always carries its fetch time, and with no price at all
// the card says so instead of inventing a number. The trend uses
// one point per calendar day (the newest fetch of that day), so
// repeated fetches on one day never fake a longer history.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

/// Which market the rate card is showing.
enum ParadiseRateAsset { dollar, gold }

/// One daily price point for the trend chart.
typedef _RatePoint = ({int millis, int priceRial});

const Color _goldChart = Color(0xFFE3B959);
const Color _goldSelected = Color(0xFFF7ECD2);
const Color _downOnDark = Color(0xFFF5A08D);

/// The daily-rate market card. [prices] is the live TGJU fetch
/// (null when offline); [history] is the stored price history,
/// newest first. The section header («نرخ روز» + optional action)
/// belongs to the page, so the same card drops into the dashboard
/// and the Assets personal tab unchanged.
class ParadiseRateCard extends StatefulWidget {
  const ParadiseRateCard({
    super.key,
    required this.prices,
    required this.history,
    this.initialAsset = ParadiseRateAsset.dollar,
    this.onAssetChanged,
    this.nowMillis,
  });

  /// Clock override for tests (live-quote age, F-34).
  final int? nowMillis;

  /// Live prices from the last successful TGJU fetch, or null
  /// when offline / never fetched.
  final TgjuPrices? prices;

  /// Append-only price history, newest first.
  final List<TgjuPrices> history;

  /// The market shown first; the owner can switch in the card.
  final ParadiseRateAsset initialAsset;

  /// Called when the owner switches dollar/gold.
  final ValueChanged<ParadiseRateAsset>? onAssetChanged;

  @override
  State<ParadiseRateCard> createState() => _ParadiseRateCardState();
}

class _ParadiseRateCardState extends State<ParadiseRateCard> {
  late ParadiseRateAsset _asset = widget.initialAsset;

  /// Index into the current daily series while scrubbing.
  int? _scrubIndex;

  bool get _isGold => _asset == ParadiseRateAsset.gold;

  String get _rateKey => _isGold ? goldRateKey : dollarRateKey;

  String get _label =>
      _isGold ? 'طلای ۱۸ عیار · هر گرم' : 'دلار آمریکا · هر دلار';

  Color get _accent => _isGold ? _goldChart : ParadiseColors.chartIncome;

  Color get _labelColor =>
      _isGold ? ParadiseColors.goldAccent : ParadiseColors.mutedOnDark;

  Color get _subColor =>
      _isGold ? ParadiseColors.goldAccentDeep : ParadiseColors.mutedOnDark3;

  /// The price to show: the live quote when there is one,
  /// otherwise the newest history entry that has it.
  int? get _priceRial {
    final live = widget.prices?.priceRialFor(_rateKey);
    if (live != null) return live;
    for (final entry in widget.history) {
      final past = entry.priceRialFor(_rateKey);
      if (past != null) return past;
    }
    return null;
  }

  bool get _isLive => isLiveQuote(
        widget.prices,
        _rateKey,
        widget.nowMillis ?? DateTime.now().millisecondsSinceEpoch,
      );

  /// When the shown price was fetched, or null when unknown.
  int? get _fetchedAtMillis {
    if (widget.prices?.priceRialFor(_rateKey) != null) {
      return widget.prices!.fetchedAtMillis;
    }
    for (final entry in widget.history) {
      if (entry.priceRialFor(_rateKey) != null) {
        return entry.fetchedAtMillis;
      }
    }
    return null;
  }

  /// Daily points for the selected market, oldest first: the
  /// newest fetch of each calendar day, the live fetch folded
  /// into today, over the trailing 30 days (R-354).
  List<_RatePoint> get _series {
    final byDay = <int, _RatePoint>{};
    void add(TgjuPrices entry) {
      final price = entry.priceRialFor(_rateKey);
      if (price == null) return;
      final at = DateTime.fromMillisecondsSinceEpoch(entry.fetchedAtMillis);
      final day = DateTime(at.year, at.month, at.day).millisecondsSinceEpoch;
      final existing = byDay[day];
      if (existing == null || entry.fetchedAtMillis >= existing.millis) {
        byDay[day] = (millis: entry.fetchedAtMillis, priceRial: price);
      }
    }

    for (final entry in widget.history.reversed) {
      add(entry);
    }
    final live = widget.prices;
    if (live != null) add(live);
    final points = byDay.values.toList()
      ..sort((a, b) => a.millis.compareTo(b.millis));
    if (points.isEmpty) return points;
    // F-34: trailing 30 days anchored at today, not at the
    // latest point.
    final today = widget.nowMillis == null
        ? DateTime.now()
        : DateTime.fromMillisecondsSinceEpoch(widget.nowMillis!);
    final cutoff = DateTime(today.year, today.month, today.day)
        .subtract(const Duration(days: 29))
        .millisecondsSinceEpoch;
    final window = points.where((p) => p.millis >= cutoff).toList();
    return window.length > 30 ? window.sublist(window.length - 30) : window;
  }

  void _select(ParadiseRateAsset asset) {
    if (asset == _asset) return;
    setState(() {
      _asset = asset;
      _scrubIndex = null;
    });
    widget.onAssetChanged?.call(asset);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final price = _priceRial;
    final series = _series;
    final previous = series.length >= 2 ? series[series.length - 2] : null;
    final changeRial =
        price != null && previous != null ? price - previous.priceRial : null;
    final changePercent = changeRial != null && previous!.priceRial != 0
        ? changeRial / previous.priceRial * 100
        : null;

    return AnimatedContainer(
      key: const ValueKey('paradise-rate-card'),
      duration: ParadiseMotion.standard,
      curve: ParadiseMotion.easeOut,
      decoration: BoxDecoration(
        gradient: _isGold
            ? ParadiseColors.rateGoldGradient
            : ParadiseColors.rateDollarGradient,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        border: Border.fromBorderSide(
          BorderSide(color: Colors.white.withValues(alpha: 0.07)),
        ),
        boxShadow: ParadiseElevation.hero,
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        child: Stack(
          children: [
            // Soft radial glow at the reading-start top corner
            // (prototype .market background layer).
            PositionedDirectional(
              top: -70,
              start: -40,
              child: Container(
                width: 220,
                height: 220,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      _accent.withValues(alpha: _isGold ? 0.20 : 0.17),
                      _accent.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(18, 16, 18, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _assetSwitch(palette),
                      const Spacer(),
                      _livePill(),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.lg),
                  Text(
                    _label,
                    style: ParadiseTypography.secondary(palette).copyWith(
                      color: _labelColor,
                    ),
                  ),
                  const SizedBox(height: ParadiseSpacing.hairline),
                  if (price == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: ParadiseSpacing.md,
                      ),
                      child: Text(
                        'نرخ روز در دسترس نیست.',
                        style: ParadiseTypography.heading(palette).copyWith(
                          color: Colors.white,
                        ),
                      ),
                    )
                  else ...[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Text(
                                  formatToman(price),
                                  style: ParadiseTypography.heroNumber(palette)
                                      .copyWith(color: Colors.white),
                                  maxLines: 1,
                                ),
                                const SizedBox(width: ParadiseSpacing.sm),
                                Text(
                                  'تومان',
                                  style:
                                      ParadiseTypography.body(palette).copyWith(
                                    color: _isGold
                                        ? const Color(0xFFA99C7D)
                                        : ParadiseColors.mutedOnDark2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (changePercent != null) ...[
                          const SizedBox(width: ParadiseSpacing.md),
                          _changeBadge(changePercent),
                        ],
                      ],
                    ),
                    const SizedBox(height: ParadiseSpacing.xs),
                    Text(
                      _changeLine(changeRial, previous),
                      style: ParadiseTypography.caption(palette).copyWith(
                        color: _subColor,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: ParadiseSpacing.sm),
                  _chart(series),
                  if (series.length >= 2) ...[
                    const SizedBox(height: ParadiseSpacing.hairline),
                    _axisLabels(series),
                  ],
                  const SizedBox(height: ParadiseSpacing.md),
                  _stats(series, palette),
                  const SizedBox(height: ParadiseSpacing.md),
                  _footer(palette),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _assetSwitch(ParadisePalette palette) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
        border: Border.fromBorderSide(
          BorderSide(color: Colors.white.withValues(alpha: 0.09)),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _switchButton(
            palette,
            asset: ParadiseRateAsset.dollar,
            label: 'دلار',
            dot: ParadiseColors.chartIncome,
          ),
          const SizedBox(width: 3),
          _switchButton(
            palette,
            asset: ParadiseRateAsset.gold,
            label: 'طلا',
            dot: _goldChart,
          ),
        ],
      ),
    );
  }

  Widget _switchButton(
    ParadisePalette palette, {
    required ParadiseRateAsset asset,
    required String label,
    required Color dot,
  }) {
    final selected = _asset == asset;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey(
            asset == ParadiseRateAsset.dollar
                ? 'rate-card-dollar-toggle'
                : 'rate-card-gold-toggle',
          ),
          onTap: () => _select(asset),
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.full),
          ),
          child: AnimatedContainer(
            duration: ParadiseMotion.fast,
            curve: ParadiseMotion.easeOut,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 17),
            decoration: BoxDecoration(
              color: selected
                  ? (_isGold ? _goldSelected : const Color(0xFFEEF6F1))
                  : Colors.transparent,
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.full),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                const SizedBox(width: 7),
                Text(
                  label,
                  style: ParadiseTypography.label(palette).copyWith(
                    color: selected
                        ? (_isGold
                            ? ParadiseColors.rateGoldFrom
                            : ParadiseColors.rateDollarMid)
                        : _labelColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _livePill() {
    final live = _isLive;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: ParadiseColors.chartIncome.withValues(alpha: 0.12),
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: const BoxDecoration(
              color: ParadiseColors.chartIncome,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            live ? 'زنده' : 'آفلاین',
            style: const TextStyle(
              fontFamily: ParadiseTypography.fontFamily,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: ParadiseColors.brightOnDark,
            ),
          ),
        ],
      ),
    );
  }

  Widget _changeBadge(double percent) {
    final up = percent > 0;
    final flat = percent == 0;
    final color = flat
        ? ParadiseColors.mutedOnDark
        : up
            ? ParadiseColors.brightOnDark
            : _downOnDark;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: (flat
                ? Colors.white
                : up
                    ? ParadiseColors.chartIncome
                    : ParadiseColors.chartExpense)
            .withValues(alpha: 0.14),
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            flat
                ? Icons.trending_flat_rounded
                : up
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
            size: 13,
            color: color,
          ),
          const SizedBox(width: ParadiseSpacing.xs),
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              _formatPercent(percent),
              style: TextStyle(
                fontFamily: ParadiseTypography.fontFamily,
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _changeLine(int? changeRial, _RatePoint? previous) {
    if (changeRial == null || previous == null) {
      return 'برای تغییر روزانه، سابقهٔ کافی ثبت نشده است.';
    }
    final fetchedAt = _fetchedAtMillis;
    final isYesterday = fetchedAt != null &&
        _dayOf(fetchedAt).difference(_dayOf(previous.millis)).inDays == 1;
    final sign = changeRial > 0 ? '+' : '';
    // LTR isolate so the sign sits at the left of the amount,
    // as in the prototype's change line.
    final amount = '\u2066$sign${formatToman(changeRial)}\u2069 تومان';
    return isYesterday
        ? 'تغییر امروز: $amount نسبت به دیروز'
        : 'تغییر نسبت به نرخ قبلی: $amount';
  }

  DateTime _dayOf(int millis) {
    final at = DateTime.fromMillisecondsSinceEpoch(millis);
    return DateTime(at.year, at.month, at.day);
  }

  Widget _chart(List<_RatePoint> series) {
    if (series.length < 2) {
      return SizedBox(
        height: 104,
        child: Center(
          child: Text(
            'سابقهٔ کافی برای نمودار روند نیست.',
            style: TextStyle(
              fontFamily: ParadiseTypography.fontFamily,
              fontSize: 12,
              color: _subColor,
            ),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        void scrubAt(double dx) {
          const padX = 2.0;
          final ratio = ((dx - padX) / math.max(1, width - padX * 2))
              .clamp(0.0, 1.0)
              .toDouble();
          final index = (ratio * (series.length - 1)).round();
          if (index != _scrubIndex) {
            setState(() => _scrubIndex = index);
          }
        }

        final scrub = _scrubIndex != null && _scrubIndex! < series.length
            ? _scrubIndex
            : null;
        return SizedBox(
          height: 104,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('paradise-rate-chart'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (details) => scrubAt(details.localPosition.dx),
                  onHorizontalDragStart: (details) =>
                      scrubAt(details.localPosition.dx),
                  onHorizontalDragUpdate: (details) =>
                      scrubAt(details.localPosition.dx),
                  child: CustomPaint(
                    painter: _RateChartPainter(
                      prices: series.map((p) => p.priceRial).toList(),
                      accent: _accent,
                      scrubIndex: scrub,
                    ),
                  ),
                ),
              ),
              if (scrub != null)
                Positioned(
                  top: 0,
                  left: (width * scrub / (series.length - 1))
                      .clamp(52.0, math.max(52.0, width - 52))
                      .toDouble(),
                  child: FractionalTranslation(
                    translation: const Offset(-0.5, 0),
                    child: Container(
                      key: const ValueKey('paradise-rate-chart-tooltip'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xED07140F),
                        borderRadius: const BorderRadius.all(
                          Radius.circular(ParadiseRadii.control),
                        ),
                        border: Border.fromBorderSide(
                          BorderSide(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            formatJalaliDateMillis(series[scrub].millis),
                            style: const TextStyle(
                              fontFamily: ParadiseTypography.fontFamily,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: ParadiseColors.mutedOnDark,
                            ),
                          ),
                          Text(
                            formatTomanWithUnit(series[scrub].priceRial),
                            style: const TextStyle(
                              fontFamily: ParadiseTypography.fontFamily,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _axisLabels(List<_RatePoint> series) {
    final indexes = <int>{
      0,
      series.length ~/ 3,
      (series.length * 2) ~/ 3,
      series.length - 1,
    }.toList()
      ..sort();
    // The time axis runs left-to-right (oldest at the left),
    // unlike the RTL page around it.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final index in indexes)
            Text(
              _shortJalali(series[index].millis),
              style: TextStyle(
                fontFamily: ParadiseTypography.fontFamily,
                fontSize: 11,
                color:
                    _isGold ? const Color(0xFF857A5F) : const Color(0xFF71887B),
              ),
            ),
        ],
      ),
    );
  }

  String _shortJalali(int millis) {
    final j = jalaliFromMillis(millis);
    return toFaDigits('${j.jd} ${jalaliMonthNamesFa[j.jm - 1]}');
  }

  Widget _stats(List<_RatePoint> series, ParadisePalette palette) {
    final days = series.length;
    int? high;
    int? low;
    int? average;
    if (series.isNotEmpty) {
      high = series.map((p) => p.priceRial).reduce(math.max);
      low = series.map((p) => p.priceRial).reduce(math.min);
      average =
          series.fold<int>(0, (sum, p) => sum + p.priceRial) ~/ series.length;
    }
    String? dateOf(int? value) {
      if (value == null) return null;
      for (final point in series) {
        if (point.priceRial == value) return _shortJalali(point.millis);
      }
      return null;
    }

    Widget stat(String label, int? value, {bool withDate = false}) {
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              days > 0 ? '$label · ${toFaDigits('$days')} روز' : label,
              style: ParadiseTypography.caption(palette).copyWith(
                color: _subColor,
                fontSize: 11,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: ParadiseSpacing.xs),
            if (withDate && dateOf(value) != null)
              Text(
                dateOf(value)!,
                style: ParadiseTypography.caption(palette).copyWith(
                  color: _subColor,
                  fontSize: 10.5,
                ),
                maxLines: 1,
              ),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    value == null ? '—' : formatToman(value),
                    style: ParadiseTypography.label(palette).copyWith(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                    maxLines: 1,
                  ),
                  if (value != null) ...[
                    const SizedBox(width: ParadiseSpacing.xs),
                    Text(
                      'تومان',
                      style: ParadiseTypography.caption(palette).copyWith(
                        color: _labelColor,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.only(top: 13),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          stat('بیشترین', high, withDate: true),
          _statDivider(),
          stat('کمترین', low, withDate: true),
          _statDivider(),
          stat('میانگین', average),
        ],
      ),
    );
  }

  Widget _statDivider() {
    return Container(
      width: 1,
      height: 42,
      margin: const EdgeInsets.symmetric(horizontal: 14),
      color: Colors.white.withValues(alpha: 0.08),
    );
  }

  Widget _footer(ParadisePalette palette) {
    final fetchedAt = _fetchedAtMillis;
    final style = ParadiseTypography.caption(palette).copyWith(
      color: _isGold ? const Color(0xFF857A5F) : const Color(0xFF71887B),
      fontSize: 11,
    );
    return Row(
      children: [
        Text('منبع: $tgjuSourceLabel', style: style),
        const Spacer(),
        if (fetchedAt != null)
          Text(
            _isLive
                ? 'به‌روزرسانی ${_shortJalali(fetchedAt)}، ${_timeOf(fetchedAt)}'
                : 'آخرین نرخ · ${_shortJalali(fetchedAt)}، ${_timeOf(fetchedAt)}',
            style: style,
          ),
      ],
    );
  }

  String _timeOf(int millis) {
    final at = DateTime.fromMillisecondsSinceEpoch(millis);
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    return toFaDigits('$hh:$mm');
  }
}

/// Signed one-decimal percent with Persian digits and the ٫
/// decimal separator: «+۰٫۴٪», «−۳٫۱٪».
String _formatPercent(double percent) {
  final sign = percent > 0
      ? '+'
      : percent < 0
          ? '−'
          : '';
  final digits =
      toFaDigits(percent.abs().toStringAsFixed(1)).replaceAll('.', '٫');
  return '$sign$digits٪';
}

/// Smooth trend line with a faded gradient fill, faint grid,
/// an end-point halo and an optional scrub guide. LTR: the
/// oldest point sits at the left.
class _RateChartPainter extends CustomPainter {
  _RateChartPainter({
    required this.prices,
    required this.accent,
    required this.scrubIndex,
  });

  final List<int> prices;
  final Color accent;
  final int? scrubIndex;

  static const double _padX = 2;
  static const double _top = 12;
  static const double _bottomPad = 12;

  @override
  void paint(Canvas canvas, Size size) {
    if (prices.length < 2 || size.width <= 0 || size.height <= 0) return;
    final base = size.height - _bottomPad;
    final minPrice = prices.reduce(math.min);
    final maxPrice = prices.reduce(math.max);
    final span = (maxPrice - minPrice).toDouble();
    final lo = minPrice - span * 0.18;
    final hi = maxPrice + span * 0.18;
    double x(int i) =>
        _padX + i / (prices.length - 1) * (size.width - _padX * 2);
    double y(int price) => span == 0
        ? (_top + base) / 2
        : base - (price - lo) / (hi - lo) * (base - _top);
    final points = [
      for (var i = 0; i < prices.length; i++) Offset(x(i), y(prices[i])),
    ];

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.06)
      ..strokeWidth = 1;
    for (final fraction in [0.33, 0.66]) {
      final gy = base - fraction * (base - _top);
      canvas.drawLine(
        Offset(_padX, gy),
        Offset(size.width - _padX, gy),
        gridPaint,
      );
    }
    canvas.drawLine(
      Offset(_padX, base),
      Offset(size.width - _padX, base),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.13)
        ..strokeWidth = 1,
    );

    final line = _smoothPath(points);
    final area = Path.from(line)
      ..lineTo(points.last.dx, base)
      ..lineTo(points.first.dx, base)
      ..close();
    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            accent.withValues(alpha: 0.32),
            accent.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromLTWH(0, _top, size.width, base - _top)),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    final last = points.last;
    canvas.drawCircle(last, 9, Paint()..color = accent.withValues(alpha: 0.16));
    canvas.drawCircle(last, 4, Paint()..color = accent);
    canvas.drawCircle(
      last,
      4,
      Paint()
        ..color = ParadiseColors.rateDollarMid
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );

    final scrub = scrubIndex;
    if (scrub != null && scrub >= 0 && scrub < points.length) {
      final point = points[scrub];
      final guide = Paint()
        ..color = Colors.white.withValues(alpha: 0.35)
        ..strokeWidth = 1;
      const dash = 4.0;
      var gy = _top;
      while (gy < base) {
        canvas.drawLine(
          Offset(point.dx, gy),
          Offset(point.dx, math.min(gy + dash, base)),
          guide,
        );
        gy += dash * 2;
      }
      canvas.drawCircle(point, 4.5, Paint()..color = accent);
      canvas.drawCircle(
        point,
        4.5,
        Paint()
          ..color = ParadiseColors.rateDollarMid
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  /// Catmull-Rom smoothing through [points] as cubic segments.
  Path _smoothPath(List<Offset> points) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 0; i < points.length - 1; i++) {
      final p0 = points[math.max(0, i - 1)];
      final p1 = points[i];
      final p2 = points[i + 1];
      final p3 = points[math.min(points.length - 1, i + 2)];
      final loY = math.min(p1.dy, p2.dy);
      final hiY = math.max(p1.dy, p2.dy);
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        (p1.dy + (p2.dy - p0.dy) / 6).clamp(loY, hiY).toDouble(),
        p2.dx - (p3.dx - p1.dx) / 6,
        (p2.dy - (p3.dy - p1.dy) / 6).clamp(loY, hiY).toDouble(),
        p2.dx,
        p2.dy,
      );
    }
    return path;
  }

  @override
  bool shouldRepaint(_RateChartPainter oldDelegate) {
    return oldDelegate.prices != prices ||
        oldDelegate.accent != accent ||
        oldDelegate.scrubIndex != scrubIndex;
  }
}
