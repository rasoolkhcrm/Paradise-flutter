import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// R-332 stage 8 page chrome: the small shared pieces every
// redesigned page uses, extracted so the remaining screens match
// the six prototype screens exactly instead of re-inventing them:
// the live-update pill (stage 4 Assets), the filter button with
// its active-count badge (stage 5 files / stage 6 obligations)
// and the centred gradient pill FAB (stage 5/6). One component
// each — a page must not hand-roll its own copy.

/// The «به‌روزرسانی لحظه‌ای» live pill: a soft brand pill with a
/// green dot. Shown wherever live data updates itself, INSTEAD of
/// any manual refresh or scan button (owner rule).
class ParadiseLivePill extends StatelessWidget {
  const ParadiseLivePill({super.key, this.label = 'به‌روزرسانی لحظه‌ای'});

  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: palette.primarySoft,
        borderRadius: BorderRadius.circular(ParadiseRadii.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: palette.success,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: ParadiseTypography.label(palette).copyWith(
              color: palette.success,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
            maxLines: 1,
          ),
        ],
      ),
    );
  }
}

/// The filter button beside a search field (prototype
/// .filter-btn): a 48 dp surface square with the filter glyph
/// and, while sheet filters are active, a small brand count
/// badge on its top-end corner. Filters themselves live in a
/// sheet — never a chip wall on the page.
class ParadiseFilterButton extends StatelessWidget {
  const ParadiseFilterButton({
    super.key,
    required this.activeCount,
    required this.onPressed,
  });

  final int activeCount;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Semantics(
      button: true,
      label: 'فیلترها',
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: palette.surface,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.control),
            ),
            child: InkWell(
              onTap: onPressed,
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.control),
              ),
              child: Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.all(
                    Radius.circular(ParadiseRadii.control),
                  ),
                  border: Border.fromBorderSide(
                    BorderSide(color: palette.border),
                  ),
                ),
                child: Icon(
                  Icons.tune_outlined,
                  size: ParadiseIconSizes.lg,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ),
          if (activeCount > 0)
            PositionedDirectional(
              top: -6,
              end: -6,
              child: Container(
                width: 20,
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: palette.primary,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  toFaDigits('$activeCount'),
                  style: TextStyle(
                    fontFamily: ParadiseTypography.fontFamily,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    height: 1,
                    color: palette.onPrimary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The centred dark-green gradient pill FAB (prototype .fab):
/// «+ <label>» floating over the list, press scale 120 ms.
/// Hidden by the page while its list is genuinely empty — the
/// empty state already carries the one creation CTA.
class ParadisePillFab extends StatefulWidget {
  const ParadisePillFab({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  State<ParadisePillFab> createState() => _ParadisePillFabState();
}

class _ParadisePillFabState extends State<ParadisePillFab> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final animate = paradiseAnimationsEnabled(context);
    return Semantics(
      button: true,
      label: widget.label,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1,
          duration: animate ? ParadiseMotion.instant : Duration.zero,
          curve: ParadiseMotion.press,
          child: Container(
            height: 54,
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 30,
            ),
            decoration: const BoxDecoration(
              gradient: ParadiseColors.fabGradient,
              borderRadius: BorderRadius.all(
                Radius.circular(ParadiseRadii.full),
              ),
              boxShadow: [
                BoxShadow(
                  color: Color(0x8C08452F),
                  blurRadius: 32,
                  spreadRadius: -10,
                  offset: Offset(0, 16),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.add,
                  size: 21,
                  color: Colors.white,
                ),
                const SizedBox(width: 9),
                Text(
                  widget.label,
                  style: const TextStyle(
                    fontFamily: ParadiseTypography.fontFamily,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    height: 1.4,
                    color: Colors.white,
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

/// One tappable picker row inside a dialog/sheet list: icon tile,
/// title + subtitle, full-width 56 dp target, soft press tint.
/// Replaces raw ListTile in picker dialogs so they read as the
/// same list language as the pages. No chevron (owner rule —
/// chevrons live only in the More menu).
class ParadisePickerRow extends StatelessWidget {
  const ParadisePickerRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    required this.onTap,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.control),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: ParadiseSpacing.sm,
              vertical: ParadiseSpacing.sm,
            ),
            child: Row(
              children: [
                if (icon != null) ...[
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: palette.primarySoft,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(ParadiseRadii.control),
                      ),
                    ),
                    child: Icon(
                      icon,
                      size: ParadiseIconSizes.md,
                      color: palette.primary,
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: ParadiseTypography.cardTitle(palette),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: ParadiseSpacing.hairline),
                        Text(
                          subtitle!,
                          style: ParadiseTypography.caption(palette),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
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
