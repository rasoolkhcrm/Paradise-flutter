import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise chips: small pill filters and tags. R-329 selected
// state: SOLID pine fill with white text (like the reference) —
// never colour alone, the fill change itself is the state.
// Unselected is the cream surface with a hairline border.

/// A filter-chip row that WRAPS instead of scrolling (M-1,
/// screenshot review V2): a horizontally scrolling chip row cuts
/// the last visible chip mid-word at 360 px ("این ماه" showing
/// only its edge, "سررسیدگذشته" cut to "سد"), which reads as a
/// bug. Wrapped chips are never cut — every chip is whole, on
/// one or two lines. Use this for every filter-chip row; do not
/// put [ParadiseChip]s in a horizontal SingleChildScrollView.
class ParadiseChipRow extends StatelessWidget {
  const ParadiseChipRow({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: ParadiseSpacing.sm,
      runSpacing: ParadiseSpacing.sm,
      children: children,
    );
  }
}

/// A selectable filter chip.
class ParadiseChip extends StatelessWidget {
  const ParadiseChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.icon,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: InkWell(
          onTap: () => onSelected(!selected),
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.full),
          ),
          child: Container(
            height: 44,
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: ParadiseSpacing.lg,
            ),
            decoration: BoxDecoration(
              // R-329: selected is the SOLID primary fill with white
              // text (reference chip), unselected cream + hairline.
              color: selected ? palette.primary : palette.surface,
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.full),
              ),
              border: Border.fromBorderSide(
                BorderSide(
                  color: selected ? palette.primary : palette.border,
                  width: 1.5,
                ),
              ),
            ),
            // No `alignment` here, on purpose: a Container with an
            // alignment expands to fill its parent's width, so inside
            // a Wrap every chip became a full-width row (M-1). The
            // SizedBox below keeps the 48 dp height and centres the
            // row's children vertically, so the label stays centred
            // in the pill without the chip expanding.
            child: SizedBox(
              height: 44,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(
                      icon,
                      size: ParadiseIconSizes.sm,
                      color:
                          selected ? palette.onPrimary : palette.textSecondary,
                    ),
                    const SizedBox(width: ParadiseSpacing.xs),
                  ],
                  Text(
                    label,
                    style: ParadiseTypography.label(palette).copyWith(
                      color:
                          selected ? palette.onPrimary : palette.textSecondary,
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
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

/// A non-selectable tag chip (status, kind, category). The colour
/// role comes from [ParadiseTagRole]; text always sits on its soft
/// fill at AA contrast (see docs/DESIGN_SYSTEM.md).
enum ParadiseTagRole { primary, success, danger, warning, info, gold }

/// A small status tag.
class ParadiseTag extends StatelessWidget {
  const ParadiseTag({
    super.key,
    required this.label,
    this.role = ParadiseTagRole.primary,
    this.icon,
  });

  final String label;
  final ParadiseTagRole role;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final (background, foreground) = switch (role) {
      ParadiseTagRole.primary => (palette.primarySoft, palette.primary),
      ParadiseTagRole.success => (palette.successSoft, palette.success),
      ParadiseTagRole.danger => (palette.dangerSoft, palette.danger),
      ParadiseTagRole.warning => (palette.warningSoft, palette.warning),
      ParadiseTagRole.info => (palette.infoSoft, palette.info),
      ParadiseTagRole.gold => (palette.goldSoft, palette.gold),
    };
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: ParadiseSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: ParadiseIconSizes.sm, color: foreground),
            const SizedBox(width: ParadiseSpacing.xs),
          ],
          Text(
            label,
            style: ParadiseTypography.label(
              palette,
            ).copyWith(
              color: foreground,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              height: 1.7,
            ),
          ),
        ],
      ),
    );
  }
}
