import 'package:flutter/material.dart';

// Paradise design tokens — R-207 (2026-11-25), from
// rasoolkhcrm/Paradise src/styles/index.css.
//
// The colour story is ONE family in both themes: deep EMERALD +
// antique GOLD (the golden-palm identity) over green-tinted
// warm-stone neutrals. There is NO blue in this palette.
//
// LIGHT TOKENS: copied verbatim from the `:root` block of
// index.css (the values below the comment "Paradise design
// tokens — R-207").
//
// DARK TOKENS: the dark block of index.css sits past the 8,000
// character limit of the file reader used for this port, so the
// exact dark hex values were NOT retrieved. The dark colours here
// are APPROXIMATIONS from the R-207 prose in index.css — "deep
// forest-ink surfaces (never blue-black, never brown), warm
// near-white text, a light emerald key colour with deep forest
// text (the inversion pattern)". Verify them against the `.dark`
// block of src/styles/index.css before shipping a dark build.
// They are marked with a comment at each use site below.
//
// Shape: M3 Expressive corner scale (R-197, untouched by R-207).
// Card radius is 14 px (0.875rem) at every viewport. Cards cast
// NO shadow — surface on canvas + the hairline border is the
// separation.
//
// Financial direction is FIXED app-wide: money in / received =
// success green, money out / owed / overdue = danger red, pending
// = warning amber. No page may re-map them.
//
// Typography: the Paradise font is Dastkhat (variable font,
// src/styles/fonts/Dastkhat-Variable.woff2). The font FILE is not
// part of this bundle — add it to pubspec.yaml assets and set
// [ParadiseTypography.fontFamily] to 'Dastkhat' when it is present;
// until then the platform default font renders.

class ParadiseColors {
  const ParadiseColors._();

  // --bg / --surface / --surface-raised / --surface-2 / --surface-3
  static const Color background = Color(0xFFF3F1EA);
  static const Color surface = Color(0xFFFAF9F4);
  static const Color surfaceRaised = Color(0xFFFFFFFF);
  static const Color surface2 = Color(0xFFEBE8DD);
  static const Color surface3 = Color(0xFFDCD8C8);

  // --border (rgba(24,32,27,.10)) / --border-strong
  static const Color border = Color(0x1A18201B);
  static const Color borderStrong = Color(0xFF6B7263);

  // --text-heading / --text / --text-2 / --text-3
  static const Color textHeading = Color(0xFF141B16);
  static const Color text = Color(0xFF232B26);
  static const Color textSecondary = Color(0xFF4F5A4C);
  static const Color textTertiary = Color(0xFF525E4C);

  // --primary / --primary-hover / --primary-text / --primary-soft
  static const Color primary = Color(0xFF0A5C40);
  static const Color primaryHover = Color(0xFF0C6E4C);
  static const Color onPrimary = Color(0xFFFFFFFF);
  static const Color primarySoft = Color(0xFFD9EADF);

  // --brand-deep / --brand-gold (fixed icon identity, theme-independent)
  static const Color brandDeep = Color(0xFF052A1E);
  static const Color brandGold = Color(0xFFD9A93C);

  // --hero-from / --hero-to (fixed brand card gradient, both themes)
  static const Color heroFrom = Color(0xFF0D6E4B);
  static const Color heroTo = Color(0xFF032A1D);

  // --gold / --gold-soft (highlights and brand moments only)
  static const Color gold = Color(0xFF9A7B14);
  static const Color goldSoft = Color(0xFFF1E7CB);

  // --success / --success-soft / --danger / --danger-soft /
  // --warning / --warning-soft (financial direction, fixed)
  static const Color success = Color(0xFF22713F);
  static const Color successSoft = Color(0xFFDCEBD8);
  static const Color danger = Color(0xFFB3372C);
  static const Color dangerSoft = Color(0xFFF8E2DC);
  static const Color onDanger = Color(0xFFFFFFFF);
  static const Color warning = Color(0xFF85600A);
  static const Color warningSoft = Color(0xFFF3E9CB);
  static const Color onWarning = Color(0xFFFFFFFF);

  // Info is a deep TEAL in Paradise — this palette carries no blue.
  // Exact value lives in index.css past the retrieved range; use
  // the primary emerald until it is copied over (see README.md).
  static const Color info = Color(0xFF0A5C40);

  // --- Dark theme (APPROXIMATED from R-207 prose, NOT retrieved) ---
  // Deep forest-ink surfaces, warm near-white text, light emerald
  // key colour with deep forest text. Verify against the `.dark`
  // block of src/styles/index.css before shipping.
  static const Color darkBackground = Color(0xFF0E1512);
  static const Color darkSurface = Color(0xFF16211B);
  static const Color darkSurfaceRaised = Color(0xFF1D2B23);
  static const Color darkText = Color(0xFFF2F0E8);
  static const Color darkTextSecondary = Color(0xFFB9C2B2);
  static const Color darkPrimary = Color(0xFF7BC8A4);
  static const Color darkPrimarySoft = Color(0xFF1E3A2C);
}

/// Spacing scale (dp), matching the Paradise page padding rhythm:
/// page padding 16, card gap 12, section gaps 8/16/24.
class ParadiseSpacing {
  const ParadiseSpacing._();

  static const double hairline = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double pagePadding = 16;
  static const double cardGap = 12;
}

/// M3 Expressive corner scale (R-197): card radius 14 px at every
/// viewport; pills are fully round.
class ParadiseRadii {
  const ParadiseRadii._();

  static const double card = 14;
  static const double small = 8;
  static const double full = 999;
}

class ParadiseTypography {
  const ParadiseTypography._();

  /// The Paradise font. Set to 'Dastkhat' once the variable font
  /// file is added to the app assets; until then this is only a
  /// name and Flutter falls back to the platform font.
  static const String fontFamily = 'Dastkhat';

  static const TextStyle display = TextStyle(
    fontFamily: fontFamily,
    fontSize: 28,
    fontWeight: FontWeight.w700,
    color: ParadiseColors.textHeading,
  );
  static const TextStyle title = TextStyle(
    fontFamily: fontFamily,
    fontSize: 20,
    fontWeight: FontWeight.w700,
    color: ParadiseColors.textHeading,
  );
  static const TextStyle cardTitle = TextStyle(
    fontFamily: fontFamily,
    fontSize: 17,
    fontWeight: FontWeight.w700,
    color: ParadiseColors.text,
  );
  static const TextStyle body = TextStyle(
    fontFamily: fontFamily,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    color: ParadiseColors.text,
  );
  static const TextStyle label = TextStyle(
    fontFamily: fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    color: ParadiseColors.textSecondary,
  );
  static const TextStyle caption = TextStyle(
    fontFamily: fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.w400,
    color: ParadiseColors.textTertiary,
  );

  /// Heavy numeral for a balance (Paradise hero money lockup).
  static const TextStyle balanceLarge = TextStyle(
    fontFamily: fontFamily,
    fontSize: 24,
    fontWeight: FontWeight.w800,
    color: ParadiseColors.text,
  );

  /// Signed transaction amount (R-093): heavy 20 px numeral.
  static const TextStyle balanceSmall = TextStyle(
    fontFamily: fontFamily,
    fontSize: 20,
    fontWeight: FontWeight.w800,
    color: ParadiseColors.text,
  );
}

/// The Paradise light theme, built from the tokens above. Cards cast
/// no shadow; the hairline border is the separation (R-207).
ThemeData paradiseLightTheme() {
  const scheme = ColorScheme.light(
    primary: ParadiseColors.primary,
    onPrimary: ParadiseColors.onPrimary,
    surface: ParadiseColors.surface,
    onSurface: ParadiseColors.text,
    error: ParadiseColors.danger,
    onError: ParadiseColors.onDanger,
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: ParadiseColors.background,
    fontFamily: ParadiseTypography.fontFamily,
    textTheme: const TextTheme(
      displayLarge: ParadiseTypography.display,
      titleLarge: ParadiseTypography.title,
      titleMedium: ParadiseTypography.cardTitle,
      bodyMedium: ParadiseTypography.body,
      labelMedium: ParadiseTypography.label,
      bodySmall: ParadiseTypography.caption,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: ParadiseColors.background,
      foregroundColor: ParadiseColors.textHeading,
      elevation: 0,
      centerTitle: true,
    ),
    cardTheme: const CardThemeData(
      color: ParadiseColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.card)),
        side: BorderSide(color: ParadiseColors.border),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ParadiseColors.primary,
        foregroundColor: ParadiseColors.onPrimary,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.full)),
        ),
      ),
    ),
  );
}
