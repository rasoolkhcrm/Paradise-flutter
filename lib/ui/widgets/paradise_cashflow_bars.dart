import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise cashflow bars (R-329): a lightweight twin-bar chart —
// one pine income bar and one clay expense bar per day, drawn with
// plain containers, no chart package. Values are integer Rial
// amounts; the bars only SCALE by them, nothing is formatted here.

/// One day of the weekly cashflow chart.
class ParadiseCashflowDay {
  const ParadiseCashflowDay({
    required this.label,
    required this.incomeRial,
    required this.expenseRial,
  });

  /// The day label under the bars (already Persian, one or two
  /// letters, e.g. "ش").
  final String label;

  /// Money in for this day, integer Rial (never displayed raw).
  final int incomeRial;

  /// Money out for this day, integer Rial (never displayed raw).
  final int expenseRial;
}

/// Twin-bar cashflow chart: per day, a pine income bar and a
/// (translucent) clay expense bar grow from the baseline; the day
/// label sits under the pair. Bars are pill-capped and animate in
/// once (a single grow, skipped entirely when animations are
/// disabled). The chart carries NO axis and no values — the exact
/// amounts stay in the surrounding card.
class ParadiseCashflowBars extends StatelessWidget {
  const ParadiseCashflowBars({
    super.key,
    required this.days,
    this.barHeight = 80,
  });

  final List<ParadiseCashflowDay> days;

  /// Height of the bar area (labels add below it).
  final double barHeight;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final maxRial = days.fold<int>(
      0,
      (m, d) {
        final hi = d.incomeRial.abs() > d.expenseRial.abs()
            ? d.incomeRial.abs()
            : d.expenseRial.abs();
        return hi > m ? hi : m;
      },
    );
    return Row(
      children: [
        for (final day in days)
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: barHeight,
                  child: _AnimatedBars(
                    incomeRial: day.incomeRial,
                    expenseRial: day.expenseRial,
                    maxRial: maxRial,
                    barHeight: barHeight,
                    incomeColor: ParadiseColors.pine500,
                    expenseColor: palette.danger.withValues(alpha: 0.8),
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.xs),
                Text(
                  day.label,
                  style: ParadiseTypography.caption(palette),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _AnimatedBars extends StatelessWidget {
  const _AnimatedBars({
    required this.incomeRial,
    required this.expenseRial,
    required this.maxRial,
    required this.barHeight,
    required this.incomeColor,
    required this.expenseColor,
  });

  final int incomeRial;
  final int expenseRial;
  final int maxRial;
  final double barHeight;
  final Color incomeColor;
  final Color expenseColor;

  @override
  Widget build(BuildContext context) {
    final incomeFrac =
        maxRial == 0 ? 0.0 : (incomeRial.abs() / maxRial).clamp(0.0, 1.0);
    final expenseFrac =
        maxRial == 0 ? 0.0 : (expenseRial.abs() / maxRial).clamp(0.0, 1.0);
    // A zero day still shows a 3 px stub so the week keeps its
    // rhythm (the reference's min-height rule).
    final incomeH = (incomeFrac * barHeight)
        .clamp(3.0, barHeight)
        .toDouble();
    final expenseH = (expenseFrac * barHeight)
        .clamp(3.0, barHeight)
        .toDouble();
    final animated = paradiseAnimationsEnabled(context);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      curve: Curves.easeOutCubic,
      duration: animated ? ParadiseMotion.slow : Duration.zero,
      builder: (context, t, _) {
        final bars = Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Bar(height: incomeH * t, color: incomeColor),
            const SizedBox(width: 3),
            _Bar(height: expenseH * t, color: expenseColor),
          ],
        );
        return Align(alignment: Alignment.bottomCenter, child: bars);
      },
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.height, required this.color});

  final double height;
  final Color color;

  static const double width = 7;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height.clamp(3.0, double.infinity),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
      ),
    );
  }
}
