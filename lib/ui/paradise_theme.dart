import 'package:flutter/material.dart';

// Paradise design tokens — R-207 (2026-11-25), from
// rasoolkhcrm/Paradise src/styles/index.css (read-only reference).
//
// The colour story is ONE family in both themes: deep EMERALD +
// antique GOLD (the golden-palm identity) over green-tinted
// warm-stone neutrals. There is NO blue in this palette.
//
// LIGHT TOKENS: copied verbatim from the `:root` block of
// index.css.
//
// DARK TOKENS: copied verbatim from the `.dark` block of
// index.css on 2026-12-10 (Phase 7) — they are no longer
// approximations. Dark: deep forest-ink surfaces (never
// blue-black, never brown), warm near-white text, a light emerald
// key colour with deep forest text (the inversion pattern).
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
// Typography: the Paradise font is Dastkhat (bundled Regular +
// Bold, v1.220, OFL — see pubspec.yaml assets).
//
// Theme use: widgets read colours through `context.paradisePalette`
// and text styles through `ParadiseTypography.<style>(palette)`,
// so both themes render correctly. [ParadiseColors] keeps the
// theme-independent constants (brand identity, hero gradient,
// bank card gradients) and the light values for reference.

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

  // --gold / --gold-soft (highlights and brand moments only).
  // Light gold was #9A7B14 (3.82:1 on surface — fails WCAG AA
  // normal text); #7A5F0E keeps the antique-gold hue and measures
  // 5.74:1 on surface, 4.91:1 on goldSoft, 5.35:1 on background.
  // See docs/UI_AUDIT.md and docs/DESIGN_SYSTEM.md.
  static const Color gold = Color(0xFF7A5F0E);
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

  // --info / --info-soft: a deep TEAL — this palette carries no blue.
  static const Color info = Color(0xFF0E6B7A);
  static const Color infoSoft = Color(0xFFDCEEF0);

  // --- Dark theme (verbatim from the `.dark` block of index.css) ---
  static const Color darkBackground = Color(0xFF0C110D);
  static const Color darkSurface = Color(0xFF141A15);
  static const Color darkSurfaceRaised = Color(0xFF1B231C);
  static const Color darkSurface2 = Color(0xFF1B231C);
  static const Color darkSurface3 = Color(0xFF29312A);
  static const Color darkBorder = Color(0x1AE9F0E9);
  static const Color darkBorderStrong = Color(0xFF8E9C8A);
  static const Color darkTextHeading = Color(0xFFF1F5EE);
  static const Color darkText = Color(0xFFE4EAE0);
  static const Color darkTextSecondary = Color(0xFFA7B5A1);
  static const Color darkTextTertiary = Color(0xFF93A48E);
  static const Color darkPrimary = Color(0xFF79D2AC);
  static const Color darkPrimaryHover = Color(0xFF8FDCBB);
  static const Color darkOnPrimary = Color(0xFF052A1E);
  static const Color darkPrimarySoft = Color(0xFF17382A);
  static const Color darkGold = Color(0xFFE2BA55);
  static const Color darkGoldSoft = Color(0xFF2C2717);
  static const Color darkSuccess = Color(0xFF8CCFA5);
  static const Color darkSuccessSoft = Color(0xFF152A1E);
  static const Color darkDanger = Color(0xFFF0A794);
  static const Color darkDangerSoft = Color(0xFF322019);
  static const Color darkOnDanger = Color(0xFF171310);
  static const Color darkWarning = Color(0xFFE3C87E);
  static const Color darkWarningSoft = Color(0xFF2D2817);
  static const Color darkOnWarning = Color(0xFF171310);
  static const Color darkInfo = Color(0xFF8FC9D4);
  static const Color darkInfoSoft = Color(0xFF132529);
}

/// One full set of theme-dependent colours. [paradiseLightPalette]
/// and [paradiseDarkPalette] are the two instances; widgets read
/// the current one through `context.paradisePalette`.
class ParadisePalette {
  const ParadisePalette({
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.surface2,
    required this.surface3,
    required this.border,
    required this.borderStrong,
    required this.textHeading,
    required this.text,
    required this.textSecondary,
    required this.textTertiary,
    required this.primary,
    required this.primaryHover,
    required this.onPrimary,
    required this.primarySoft,
    required this.gold,
    required this.goldSoft,
    required this.success,
    required this.successSoft,
    required this.danger,
    required this.dangerSoft,
    required this.onDanger,
    required this.warning,
    required this.warningSoft,
    required this.onWarning,
    required this.info,
    required this.infoSoft,
  });

  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color surface2;
  final Color surface3;
  final Color border;
  final Color borderStrong;
  final Color textHeading;
  final Color text;
  final Color textSecondary;
  final Color textTertiary;
  final Color primary;
  final Color primaryHover;
  final Color onPrimary;
  final Color primarySoft;
  final Color gold;
  final Color goldSoft;
  final Color success;
  final Color successSoft;
  final Color danger;
  final Color dangerSoft;
  final Color onDanger;
  final Color warning;
  final Color warningSoft;
  final Color onWarning;
  final Color info;
  final Color infoSoft;
}

const ParadisePalette paradiseLightPalette = ParadisePalette(
  background: ParadiseColors.background,
  surface: ParadiseColors.surface,
  surfaceRaised: ParadiseColors.surfaceRaised,
  surface2: ParadiseColors.surface2,
  surface3: ParadiseColors.surface3,
  border: ParadiseColors.border,
  borderStrong: ParadiseColors.borderStrong,
  textHeading: ParadiseColors.textHeading,
  text: ParadiseColors.text,
  textSecondary: ParadiseColors.textSecondary,
  textTertiary: ParadiseColors.textTertiary,
  primary: ParadiseColors.primary,
  primaryHover: ParadiseColors.primaryHover,
  onPrimary: ParadiseColors.onPrimary,
  primarySoft: ParadiseColors.primarySoft,
  gold: ParadiseColors.gold,
  goldSoft: ParadiseColors.goldSoft,
  success: ParadiseColors.success,
  successSoft: ParadiseColors.successSoft,
  danger: ParadiseColors.danger,
  dangerSoft: ParadiseColors.dangerSoft,
  onDanger: ParadiseColors.onDanger,
  warning: ParadiseColors.warning,
  warningSoft: ParadiseColors.warningSoft,
  onWarning: ParadiseColors.onWarning,
  info: ParadiseColors.info,
  infoSoft: ParadiseColors.infoSoft,
);

const ParadisePalette paradiseDarkPalette = ParadisePalette(
  background: ParadiseColors.darkBackground,
  surface: ParadiseColors.darkSurface,
  surfaceRaised: ParadiseColors.darkSurfaceRaised,
  surface2: ParadiseColors.darkSurface2,
  surface3: ParadiseColors.darkSurface3,
  border: ParadiseColors.darkBorder,
  borderStrong: ParadiseColors.darkBorderStrong,
  textHeading: ParadiseColors.darkTextHeading,
  text: ParadiseColors.darkText,
  textSecondary: ParadiseColors.darkTextSecondary,
  textTertiary: ParadiseColors.darkTextTertiary,
  primary: ParadiseColors.darkPrimary,
  primaryHover: ParadiseColors.darkPrimaryHover,
  onPrimary: ParadiseColors.darkOnPrimary,
  primarySoft: ParadiseColors.darkPrimarySoft,
  gold: ParadiseColors.darkGold,
  goldSoft: ParadiseColors.darkGoldSoft,
  success: ParadiseColors.darkSuccess,
  successSoft: ParadiseColors.darkSuccessSoft,
  danger: ParadiseColors.darkDanger,
  dangerSoft: ParadiseColors.darkDangerSoft,
  onDanger: ParadiseColors.darkOnDanger,
  warning: ParadiseColors.darkWarning,
  warningSoft: ParadiseColors.darkWarningSoft,
  onWarning: ParadiseColors.darkOnWarning,
  info: ParadiseColors.darkInfo,
  infoSoft: ParadiseColors.darkInfoSoft,
);

extension ParadiseThemeContext on BuildContext {
  /// The colour palette for the theme this widget is built under.
  ParadisePalette get paradisePalette =>
      Theme.of(this).brightness == Brightness.dark
          ? paradiseDarkPalette
          : paradiseLightPalette;
}

/// Per-bank card gradient pairs (old R-206, verbatim from
/// index.css `--bank-<slug>-card-from/to`). Theme-independent like
/// the hero gradient — a bank card looks the same in light and
/// dark, white text on top (every from-stop measures >= 4.9:1
/// against white). Banks without a pair take the hero gradient.
/// Keys are the detector's English bank names; see
/// [bankCardGradient].
const Map<String, (Color, Color)> bankCardGradients = {
  'Tejarat': (Color(0xFF0B5FA5), Color(0xFF06355E)),
  'Melli': (Color(0xFF8E2434), Color(0xFF4E101D)),
  'Mellat': (Color(0xFFBC3A1E), Color(0xFF6E1D0B)),
  'Saderat': (Color(0xFF0B6E8C), Color(0xFF063F52)),
  'Pasargad': (Color(0xFF2E2A18), Color(0xFF100E08)),
  'Parsian': (Color(0xFF8C2F63), Color(0xFF4E1836)),
  'Saman': (Color(0xFF0F74B8), Color(0xFF084A78)),
  'Refah': (Color(0xFF6440B8), Color(0xFF37216E)),
  'Maskan': (Color(0xFFA05E14), Color(0xFF5F3607)),
  'Sepah': (Color(0xFF3A7320), Color(0xFF1D3D0E)),
  'Keshavarzi': (Color(0xFF0E7263), Color(0xFF063F36)),
  'Shahr': (Color(0xFFA92C50), Color(0xFF5F1730)),
};

/// The card gradient for a bank: its own brand pair when one is
/// defined (old R-206), else the hero gradient. Digital brands are
/// resolved to their parent bank first (old R-076: Blu to Saman,
/// Vipad to Pasargad, Bankino to Middle East), so a Blu card takes
/// Saman's blue while still showing the Blu name.
(Color, Color) bankCardGradient(String englishBankName) {
  final parent = parentBankName(englishBankName);
  final pair = bankCardGradients[parent] ?? bankCardGradients[englishBankName];
  return pair ?? (ParadiseColors.heroFrom, ParadiseColors.heroTo);
}

/// The parent bank of a digital brand (old R-076): BluBank belongs
/// to Saman, Vipad to Pasargad, Bankino to Middle East Bank. Other
/// banks are their own parent. The brand NAME is still shown on
/// the card; only the attribution (gradient, grouping) uses the
/// parent.
String parentBankName(String englishBankName) {
  switch (englishBankName) {
    case 'Blu':
      return 'Saman';
    case 'Vipad':
      return 'Pasargad';
    case 'Bankino':
      return 'Middle East';
    default:
      return englishBankName;
  }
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

  /// Extra bottom padding for scrollable lists under a floating
  /// action button (R-209): the 56 dp FAB plus its margin clears
  /// the last list item instead of covering it.
  static const double fabClearance = 88;
}

/// M3 Expressive corner scale (R-197): card radius 14 px at every
/// viewport; pills are fully round.
///
/// Nested corners follow the UI-UX-Trigen rule: inner radius =
/// outer radius − edge gap (border + padding). A surface sitting
/// inside a 14 dp card with 8 dp of breathing room takes
/// [inner] (8) — equal radii on nested elements pinch the inner
/// corner; a random radius breaks the harmony.
class ParadiseRadii {
  const ParadiseRadii._();

  static const double card = 14;

  /// Inner surface inside a card (Trigen nested-corner rule):
  /// card (14) − typical 6–8 dp gap.
  static const double inner = 8;
  static const double small = 8;
  static const double full = 999;
}

class ParadiseTypography {
  const ParadiseTypography._();

  /// The Paradise font (Dastkhat, bundled — see pubspec.yaml).
  static const String fontFamily = 'Dastkhat';

  /// Every style takes the palette so the same call renders the
  /// right colour in the light and the dark theme. Line heights
  /// follow docs/PERSIAN_RTL.md (about 1.6 for Persian body text);
  /// display and money lockups stay tighter. No letter spacing
  /// anywhere (Persian rule).
  static TextStyle display(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 28,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: p.textHeading,
      );
  static TextStyle title(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 20,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: p.textHeading,
      );

  /// Page/section heading between [title] and [cardTitle].
  static TextStyle heading(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 18,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: p.textHeading,
      );
  static TextStyle cardTitle(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 17,
        height: 1.5,
        fontWeight: FontWeight.w700,
        color: p.text,
      );
  static TextStyle body(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        // UI-UX-Trigen Persian rule: Persian reads one size smaller
        // than Latin — body stays at 16 dp so dense accounting rows
        // and paragraph text both stay comfortable.
        fontSize: 16,
        height: 1.6,
        fontWeight: FontWeight.w400,
        color: p.text,
      );
  static TextStyle label(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 13,
        height: 1.5,
        fontWeight: FontWeight.w600,
        color: p.textSecondary,
      );
  static TextStyle caption(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 12,
        height: 1.5,
        fontWeight: FontWeight.w400,
        color: p.textTertiary,
      );

  /// Heavy numeral for a balance (Paradise hero money lockup).
  static TextStyle moneyLarge(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 24,
        height: 1.3,
        fontWeight: FontWeight.w800,
        color: p.text,
      );

  /// Signed transaction amount (R-093): heavy 20 px numeral.
  static TextStyle money(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 20,
        height: 1.3,
        fontWeight: FontWeight.w800,
        color: p.text,
      );

  /// Heavy numeral for a balance (Paradise hero money lockup).
  static TextStyle balanceLarge(ParadisePalette p) => moneyLarge(p);

  /// Signed transaction amount (R-093): heavy 20 px numeral.
  static TextStyle balanceSmall(ParadisePalette p) => money(p);
}

/// Builds a Paradise [ThemeData] from one palette. Cards cast no
/// shadow; the hairline border is the separation (R-207).
ThemeData _paradiseTheme(ParadisePalette p, Brightness brightness) {
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.primary,
    onPrimary: p.onPrimary,
    secondary: p.primary,
    onSecondary: p.onPrimary,
    surface: p.surface,
    onSurface: p.text,
    error: p.danger,
    onError: p.onDanger,
  );
  return ThemeData(
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.background,
    fontFamily: ParadiseTypography.fontFamily,
    textTheme: TextTheme(
      displayLarge: ParadiseTypography.display(p),
      titleLarge: ParadiseTypography.title(p),
      headlineMedium: ParadiseTypography.heading(p),
      titleMedium: ParadiseTypography.cardTitle(p),
      bodyMedium: ParadiseTypography.body(p),
      labelMedium: ParadiseTypography.label(p),
      bodySmall: ParadiseTypography.caption(p),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.background,
      foregroundColor: p.textHeading,
      elevation: 0,
      centerTitle: true,
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        side: BorderSide(color: p.border),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.primary,
        foregroundColor: p.onPrimary,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.full)),
        ),
      ),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: p.surface,
      selectedItemColor: p.primary,
      unselectedItemColor: p.textTertiary,
      selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
      type: BottomNavigationBarType.fixed,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: p.primary,
      unselectedLabelColor: p.textSecondary,
      indicatorColor: p.primary,
    ),
    dividerTheme: DividerThemeData(color: p.border, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(
        borderSide: BorderSide(color: p.borderStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderSide: BorderSide(color: p.borderStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(color: p.primary, width: 2),
      ),
      labelStyle: TextStyle(color: p.textSecondary),
      hintStyle: TextStyle(color: p.textTertiary),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.textHeading,
      contentTextStyle: TextStyle(color: p.background),
    ),
  );
}

/// The Paradise light theme, built from the `:root` tokens (R-207).
ThemeData paradiseLightTheme() =>
    _paradiseTheme(paradiseLightPalette, Brightness.light);

/// The Paradise dark theme, built from the verbatim `.dark` tokens
/// (R-207), verified against the old app's index.css in Phase 7.
ThemeData paradiseDarkTheme() =>
    _paradiseTheme(paradiseDarkPalette, Brightness.dark);
