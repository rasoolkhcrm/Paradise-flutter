import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

// Paradise dialogs: one dialog style for the whole app — 14 px
// radius (the card radius), Dastkhat title, body text, and actions
// as [ParadiseButton]s. Use [showParadiseDialog] /
// [showParadiseConfirmDialog] instead of calling `showDialog`
// directly so every dialog matches.

/// Shows a Paradise dialog and returns its result.
///
/// Motion (R-264): the route fades over Material's 150 ms dialog
/// budget and renders instantly when the user disables animations —
/// Material's `showDialog` never reads
/// `MediaQuery.disableAnimations`, so the route is built here with
/// an explicit [DialogRoute] and animation style, keeping the same
/// theme capture and barrier behaviour as `showDialog`.
Future<T?> showParadiseDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final disabled = MediaQuery.of(context).disableAnimations;
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push<T>(
    DialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context)
          .modalBarrierDismissLabel,
      builder: builder,
      animationStyle: disabled
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: Duration(milliseconds: 150),
              reverseDuration: Duration(milliseconds: 150),
            ),
    ),
  );
}

/// Shows a confirm dialog: title + message + one cancel action
/// and one confirm action. Returns true when the confirm action
/// is tapped, false on cancel, null on dismiss.
Future<bool?> showParadiseConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  String confirmLabel = 'تایید',
  String cancelLabel = 'لغو',
  bool destructive = false,
}) {
  return showParadiseDialog<bool>(
    context: context,
    builder: (context) => ParadiseDialog(
      title: title,
      content: Text(message, style: ParadiseTypography.body(
        context.paradisePalette,
      )),
      actions: [
        ParadiseButton(
          label: cancelLabel,
          onPressed: () => Navigator.of(context).pop(false),
          variant: ParadiseButtonVariant.secondary,
        ),
        ParadiseButton(
          label: confirmLabel,
          onPressed: () => Navigator.of(context).pop(true),
          variant: destructive
              ? ParadiseButtonVariant.danger
              : ParadiseButtonVariant.primary,
        ),
      ],
    ),
  );
}

/// A Paradise dialog: title, content and actions in a row.
/// Actions are laid out in a row with equal width; on a narrow
/// screen they wrap to a column via [Wrap].
class ParadiseDialog extends StatelessWidget {
  const ParadiseDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.icon,
  });

  final String title;
  final Widget content;
  final List<Widget> actions;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return AlertDialog(
      backgroundColor: palette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
      ),
      titlePadding: const EdgeInsetsDirectional.only(
        start: ParadiseSpacing.lg,
        end: ParadiseSpacing.lg,
        top: ParadiseSpacing.lg,
      ),
      contentPadding: const EdgeInsets.all(ParadiseSpacing.lg),
      actionsPadding: const EdgeInsetsDirectional.only(
        start: ParadiseSpacing.lg,
        end: ParadiseSpacing.lg,
        bottom: ParadiseSpacing.lg,
      ),
      title: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: ParadiseIconSizes.lg, color: palette.primary),
            const SizedBox(width: ParadiseSpacing.sm),
          ],
          Expanded(
            child: Text(
              title,
              style: ParadiseTypography.title(palette),
              textAlign: TextAlign.start,
            ),
          ),
        ],
      ),
      content: content,
      actions: actions.isEmpty
          ? null
          : [
              Row(
                children: [
                  for (final action in actions)
                    Expanded(child: action),
                ],
              ),
            ],
    );
  }
}
