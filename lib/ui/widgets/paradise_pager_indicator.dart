// Paradise pager indicator — the ONE carousel page indicator
// (R-272), shared by the Assets bank tab and the Bank Accounts
// page so the two carousels can never drift apart again.
//
// Drawing contract (R-272), in either direction:
// - The counter and the dots are ONE group, centred under the
//   carousel: the counter comes first in reading order (rightmost
//   in RTL), immediately beside the dots, so the counter and the
//   active pill — the two statements of the same fact — are never
//   stranded at opposite ends of the row.
// - Every dot lives in a fixed 16 dp slot. The inactive dot is an
//   8 dp circle centred in its slot; the active dot is a 16 dp
//   primary pill filling its slot. All dot centres are exactly one
//   slot apart, so the pill is never a detached bar at the end of
//   the row, and the row never shifts or jitters when the page
//   changes: only the pill's own width animates, in place.
// - The dots follow the page direction: in RTL the first dot is
//   the rightmost, so page 1 highlights the rightmost dot and
//   advancing one page moves the pill exactly one slot left. The
//   counter always agrees with the highlighted dot.
// - With many pages only a window of dots around the current page
//   is shown (at most 7); the counter still shows the full count.
// - Tapping a dot jumps to its page; tapping the counter runs
//   [onCounterTap] when one is given (the Assets counter opens the
//   full account list; the Bank Accounts counter is plain text).
library;

import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

/// A carousel page indicator: optional counter + windowed dots.
///
/// [total] is the page count, [currentIndex] the shown page
/// (0-based). [counterLabel] is the already-formatted counter text
/// (Persian digits, e.g. "۱ از ۴"); the widget never formats
/// numbers itself. Null hides the counter — the R-332 Assets
/// carousel shows dots only, exactly like the prototype.
/// [dotKeyPrefix] prefixes the per-dot keys
/// ("$dotKeyPrefix-$index") so existing tests keep finding them.
class ParadisePagerIndicator extends StatelessWidget {
  const ParadisePagerIndicator({
    super.key,
    required this.total,
    required this.currentIndex,
    this.counterLabel,
    required this.dotKeyPrefix,
    this.onDotTap,
    this.onCounterTap,
  })  : assert(total > 0),
        assert(currentIndex >= 0 && currentIndex < total);

  final int total;
  final int currentIndex;
  final String? counterLabel;
  final String dotKeyPrefix;
  final ValueChanged<int>? onDotTap;
  final VoidCallback? onCounterTap;

  /// Most dots visible at once; the counter still shows the full
  /// count when the window hides some.
  static const int maxVisibleDots = 7;

  /// One fixed slot per dot (prototype .bank-dots button: 26 px):
  /// the dot pitch never changes, so the row never shifts when
  /// the active pill animates.
  static const double _slotWidth = 44;

  /// Inactive dot diameter (prototype: 7 px).
  static const double _dotSize = 7;

  /// Active pill width (prototype: 22 px elongated dark-green
  /// pill inside its 26 px slot).
  static const double _activeWidth = 22;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final animated = paradiseAnimationsEnabled(context);
    final visibleCount = total <= maxVisibleDots ? total : maxVisibleDots;
    var start = currentIndex - visibleCount ~/ 2;
    if (start < 0) {
      start = 0;
    }
    if (start + visibleCount > total) {
      start = total - visibleCount;
    }
    final counter = counterLabel == null
        ? null
        : Text(
            counterLabel!,
            style: ParadiseTypography.label(palette),
          );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // The counter first in reading order, beside the dots:
        // in RTL it sits at the right end, next to the active
        // pill on page 1, and the whole group stays centred.
        if (counter != null) ...[
          if (onCounterTap != null)
            GestureDetector(
              onTap: onCounterTap,
              child: counter,
            )
          else
            counter,
          const SizedBox(width: ParadiseSpacing.md),
        ],
        ...List.generate(visibleCount, (offset) {
          final index = start + offset;
          final active = index == currentIndex;
          return Semantics(
            button: onDotTap != null,
            selected: active,
            label:
                'صفحهٔ ${toFaDigits('${index + 1}')} از ${toFaDigits('$total')}',
            child: GestureDetector(
              key: ValueKey('$dotKeyPrefix-$index'),
              onTap: onDotTap == null ? null : () => onDotTap!(index),
              child: SizedBox(
                width: _slotWidth,
                height: _slotWidth,
                child: Center(
                  child: AnimatedContainer(
                    duration: animated ? ParadiseMotion.fast : Duration.zero,
                    curve: ParadiseMotion.easeInOut,
                    width: active ? _activeWidth : _dotSize,
                    height: _dotSize,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(ParadiseRadii.full),
                      color: active ? palette.primary : palette.surface3,
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ],
    );
  }
}
