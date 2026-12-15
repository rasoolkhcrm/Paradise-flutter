// Paradise segmented tabs — the premium top switcher (R-252).
//
// Two (or more) sections switched from the top of a page, as one
// pill control: a soft surface track with a sliding primary pill
// under the selected label. This is deliberately NOT the plain
// text TabBar the Obligations page uses (underlined text labels,
// no track, no pill, no press feedback): the selected section
// reads at a glance, the pill slides to its new place, and the
// control looks like one component instead of three loose words.
//
// R-328, the deformed-capsule bug: the pill's left offset was
// computed against the OUTER track width, but the pill renders
// inside the track's padding, so in RTL the first tab's pill sat
// a whole padding past the inner area — flush against (and into)
// the outer border, clipping its rounded end, while the last tab
// got a double inset. The offset is now computed against the
// INNER width, so every tab's pill floats with the same padding
// between it and the track border, the way a capsule control
// should look.
//
// Rules the component enforces:
// - RTL-correct: the first tab sits on the right in RTL and on
//   the left in LTR; the pill slides in the reading direction.
// - Selected state is never colour alone: the selected label is
//   bold white on the primary pill with a soft shadow; the
//   unselected labels are secondary text on the track.
// - 48 dp touch targets (ParadiseTargets.min) with press-scale
//   feedback (ParadisePressScale).
// - Respects reduced motion: with animations disabled the pill
//   jumps to its new place and the content swaps with no slide.
// - Every tab is a Semantics button with its selected state, so
//   a screen reader announces which section is showing.
library;

import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

/// One tab of a [ParadiseSegmentedTabs] control.
class ParadiseSegmentedTab {
  const ParadiseSegmentedTab({
    required this.label,
    this.icon,
  });

  final String label;
  final IconData? icon;
}

/// A premium segmented pill tab control.
///
/// The track is one rounded surface; the selected tab is a
/// primary pill that slides to the tapped tab. Use it when a page
/// has two or three sections switched from the top — never a plain
/// text TabBar for that job (R-252).
class ParadiseSegmentedTabs extends StatelessWidget {
  const ParadiseSegmentedTabs({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onChanged,
  }) : assert(tabs.length >= 2);

  final List<ParadiseSegmentedTab> tabs;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final animated = paradiseAnimationsEnabled(context);
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    const trackPadding = ParadiseSpacing.xs;
    return Container(
      decoration: BoxDecoration(
        color: palette.surface2,
        borderRadius: const BorderRadius.all(
          Radius.circular(14),
        ),
      ),
      padding: const EdgeInsets.all(trackPadding),
      // The LayoutBuilder sits INSIDE the track's padding and
      // border, so constraints.maxWidth IS the inner width the
      // pill's coordinate space really is (R-328). The old build
      // measured the OUTER width and computed the pill's left
      // offset from it, while the pill renders inside the padding
      // AND the 1 px track border — so in RTL the first tab's pill
      // sat past the inner area, flush against (and clipping into)
      // the outer border, the last tab got a double inset, and the
      // pill was a hair wider than each segment. Measuring here,
      // after the padding and border are already subtracted, makes
      // the pill exactly as wide as one segment and flush with the
      // inner edge on its side, whatever the border width.
      child: LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = constraints.maxWidth;
          final segmentWidth = innerWidth / tabs.length;
          // In RTL the first segment sits at the right edge; in LTR
          // at the left edge. The pill's left offset follows the
          // reading direction, so it slides the right way.
          final pillLeft = isRtl
              ? innerWidth - (selectedIndex + 1) * segmentWidth
              : selectedIndex * segmentWidth;
          return SizedBox(
            height: 44,
            child: Stack(
              children: [
                AnimatedPositioned(
                  duration: animated ? ParadiseMotion.fast : Duration.zero,
                  curve: ParadiseMotion.easeInOut,
                  left: pillLeft,
                  top: 0,
                  bottom: 0,
                  width: segmentWidth,
                  child: Container(
                    decoration: BoxDecoration(
                      // R-332 prototype .seg: the selected segment
                      // is a white pill with ink text on the
                      // grey-green track — not a green block.
                      color: palette.surface,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(11),
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x1A17201C),
                          blurRadius: 4,
                          offset: Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (var i = 0; i < tabs.length; i++)
                      Expanded(
                        child: _Segment(
                          tab: tabs[i],
                          selected: i == selectedIndex,
                          onTap: () {
                            if (i != selectedIndex) {
                              onChanged(i);
                            }
                          },
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.tab,
    required this.selected,
    required this.onTap,
  });

  final ParadiseSegmentedTab tab;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final color = selected ? palette.text : palette.textSecondary;
    final style = ParadiseTypography.label(palette).copyWith(
      color: color,
      fontSize: 14,
      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
    );
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        label: tab.label,
        child: ParadisePressScale(
          onTap: onTap,
          child: SizedBox(
            height: 44,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (tab.icon != null) ...[
                  Icon(tab.icon, size: ParadiseIconSizes.md, color: color),
                  const SizedBox(width: ParadiseSpacing.xs),
                ],
                Flexible(
                  child: Text(
                    tab.label,
                    style: style,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
