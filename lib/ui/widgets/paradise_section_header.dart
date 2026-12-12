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
                style: ParadiseTypography.heading(palette),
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
            horizontal: ParadiseSpacing.xs,
            vertical: ParadiseSpacing.md,
          ),
          // R-332 prototype .sec-head: a plain brand text action,
          // no chevron (the R-249 no-chevron rule stands).
          child: Text(
            label,
            style: ParadiseTypography.label(palette).copyWith(
              color: palette.primary,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}
