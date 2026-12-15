import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';

// Paradise badge: a small count pill (notification bell) or a
// dot. Counts above 99 show as "۹۹+" in Persian digits. The
// badge is decorative for sighted users but carries a semantic
// label for screen readers.

/// A count badge. Renders nothing when [count] is 0 (unless
/// [showZero] is true). [dot] renders a plain dot instead of a
/// number.
class ParadiseBadge extends StatelessWidget {
  const ParadiseBadge({
    super.key,
    required this.count,
    this.dot = false,
    this.showZero = false,
    this.semanticLabel,
  });

  final int count;
  final bool dot;
  final bool showZero;

  /// Screen-reader label; defaults to "$count unread".
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (count <= 0 && !showZero && !dot) {
      return const SizedBox.shrink();
    }
    final palette = context.paradisePalette;
    final label = semanticLabel == null
        ? toFaDigits('$count')
        : '$semanticLabel: ${toFaDigits('$count')}';
    if (dot) {
      return Semantics(
        label: label,
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: palette.danger,
            shape: BoxShape.circle,
          ),
        ),
      );
    }
    final text = count > 99 ? '۹۹+' : toFaDigits('$count');
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: Container(
          constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
          padding: const EdgeInsets.symmetric(
            horizontal: ParadiseSpacing.xs,
          ),
          decoration: BoxDecoration(
            color: palette.danger,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.full),
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            text,
            style: ParadiseTypography.caption(
              palette,
            ).copyWith(
              color: palette.onDanger,
              fontWeight: FontWeight.w700,
              fontSize: 10.5,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
