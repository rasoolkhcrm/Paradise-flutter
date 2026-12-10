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
    return LayoutBuilder(
      builder: (context, constraints) {
        const trackPadding = ParadiseSpacing.xs;
        final trackWidth = constraints.maxWidth;
        final segmentWidth =
            (trackWidth - trackPadding * 2) / tabs.length;
        // In RTL the first segment sits at the right edge; in LTR
        // at the left edge. The pill's left offset follows the
        // reading direction, so it slides the right way.
        final pillLeft = isRtl
            ? trackWidth -
                trackPadding -
                (selectedIndex + 1) * segmentWidth
            : trackPadding + selectedIndex * segmentWidth;
        return Container(
          decoration: BoxDecoration(
            color: palette.surface2,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.full),
            ),
            border: Border.fromBorderSide(
              BorderSide(color: palette.border),
            ),
          ),
          padding: const EdgeInsets.all(trackPadding),
          child: SizedBox(
            height: ParadiseTargets.min,
            child: Stack(
              children: [
                AnimatedPositioned(
                  duration: animated
                      ? ParadiseMotion.fast
                      : Duration.zero,
                  curve: ParadiseMotion.easeInOut,
                  left: pillLeft,
                  top: 0,
                  bottom: 0,
                  width: segmentWidth,
                  child: Container(
                    decoration: BoxDecoration(
                      color: palette.primary,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(ParadiseRadii.full),
                      ),
                      boxShadow: ParadiseElevation.soft,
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
          ),
        );
      },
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
    final color = selected ? palette.onPrimary : palette.textSecondary;
    final style = selected
        ? ParadiseTypography.label(
            palette,
          ).copyWith(color: color, fontWeight: FontWeight.w700)
        : ParadiseTypography.label(palette).copyWith(color: color);
    return Semantics(
      button: true,
      selected: selected,
      label: tab.label,
      child: ParadisePressScale(
        onTap: onTap,
        child: SizedBox(
          height: ParadiseTargets.min,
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
    );
  }
}
