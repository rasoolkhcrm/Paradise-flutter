import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise filter bar (R-329): ONE horizontally scrolling row of
// chips with a thin vertical hairline between filter groups — the
// replacement for multi-row wrapped chips that eat half the
// screen. A chip peeking at the row's end is the scroll
// affordance, so the row scrolls instead of wrapping.

/// One horizontal scrollable filter bar. [groups] is a list of
/// chip groups in reading order; a 1 px vertical hairline
/// separates the groups, and the whole bar scrolls horizontally
/// when it overflows. Chips are usually [ParadiseChip]es built by
/// the page.
class ParadiseFilterBar extends StatelessWidget {
  const ParadiseFilterBar({super.key, required this.groups});

  /// Filter groups, in reading order (start to end under the
  /// theme's text direction).
  final List<List<Widget>> groups;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final rows = <Widget>[];
    for (var g = 0; g < groups.length; g++) {
      for (final chip in groups[g]) {
        rows.add(Padding(
          padding: const EdgeInsetsDirectional.only(end: ParadiseSpacing.sm),
          child: chip,
        ));
      }
      if (g != groups.length - 1) {
        rows.add(
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: ParadiseSpacing.sm,
              vertical: ParadiseSpacing.sm,
            ),
            child: VerticalDivider(
              width: 1,
              thickness: ParadiseBorders.hairline,
              color: palette.border,
            ),
          ),
        );
      }
    }
    return SizedBox(
      height: ParadiseTargets.min,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsetsDirectional.only(end: ParadiseSpacing.sm),
        children: rows,
      ),
    );
  }
}
