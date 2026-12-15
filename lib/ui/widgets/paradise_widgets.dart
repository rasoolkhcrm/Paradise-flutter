// Paradise shared widgets — barrel file.
//
// Every Paradise widget lives in its own file under
// lib/ui/widgets/ (see docs/DESIGN_SYSTEM.md). This file
// re-exports them all so existing pages keep importing one file,
// and keeps the two helpers that have no dedicated file:
// [ParadiseBanner] and [ParadisePrimaryButton] (the latter now
// delegates to [ParadiseButton]).
//
// New screens should import the component file they need (or
// lib/ui/paradise_ui.dart for everything) instead of adding to
// this file.

export 'package:paradise/ui/widgets/paradise_app_bar.dart';
export 'package:paradise/ui/widgets/paradise_badge.dart';
export 'package:paradise/ui/widgets/paradise_bottom_nav.dart';
export 'package:paradise/ui/widgets/paradise_button.dart';
export 'package:paradise/ui/widgets/paradise_card.dart';
export 'package:paradise/ui/widgets/paradise_cashflow_bars.dart';
export 'package:paradise/ui/widgets/paradise_chip.dart';
export 'package:paradise/ui/widgets/paradise_connectivity_dot.dart';
export 'package:paradise/ui/widgets/paradise_dialog.dart';
export 'package:paradise/ui/widgets/paradise_dirty_guard.dart';
export 'package:paradise/ui/widgets/paradise_donut.dart';
export 'package:paradise/ui/widgets/paradise_empty_state.dart';
export 'package:paradise/ui/widgets/paradise_error_state.dart';
export 'package:paradise/ui/widgets/paradise_filter_bar.dart';
export 'package:paradise/ui/widgets/paradise_glass_icon_button.dart';
export 'package:paradise/ui/widgets/paradise_icon_tile.dart';
export 'package:paradise/ui/widgets/paradise_list_group.dart';
export 'package:paradise/ui/widgets/paradise_money_text.dart';
export 'package:paradise/ui/widgets/paradise_page_chrome.dart';
export 'package:paradise/ui/widgets/paradise_pager_indicator.dart';
export 'package:paradise/ui/widgets/paradise_rate_card.dart';
export 'package:paradise/ui/widgets/paradise_search_field.dart';
export 'package:paradise/ui/widgets/paradise_segmented_tabs.dart';
export 'package:paradise/ui/widgets/paradise_section_header.dart';
export 'package:paradise/ui/widgets/paradise_sheet.dart';
export 'package:paradise/ui/widgets/paradise_skeleton.dart';
export 'package:paradise/ui/widgets/paradise_snackbar.dart';
export 'package:paradise/ui/widgets/paradise_stat_chip.dart';
export 'package:paradise/ui/widgets/paradise_text_field.dart';
export 'package:paradise/ui/widgets/paradise_transaction_row.dart';

import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_button.dart';

/// Warning / info banner strip.
class ParadiseBanner extends StatelessWidget {
  const ParadiseBanner({
    super.key,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.isWarning = true,
  });

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool isWarning;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    // R-332 action banner: white surface, warm gold-tint border
    // for warnings, brand-tint border for info; the icon sits in
    // its soft tinted circle.
    final background = palette.surface;
    final foreground = isWarning ? palette.warning : palette.primary;
    final iconBackground =
        isWarning ? palette.warningSoft : palette.primarySoft;
    return Container(
      padding: const EdgeInsets.all(ParadiseSpacing.md),
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        border: Border.fromBorderSide(
          BorderSide(
            color: isWarning
                ? (Theme.of(context).brightness == Brightness.dark
                    ? palette.goldSoft
                    : ParadiseColors.goldTintSoft)
                : palette.border,
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: iconBackground,
              shape: BoxShape.circle,
            ),
            child: Icon(
              isWarning ? Icons.warning_amber_outlined : Icons.info_outline,
              color: foreground,
              size: ParadiseIconSizes.md,
            ),
          ),
          const SizedBox(width: ParadiseSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: ParadiseTypography.body(palette),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: ParadiseSpacing.sm),
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}

/// Filled emerald pill button (primary action). Kept for existing
/// pages; new code should use [ParadiseButton] directly.
class ParadisePrimaryButton extends StatelessWidget {
  const ParadisePrimaryButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData? icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ParadiseButton(
      label: label,
      icon: icon,
      onPressed: onPressed,
      fullWidth: true,
    );
  }
}
