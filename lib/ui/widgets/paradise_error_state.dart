import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

// Paradise error state: centred danger icon + one message line +
// one retry action. Use wherever a load can fail instead of
// leaving a spinner or a blank screen. The message must say what
// failed in plain words, never an exception string.

/// Error state with a retry button.
class ParadiseErrorState extends StatelessWidget {
  const ParadiseErrorState({
    super.key,
    required this.message,
    this.title,
    this.retryLabel,
    this.onRetry,
  });

  /// What went wrong, in one plain line.
  final String message;

  /// Optional title above the message.
  final String? title;

  /// Retry button label; defaults to the Persian "تلاش دوباره".
  final String? retryLabel;

  /// Retry callback. Null hides the button.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 64,
          height: 64,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: palette.dangerSoft,
            borderRadius: const BorderRadius.all(Radius.circular(20)),
          ),
          child: Icon(
            Icons.error_outline,
            size: 30,
            color: palette.danger,
          ),
        ),
        const SizedBox(height: ParadiseSpacing.md),
        if (title != null) ...[
          Text(
            title!,
            style: ParadiseTypography.heading(palette),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: ParadiseSpacing.sm),
        ],
        Text(
          message,
          style: ParadiseTypography.body(palette)
              .copyWith(color: palette.textSecondary),
          textAlign: TextAlign.center,
        ),
        if (onRetry != null) ...[
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseButton(
            label: retryLabel ?? 'تلاش دوباره',
            onPressed: onRetry,
            variant: ParadiseButtonVariant.secondary,
            icon: Icons.refresh_outlined,
          ),
        ],
      ],
    );
  }
}
