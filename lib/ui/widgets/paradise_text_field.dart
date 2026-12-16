import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

// Paradise text field. One input style for the whole app (R-332):
// 12 px control radius, line border, 1.5 dp brand border focused,
// 48 dp minimum height, label above the field (never only a
// placeholder), Persian digits accepted and converted to Latin
// before validation and storage (docs/PERSIAN_RTL.md).

/// Converts Persian (U+06F0–U+06F9) and Arabic-Indic (U+0660–
/// U+0669) digits in [text] to Latin digits.
String paradiseDigitsToLatin(String text) {
  const faDigits = '۰۱۲۳۴۵۶۷۸۹';
  const arDigits = '٠١٢٣٤٥٦٧٨٩';
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    final faIndex = faDigits.indexOf(ch);
    if (faIndex >= 0) {
      buffer.write(faIndex);
      continue;
    }
    final arIndex = arDigits.indexOf(ch);
    if (arIndex >= 0) {
      buffer.write(arIndex);
      continue;
    }
    buffer.write(ch);
  }
  return buffer.toString();
}

/// A [TextInputFormatter] that converts Persian/Arabic-Indic
/// digits to Latin digits as the user types.
class ParadiseDigitInputFormatter extends TextInputFormatter {
  const ParadiseDigitInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final converted = paradiseDigitsToLatin(newValue.text);
    if (converted == newValue.text) {
      return newValue;
    }
    return TextEditingValue(
      text: converted,
      selection: TextSelection.collapsed(offset: converted.length),
    );
  }
}

/// A Paradise text field.
class ParadiseTextField extends StatelessWidget {
  const ParadiseTextField({
    super.key,
    this.controller,
    this.label,
    this.hint,
    this.helperText,
    this.errorText,
    this.keyboardType,
    this.obscureText = false,
    this.readOnly = false,
    this.maxLines = 1,
    this.prefixIcon,
    this.suffixIcon,
    this.onChanged,
    this.onSubmitted,
    this.textInputAction,
    this.normalizeDigits = false,
    this.inputFormatters,
    this.semanticLabel,
    this.enabled = true,
    this.radius,
    this.filled = false,
  });

  final TextEditingController? controller;

  /// Label shown above the field (preferred over a bare hint).
  final String? label;
  final String? hint;

  /// Plain-language guidance under the field (R-368): what to
  /// type, with an example — never a bare label the owner has
  /// to guess at.
  final String? helperText;
  final String? errorText;
  final TextInputType? keyboardType;
  final bool obscureText;
  final bool readOnly;
  final int maxLines;
  final IconData? prefixIcon;
  final Widget? suffixIcon;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputAction? textInputAction;

  /// Convert Persian/Arabic-Indic digits to Latin as typed.
  final bool normalizeDigits;
  final List<TextInputFormatter>? inputFormatters;
  final String? semanticLabel;
  final bool enabled;

  /// Corner radius override (R-332 stage 6): the obligations
  /// search is the prototype's full pill (999). Null keeps the
  /// standard 12 px control radius everywhere else.
  final double? radius;

  /// Fill with the surface colour (the pill search sits white on
  /// the canvas, like a card). Off keeps the transparent field.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final formatters = <TextInputFormatter>[
      if (normalizeDigits) const ParadiseDigitInputFormatter(),
      ...?inputFormatters,
    ];
    final field = TextField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscureText,
      readOnly: readOnly,
      maxLines: maxLines,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      textInputAction: textInputAction,
      inputFormatters: formatters.isEmpty ? null : formatters,
      enabled: enabled,
      textAlign: TextAlign.start,
      style: ParadiseTypography.body(palette).copyWith(fontSize: 14),
      decoration: InputDecoration(
        // Null (not false) when unfilled, so the theme's own
        // input fill still applies everywhere else.
        filled: filled ? true : null,
        fillColor: filled ? palette.surface : null,
        labelText: label,
        hintText: hint,
        helperText: helperText,
        helperMaxLines: 2,
        errorText: errorText,
        // Field errors wrap to two lines instead of truncating
        // mid-sentence: the PIN lockout message ("…۳۰ ثانیه دیگر
        // دوباره تلاش کنید") was cut off at one line (see
        // docs/SCREENSHOT_REVIEW.md, F-008).
        errorMaxLines: 2,
        prefixIcon: prefixIcon == null
            ? null
            : Icon(
                prefixIcon,
                size: ParadiseIconSizes.md,
                color: palette.textTertiary,
              ),
        suffixIcon: suffixIcon,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: ParadiseSpacing.lg,
          vertical: ParadiseSpacing.md,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(radius ?? ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(radius ?? ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(radius ?? ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(radius ?? ParadiseRadii.control),
          ),
          borderSide: BorderSide(color: palette.danger, width: 1.5),
        ),
      ),
    );
    return Semantics(
      textField: true,
      label: semanticLabel ?? label ?? hint,
      child: field,
    );
  }
}
