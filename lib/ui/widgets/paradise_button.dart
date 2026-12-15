import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise buttons. One widget, three variants; loading and
// disabled are states, not separate widgets. A null [onPressed]
// disables the button. Buttons are at least 48 dp tall and use
// the control radius from the theme.

/// The button variant (R-332 prototype .btn): `primary` is the
/// brand filled button, `secondary` the brand-soft fill,
/// `outline` a surface button with a line border, `danger` the
/// filled red button for destructive actions.
enum ParadiseButtonVariant { primary, secondary, outline, danger }

/// A Paradise button: 12 px control radius, Vazirmatn label, optional
/// leading icon, optional loading spinner in place of the icon.
/// [fullWidth] stretches the button to the available width (the
/// default for primary actions in forms).
class ParadiseButton extends StatelessWidget {
  const ParadiseButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = ParadiseButtonVariant.primary,
    this.icon,
    this.loading = false,
    this.fullWidth = false,
    this.semanticLabel,
  });

  final String label;

  /// Null disables the button.
  final VoidCallback? onPressed;
  final ParadiseButtonVariant variant;
  final IconData? icon;

  /// While true the button shows a spinner and ignores taps.
  final bool loading;
  final bool fullWidth;

  /// Screen-reader label; defaults to [label].
  final String? semanticLabel;

  bool get _disabled => onPressed == null || loading;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final (background, foreground) = switch (variant) {
      ParadiseButtonVariant.primary => (palette.primary, palette.onPrimary),
      ParadiseButtonVariant.secondary => (
          palette.primarySoft,
          palette.primary,
        ),
      ParadiseButtonVariant.outline => (palette.surface, palette.text),
      ParadiseButtonVariant.danger => (palette.danger, palette.onDanger),
    };
    final button = SizedBox(
      height: ParadiseTargets.min,
      child: FilledButton.icon(
        onPressed: _disabled ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: background,
          foregroundColor: foreground,
          disabledBackgroundColor: palette.surface2,
          // P-11 (screenshot review V2): the disabled foreground
          // must stay readable on surface2 in both themes —
          // textTertiary was barely readable in dark, and the
          // label below hard-coded the enabled (white) foreground,
          // so a disabled primary button showed white text on a
          // pale surface. textSecondary reads on surface2 in both
          // themes and still reads as disabled.
          disabledForegroundColor: palette.textSecondary,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.control),
            ),
            side: variant == ParadiseButtonVariant.outline
                ? BorderSide(color: palette.border, width: 1.5)
                : BorderSide.none,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18),
        ),
        icon: loading
            ? SizedBox(
                width: ParadiseIconSizes.md,
                height: ParadiseIconSizes.md,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: foreground,
                ),
              )
            : icon == null
                ? const SizedBox.shrink()
                : Icon(icon, size: ParadiseIconSizes.md),
        label: Text(
          label,
          style: ParadiseTypography.label(palette).copyWith(
            // P-11: the label must NOT hard-code the enabled
            // foreground — that painted white text on the pale
            // disabled surface. Disabled, the label takes the
            // same readable textSecondary the button's disabled
            // foreground uses.
            color: _disabled ? palette.textSecondary : foreground,
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
    final labelled = MergeSemantics(
      child: Semantics(
        button: true,
        enabled: !_disabled,
        label: semanticLabel ?? label,
        child: button,
      ),
    );
    if (!fullWidth) {
      return labelled;
    }
    return SizedBox(width: double.infinity, child: labelled);
  }
}

/// A Paradise text button (no fill): secondary actions inside
/// cards, banners and dialogs. Null [onPressed] disables it.
class ParadiseTextButton extends StatelessWidget {
  const ParadiseTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.danger = false,
    this.semanticLabel,
  });

  final String label;
  final VoidCallback? onPressed;

  /// Danger styling for destructive text actions.
  final bool danger;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: semanticLabel ?? label,
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: danger ? palette.danger : palette.primary,
            minimumSize: const Size(
              ParadiseTargets.min,
              ParadiseTargets.min,
            ),
          ),
          child: Text(label),
        ),
      ),
    );
  }
}

/// A 48 dp icon-only button with a required semantic label.
/// Icon-only buttons must always carry a label: use [tooltip] for
/// the visible long-press hint and [semanticLabel] for the screen
/// reader (defaults to [tooltip]).
class ParadiseIconButton extends StatelessWidget {
  const ParadiseIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.tooltip,
    this.semanticLabel,
    this.color,
  });

  final IconData icon;
  final VoidCallback? onPressed;

  /// Visible long-press hint; also the default semantic label.
  final String tooltip;
  final String? semanticLabel;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: semanticLabel ?? tooltip,
        child: IconButton(
          icon: Icon(icon, size: ParadiseIconSizes.lg),
          onPressed: onPressed,
          tooltip: tooltip,
          color: color ?? context.paradisePalette.textSecondary,
          constraints: const BoxConstraints.tightFor(
            width: ParadiseTargets.min,
            height: ParadiseTargets.min,
          ),
        ),
      ),
    );
  }
}

/// No forward chevron exists in this design system any more
/// (R-249, D-048): the owner disliked the arrow/triangle mark next
/// to tabs and rows, so it was removed from the whole app.
/// Tappable cards need no arrow affordance — the card itself is
/// the affordance. Do not reintroduce a chevron icon anywhere.
