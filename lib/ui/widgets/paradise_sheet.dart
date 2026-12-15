import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise bottom sheet: one sheet style for the whole app —
// rounded top corners (24 px), a drag handle,
// an optional title, and a scrollable body. Use
// [showParadiseSheet] instead of calling `showModalBottomSheet`
// directly so every sheet matches.

/// Shows a Paradise bottom sheet and returns its result.
///
/// Motion (R-264): the sheet animates over [ParadiseMotion.standard]
/// in and out, and renders instantly when the user disables
/// animations — Material's defaults never read
/// `MediaQuery.disableAnimations`, so the route style is set
/// explicitly here.
Future<T?> showParadiseSheet<T>({
  required BuildContext context,
  required Widget child,
  String? title,
  bool isDismissible = true,
  bool enableDrag = true,
}) {
  final disabled = MediaQuery.of(context).disableAnimations;
  return showModalBottomSheet<T>(
    context: context,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 640),
    backgroundColor: Colors.transparent,
    sheetAnimationStyle: disabled
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: ParadiseMotion.standard,
            reverseDuration: ParadiseMotion.standard,
          ),
    builder: (context) => ParadiseSheet(title: title, child: child),
  );
}

/// A Paradise bottom sheet body.
class ParadiseSheet extends StatelessWidget {
  const ParadiseSheet({super.key, required this.child, this.title});

  final Widget child;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(ParadiseRadii.sheet),
        ),
        boxShadow: ParadiseElevation.strong,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: ParadiseSpacing.sm),
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: palette.surface3,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(ParadiseRadii.full),
                      ),
                    ),
                  ),
                ),
                if (title != null) ...[
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: ParadiseSpacing.lg,
                      end: ParadiseSpacing.lg,
                      top: ParadiseSpacing.md,
                    ),
                    child: Text(
                      title!,
                      style: ParadiseTypography.title(palette)
                          .copyWith(fontSize: 17),
                      textAlign: TextAlign.start,
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.all(ParadiseSpacing.lg),
                  child: child,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
