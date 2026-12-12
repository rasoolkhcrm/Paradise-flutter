import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise stat chip: a small pill with a label and a value, for
// summary rows (totals, counts, per-day sums). The value uses the
// money style when [isMoney] is true; the colour role follows the
// financial direction (in = success, out = danger, neutral =
// primary) — never a hard-coded colour.

/// A small label + value pill.
class ParadiseStatChip extends StatelessWidget {
  const ParadiseStatChip({
    super.key,
    required this.label,
    required this.value,
    this.icon,
    this.isMoney = false,
    this.danger = false,
    this.success = false,
  });

  final String label;
  final String value;
  final IconData? icon;

  /// Render [value] with the money text style.
  final bool isMoney;

  /// Danger (out/overdue) colour role.
  final bool danger;

  /// Success (in/received) colour role.
  final bool success;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final color = danger
        ? palette.danger
        : success
            ? palette.success
            : palette.primary;
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: ParadiseSpacing.md,
        vertical: ParadiseSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
        border: Border.fromBorderSide(BorderSide(color: palette.border)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: ParadiseIconSizes.sm, color: color),
            const SizedBox(width: ParadiseSpacing.xs),
          ],
          Text(label, style: ParadiseTypography.label(palette)),
          const SizedBox(width: ParadiseSpacing.xs),
          Text(
            value,
            style: (isMoney
                    ? ParadiseTypography.money(palette)
                    : ParadiseTypography.cardTitle(palette))
                .copyWith(color: color, fontSize: 14.5),
            maxLines: 1,
          ),
        ],
      ),
    );
  }
}
