import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';

// Paradise money text. The money rule never changes: amounts are
// stored as integer Rial (1 Toman = 10 Rial) and displayed in
// Toman, truncated toward zero via [formatToman] — never rounded.
// Direction is told by the explicit +/- sign AND colour, never by
// colour alone (in = up green, out = down red, fixed).
//
// R-332 sign placement: the text renders in the ambient (RTL)
// direction, so the sign sits adjacent to the number on its
// reading-start side — "۹۹٬۰۰۰−" / "۳۲٬۰۰۰+" on screen, exactly
// like the approved prototype — and the unit word follows the
// amount. Forcing LTR here put the sign on the wrong side.

/// Signed money text: an explicit +/- sign plus the Toman
/// display. Green for money in, red for money out (financial
/// direction is fixed in Paradise). [showSign] hides the sign
/// (for balances); [withUnit] appends "تومان".
class ParadiseMoneyText extends StatelessWidget {
  const ParadiseMoneyText({
    super.key,
    required this.amountRial,
    this.style,
    this.showSign = true,
    this.withUnit = false,
  });

  /// Signed Rial amount.
  final int amountRial;
  final TextStyle? style;

  /// Show the explicit +/− sign. Default true.
  final bool showSign;

  /// Append the unit word ("تومان"). Default false.
  final bool withUnit;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    // Sign and colour follow the TRUNCATED Toman value, not the
    // raw Rial: a sub-Toman negative (e.g. -5 Rial) truncates to 0
    // and displays as plain "۰" with no sign, the same rule as
    // [formatToman] (see lib/ui/paradise_format.dart).
    final wholeToman = amountRial ~/ 10;
    final Color color;
    final String sign;
    if (wholeToman == 0) {
      color = palette.text;
      sign = '';
    } else if (wholeToman < 0) {
      color = palette.danger;
      sign = '−';
    } else {
      color = palette.success;
      sign = '+';
    }
    final value = withUnit
        ? formatTomanWithUnit(amountRial.abs())
        : formatToman(amountRial.abs());
    final text = showSign ? '$sign$value' : value;
    // Vazirmatn runs wider than the old Dastkhat, and at 360 px
    // the 20 px money line no longer fit beside the icon tile and
    // the delete button — the unit word ellipsized to «ت…» (R-331
    // screenshot round). A constrained width now SHRINKS the
    // whole line (FittedBox.scaleDown) instead of truncating it:
    // the full amount always renders, a little smaller at worst.
    // Alignment resolves against the AMBIENT directionality, so a
    // money text in an RTL column keeps its right edge.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        text,
        style: (style ?? ParadiseTypography.money(palette)).copyWith(
          color: color,
        ),
        maxLines: 1,
      ),
    );
  }
}

/// Unsigned balance text: the Toman display with the unit word
/// and no sign, in the body colour. Use for balances and totals,
/// where the sign would be wrong.
class ParadiseBalanceText extends StatelessWidget {
  const ParadiseBalanceText({
    super.key,
    required this.amountRial,
    this.style,
  });

  /// Rial amount (sign ignored for display; balances are shown
  /// unsigned — a negative balance still shows its sign through
  /// [formatToman], which keeps the minus for real negatives).
  final int amountRial;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    // Same scale-down rule as ParadiseMoneyText (R-331): a
    // constrained width shrinks the whole line — the full amount
    // always renders, never «ت…».
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        formatTomanWithUnit(amountRial),
        style: (style ?? ParadiseTypography.moneyLarge(palette)).copyWith(
          color: palette.text,
        ),
        maxLines: 1,
      ),
    );
  }
}
