import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_tokens.dart';

// Paradise glass icon button (R-329): a small translucent-white
// circular button that reads on ANY gradient card (the hero, the
// bank cards) — the reference puts the balance eye toggle and the
// refresh action on these discs.

/// A circular translucent-white icon button for gradient cards:
/// 32 dp disc, white icon, no border, 48 dp touch target. Reads on
/// every gradient because the translucent white never fights the
/// card colour.
class ParadiseGlassIconButton extends StatelessWidget {
  const ParadiseGlassIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.semanticLabel,
  });

  final IconData icon;
  final VoidCallback? onTap;

  /// Optional tooltip / semantics label.
  final String? tooltip;
  final String? semanticLabel;

  static const double _disc = 32;

  @override
  Widget build(BuildContext context) {
    final button = InkResponse(
      onTap: onTap,
      radius: ParadiseTargets.min / 2,
      child: Semantics(
        button: true,
        label: semanticLabel ?? tooltip,
        child: Container(
          width: _disc,
          height: _disc,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.fromBorderSide(
              BorderSide(color: Colors.white.withValues(alpha: 0.18)),
            ),
          ),
          child: Icon(
            icon,
            size: ParadiseIconSizes.sm,
            color: Colors.white,
          ),
        ),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}
