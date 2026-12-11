import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_motion.dart';
import 'package:paradise/ui/paradise_theme.dart';

// Paradise snackbars: one style for the whole app — dark text
// colour on a light surface (light theme) and vice versa, via the
// theme's SnackBarTheme. Use [showParadiseSnackBar] instead of
// calling `ScaffoldMessenger` directly so every message matches.
// Error snackbars use the danger soft fill with danger text.
//
// Feedback rule (UI-UX-Trigen "pulse to confirm"): a state change
// is never silent — a success snackbar pops in a check icon, an
// error snackbar an error icon, so the eye registers WHAT happened
// before reading the text.

/// Shows a Paradise snackbar. [isError] switches to the danger
/// styling. Returns the controller so the caller can hide it.
ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showParadiseSnackBar(
  BuildContext context,
  String message, {
  String? actionLabel,
  VoidCallback? onAction,
  bool isError = false,
  Duration duration = const Duration(seconds: 4),
}) {
  final palette = context.paradisePalette;
  final background = isError ? palette.dangerSoft : palette.textHeading;
  final foreground = isError ? palette.danger : palette.background;
  return ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Row(
        children: [
          ParadisePopIn(
            child: Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              size: 20,
              color: isError
                  ? palette.danger
                  // On the inverted dark surface the soft tone of
                  // the palette stays visible without shouting.
                  : palette.primarySoft,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: ParadiseTypography.body(
                palette,
              ).copyWith(color: foreground),
            ),
          ),
        ],
      ),
      backgroundColor: background,
      behavior: SnackBarBehavior.floating,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
      ),
      duration: duration,
      action: actionLabel != null && onAction != null
          ? SnackBarAction(
              label: actionLabel,
              textColor: isError ? palette.danger : palette.primary,
              onPressed: onAction,
            )
          : null,
    ),
  );
}
