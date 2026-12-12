import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

// Paradise empty and error states. Both are the same shape
// (R-329): one cream card, ONE icon in a soft pine disc, ONE title
// line (+ optional message) and ONE primary action. An empty list
// and a failed load must never look like a bare spinner or a blank
// screen.

/// Empty state: a cream rounded card with a soft pine disc holding
/// one icon, one bold title line (+ optional message) and ONE
/// primary action. The action is optional but preferred: an empty
/// screen should always offer the next step.
class ParadiseEmptyState extends StatelessWidget {
  const ParadiseEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;

  /// Optional one-line explanation under the title.
  final String? message;

  /// The single action (label + callback).
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: ParadiseSpacing.xl,
        vertical: ParadiseSpacing.xxl,
      ),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        border: Border.fromBorderSide(BorderSide(color: palette.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: palette.brandTint,
              borderRadius: const BorderRadius.all(Radius.circular(20)),
            ),
            child: Icon(
              icon,
              size: 30,
              color: palette.primary,
            ),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          Text(
            title,
            style: ParadiseTypography.heading(palette),
            textAlign: TextAlign.center,
          ),
          if (message != null) ...[
            const SizedBox(height: ParadiseSpacing.xs),
            Text(
              message!,
              style: ParadiseTypography.body(palette)
                  .copyWith(color: palette.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: ParadiseSpacing.lg),
            ParadiseButton(
              label: actionLabel!,
              onPressed: onAction,
            ),
          ],
        ],
      ),
    );
  }
}
