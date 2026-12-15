import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise bottom navigation: five tabs (R-332 prototype
// .bottom-nav): a near-white bar with a top line border; the
// selected tab's icon sits in a brand-soft rounded square with
// a brand icon and label, unselected tabs are muted (never
// colour alone — the soft square carries the state too). Labels
// are always shown (old R-212). Every tab carries a semantic
// label.
//
// Motion follows the UI-UX-Trigen rules: icon and glyph crossfade
// (no hard swap), pill scale/fade 200 ms ease-out, badge pops in,
// and everything renders its final state instantly when animations
// are disabled.

/// One bottom-navigation tab.
class ParadiseBottomNavItem {
  const ParadiseBottomNavItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    this.semanticLabel,
    this.badgeCount = 0,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;

  /// Screen-reader label; defaults to [label].
  final String? semanticLabel;

  /// Optional count badge shown on the tab (0 = none).
  final int badgeCount;
}

/// The five-tab Paradise bottom navigation.
class ParadiseBottomNav extends StatelessWidget {
  const ParadiseBottomNav({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
  }) : assert(items.length == 5, 'Paradise has exactly five tabs');

  final List<ParadiseBottomNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Container(
      decoration: BoxDecoration(
        // R-329: translucent cream bar over the paper canvas —
        // the reference's cream/90 — with a hairline on top and
        // no shadow.
        color: palette.surface.withValues(alpha: 0.96),
        border: Border(
          top: BorderSide(color: palette.border),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 56,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Row(
                children: [
                  for (var i = 0; i < items.length; i++)
                    Expanded(
                      child: _TabButton(
                        item: items[i],
                        selected: i == currentIndex,
                        onTap: () => onTap(i),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final ParadiseBottomNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final selectedColor = palette.primary;
    final unselectedColor = palette.textSecondary;
    final animated = paradiseAnimationsEnabled(context);
    final duration = animated ? ParadiseMotion.fast : Duration.zero;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        label: item.badgeCount > 0
            ? '${item.semanticLabel ?? item.label}: ${toFaDigits('${item.badgeCount}')}'
            : item.semanticLabel ?? item.label,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 52,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    // The R-332 active indicator: a brand-soft
                    // rounded square behind the brand icon; the
                    // shape carries the selected state, never
                    // colour alone.
                    AnimatedScale(
                      scale: selected ? 1.0 : 0.4,
                      duration: duration,
                      curve: ParadiseMotion.easeOut,
                      child: AnimatedOpacity(
                        opacity: selected ? 1.0 : 0.0,
                        duration: duration,
                        curve: Curves.easeOut,
                        child: Container(
                          width: 34,
                          height: 30,
                          decoration: BoxDecoration(
                            color: palette.primarySoft,
                            borderRadius: const BorderRadius.all(
                              Radius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Crossfade between the outlined and the filled
                    // glyph (Trigen crossfade rule): a hard swap
                    // reads as a NEW object, not a state change. The
                    // selected glyph is brand on the soft square.
                    AnimatedSwitcher(
                      duration: duration,
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeIn,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: ScaleTransition(
                          scale: Tween<double>(
                            begin: 0.85,
                            end: 1.0,
                          ).animate(animation),
                          child: child,
                        ),
                      ),
                      child: Icon(
                        selected ? item.activeIcon : item.icon,
                        key: ValueKey<bool>(selected),
                        size: 23,
                        color: selected ? selectedColor : unselectedColor,
                      ),
                    ),
                    if (item.badgeCount > 0)
                      PositionedDirectional(
                        end: -8,
                        top: -4,
                        child: ParadisePopIn(
                          child: Container(
                            constraints: const BoxConstraints(
                              minWidth: 16,
                              minHeight: 16,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                            ),
                            decoration: BoxDecoration(
                              color: palette.danger,
                              borderRadius: const BorderRadius.all(
                                Radius.circular(ParadiseRadii.full),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              item.badgeCount > 99
                                  ? '۹۹+'
                                  : toFaDigits('${item.badgeCount}'),
                              style:
                                  ParadiseTypography.caption(palette).copyWith(
                                color: palette.onDanger,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                AnimatedDefaultTextStyle(
                  duration: duration,
                  style: ParadiseTypography.caption(palette).copyWith(
                    color: selected ? selectedColor : unselectedColor,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                  child: Text(
                    item.label,
                    maxLines: 1,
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
