import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

// Paradise section header: a heading plus an optional trailing
// action (label + callback). The action is a text button, never a
// bare icon, so its purpose is always readable.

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
                style: ParadiseTypography.title(palette),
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
          ParadiseTextButton(label: actionLabel!, onPressed: onAction),
      ],
    );
  }
}
