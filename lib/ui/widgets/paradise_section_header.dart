import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise section header (R-329 restyle): a compact extrabold
// section title plus an optional trailing action — the pine
// label with a forward chevron (chevron-left under RTL), like the
// reference's "همه ›". Hierarchy comes from weight, not size: the
// page title is large, section titles are small and heavy.

/// Section title with an optional action, as used above lists.
class ParadiseSectionHeader extends StatelessWidget {
  const ParadiseSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final String title;

  /// Optional one-line explanation under the title.
  final String? subtitle;

  /// Optional trailing action label (needs [onAction]).
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: ParadiseTypography.label(palette).copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: palette.textHeading,
                ),
                textAlign: TextAlign.start,
              ),
              if (subtitle != null) ...[
                const SizedBox(height: ParadiseSpacing.hairline),
                Text(
                  subtitle!,
                  style: ParadiseTypography.caption(palette),
                  textAlign: TextAlign.start,
                ),
              ],
            ],
          ),
        ),
        if (actionLabel != null && onAction != null)
          _SectionAction(label: actionLabel!, onTap: onAction!),
      ],
    );
  }
}

class _SectionAction extends StatelessWidget {
  const _SectionAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.small),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: ParadiseSpacing.sm,
            vertical: ParadiseSpacing.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: ParadiseTypography.label(palette).copyWith(
                  color: palette.primary,
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                ),
              ),
              const SizedBox(width: ParadiseSpacing.xs),
              Icon(
                // Forward chevron under RTL (and the reference's
                // ChevronLeft): points to the page the action opens.
                Icons.chevron_left_rounded,
                size: ParadiseIconSizes.md,
                color: palette.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
