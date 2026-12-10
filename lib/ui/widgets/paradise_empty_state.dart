import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

// Paradise empty and error states. Both are the same shape:
// centred icon + one line of text + one action. An empty list and
// a failed load must never look like a bare spinner or a blank
// screen.

/// Empty state: centred icon + one title line (+ optional
/// message) + one action button. The action is optional but
/// preferred: an empty screen should always offer the next step.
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
  final String? message;

  /// The single action (label + callback).
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: ParadiseIconSizes.xl, color: palette.textTertiary),
        const SizedBox(height: ParadiseSpacing.md),
        Text(
          title,
          style: ParadiseTypography.cardTitle(palette),
          textAlign: TextAlign.center,
        ),
        if (message != null) ...[
          const SizedBox(height: ParadiseSpacing.sm),
          Text(
            message!,
            style: ParadiseTypography.body(palette),
            textAlign: TextAlign.center,
          ),
        ],
        if (actionLabel != null && onAction != null) ...[
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseButton(
            label: actionLabel!,
            onPressed: onAction,
            variant: ParadiseButtonVariant.secondary,
          ),
        ],
      ],
    );
  }
}
