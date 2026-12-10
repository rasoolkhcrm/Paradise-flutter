import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise chips: small pill filters and tags. Selected state is
// the primary soft fill + primary text + 2 dp primary border —
// never colour alone. Unselected is the surface with a hairline
// border.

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
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: () => onSelected(!selected),
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
        child: Container(
          height: ParadiseTargets.min,
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: ParadiseSpacing.lg,
          ),
          decoration: BoxDecoration(
            color: selected ? palette.primarySoft : palette.surface,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.full),
            ),
            border: Border.fromBorderSide(
              BorderSide(
                color: selected ? palette.primary : palette.border,
                width: selected
                    ? ParadiseBorders.strong
                    : ParadiseBorders.hairline,
              ),
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: ParadiseIconSizes.sm,
                  color: selected ? palette.primary : palette.textSecondary,
                ),
                const SizedBox(width: ParadiseSpacing.xs),
              ],
              Text(
                label,
                style: ParadiseTypography.label(palette).copyWith(
                  color: selected ? palette.primary : palette.textSecondary,
                ),
              ),
              if (selected) ...[
                const SizedBox(width: ParadiseSpacing.xs),
                Icon(
                  Icons.check,
                  size: ParadiseIconSizes.sm,
                  color: palette.primary,
                ),
              ],
            ],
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
        vertical: ParadiseSpacing.xs,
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
            ).copyWith(color: foreground, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
