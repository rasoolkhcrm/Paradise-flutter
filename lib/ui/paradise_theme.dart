import 'package:flutter/material.dart';

// Paradise design tokens — R-207 (2026-11-25), re-based to the
// flutter_reference design language by R-329 (2026-12-12): warm
// PAPER canvas, CREAM surfaces, 1 px hairlines, deep PINE primary,
// muted GOLD and clay red ONLY for outgoing money and destructive
// actions. The colour story stays ONE family in both themes and
// carries NO blue.
//
// LIGHT TOKENS: the R-329 reference ramp (paper/cream/line +
// pine/gold/clay, mirrored from the flutter_reference palette).
// Text-grade gold (#7A5F0E family) stays darker than the
// decorative gold500 so it keeps WCAG AA on cream.
//
// DARK TOKENS: the deep forest-ink family from the old app
// (Phase 7) — already the pine family; kept unchanged by the
// R-329 owner answer (both themes stay, 2026-12-12).
//
// Shape: R-329 corner scale — card radius 24, hero 28, bank 26.
// Cards cast NO shadow — surface on canvas + the hairline border
// is the separation; only the hero and bank cards lift.
//
// Financial direction is FIXED app-wide: money in / received =
// success green, money out / owed / overdue = danger red, pending
// = warning amber. No page may re-map them.
//
// Typography: the Paradise font is Vazirmatn (bundled Regular +
// Bold, v33.003, OFL — see pubspec.yaml assets; owner order
// 2026-12-12: change the app font to Vazirmatn, replacing
// Dastkhat — legibility on the owner's phone came first).
//
// Theme use: widgets read colours through `context.paradisePalette`
// and text styles through `ParadiseTypography.<style>(palette)`,
// so both themes render correctly. [ParadiseColors] keeps the
// theme-independent constants (brand identity, hero gradient,
// bank card gradients) and the light values for reference.

class ParadiseColors {
  const ParadiseColors._();

  // --bg / --surface / --surface-raised / --surface-2 / --surface-3
  // R-329: warm paper canvas, cream surfaces, hairline-first.
  static const Color background = Color(0xFFF4F2EC);
  static const Color surface = Color(0xFFFBFAF6);
  static const Color surfaceRaised = Color(0xFFFFFFFF);
  static const Color surface2 = Color(0xFFEAEBDF);
  static const Color surface3 = Color(0xFFD8D5C6);

  // --border (1 px hairline #E4E1D6) / --border-strong
  static const Color border = Color(0xFFE4E1D6);
  static const Color borderStrong = Color(0xFF6D756C);

  // --text-heading / --text / --text-2 / --text-3
  static const Color textHeading = Color(0xFF15211B);
  static const Color text = Color(0xFF232B26);
  static const Color textSecondary = Color(0xFF4F5A4C);
  static const Color textTertiary = Color(0xFF6D756C);

  // --primary / --primary-hover / --primary-text / --primary-soft
  static const Color primary = Color(0xFF0E5B40);
  static const Color primaryHover = Color(0xFF14724F);
  static const Color onPrimary = Color(0xFFFFFFFF);
  static const Color primarySoft = Color(0xFFECF3EE);

  // --brand-deep / --brand-gold (fixed icon identity, theme-independent)
  static const Color brandDeep = Color(0xFF06231A);
  static const Color brandGold = Color(0xFFC9A24B);

  // --hero-from / --hero-mid / --hero-to (fixed brand card
  // gradient, both themes). R-329 fix for the prototype's washed
  // out hero: the Flutter app pins the real deep-pine ramp —
  // pine-600 -> pine-700 -> pine-950 — rich enough to read as
  // deep pine, dark enough for white text.
  static const Color heroFrom = Color(0xFF14724F);
  static const Color heroMid = Color(0xFF0E5B40);
  static const Color heroTo = Color(0xFF06231A);

  // R-329 reference ramp (flutter_reference palette): the exact
  // pine/gold/clay stops the prototype names, exposed as
  // constants so no redesign widget hardcodes a hex. Decorative
  // stops (gold500/gold600/clay600 for icons and fills); text
  // still uses the AA tokens above.
  static const Color pine950 = Color(0xFF06231A);
  static const Color pine900 = Color(0xFF0A3828);
  static const Color pine800 = Color(0xFF0D4A35);
  static const Color pine700 = Color(0xFF0E5B40);
  static const Color pine600 = Color(0xFF14724F);
  static const Color pine500 = Color(0xFF1D8A5F);
  static const Color pine100 = Color(0xFFDCEBE2);
  static const Color pine50 = Color(0xFFECF3EE);
  static const Color gold600 = Color(0xFFA9863A);
  static const Color gold500 = Color(0xFFC9A24B);
  static const Color gold400 = Color(0xFFDCBC66);
  static const Color gold100 = Color(0xFFF3EAD2);
  static const Color clay600 = Color(0xFFB23A2E);
  static const Color clay100 = Color(0xFFF7E3DF);

  // --gold / --gold-soft (highlights and brand moments only).
  // Text-grade gold stays the darker AA family (#7A5F0E measures
  // 5.8:1 on cream, 5.05:1 on gold-100); the decorative golds
  // (gold500/gold600 above) are for icons and fills, not text.
  // See docs/UI_AUDIT.md and docs/DESIGN_SYSTEM.md.
  static const Color gold = Color(0xFF7A5F0E);
  static const Color goldSoft = Color(0xFFF3EAD2);

  // --success / --success-soft / --danger / --danger-soft /
  // --warning / --warning-soft (financial direction, fixed)
  static const Color success = Color(0xFF14724F);
  static const Color successSoft = Color(0xFFECF3EE);
  static const Color danger = Color(0xFFB23A2E);
  static const Color dangerSoft = Color(0xFFF7E3DF);
  static const Color onDanger = Color(0xFFFFFFFF);
  static const Color warning = Color(0xFF85600A);
  static const Color warningSoft = Color(0xFFF3EAD2);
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

  /// The fixed brand hero gradient (R-329: pine-600 -> pine-700
  /// -> pine-950, physical top-right to bottom-left — the lighter
  /// pine sits at the reading start in RTL, like the reference).
  static const LinearGradient paradiseHeroGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [heroFrom, heroMid, heroTo],
  );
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

/// Spacing scale (dp), matching the R-329 reference rhythm:
/// page padding 20, card gap 12, section gaps 8/16/24.
class ParadiseSpacing {
  const ParadiseSpacing._();

  static const double hairline = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double pagePadding = 20;
  static const double cardGap = 12;

  /// Gap between page sections (R-329: the reference's 24 px
  /// section rhythm — same value as [xl], named for intent).
  static const double section = 24;

  /// Extra bottom padding for scrollable lists under a floating
  /// action button (R-209): the 56 dp FAB plus its margin clears
  /// the last list item instead of covering it.
  static const double fabClearance = 88;
}

/// R-329 corner scale (from the flutter_reference radii): card
/// radius 24, hero 28, bank card 26; pills are fully round.
///
/// Nested corners follow the UI-UX-Trigen rule: inner radius =
/// outer radius − edge gap (border + padding). A surface sitting
/// inside a 24 dp card with 8 dp of breathing room takes
/// [inner] (16) — equal radii on nested elements pinch the inner
/// corner; a random radius breaks the harmony.
class ParadiseRadii {
  const ParadiseRadii._();

  static const double card = 24;

  /// The brand hero card (the one elevated card per screen).
  static const double hero = 28;

  /// A bank brand card in the Assets carousel.
  static const double bank = 26;

  /// Inner surface inside a card (Trigen nested-corner rule):
  /// card (24) − typical 8 dp gap.
  static const double inner = 16;
  static const double small = 8;
  static const double full = 999;
}

class ParadiseTypography {
  const ParadiseTypography._();

  /// The Paradise font (Vazirmatn, bundled — see pubspec.yaml).
  static const String fontFamily = 'Vazirmatn';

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
  /// R-329: tabular figures so money columns align (typography-
  /// only styling — formatting itself lives in
  /// lib/ui/paradise_format.dart and is never changed here).
  static TextStyle moneyLarge(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 24,
        height: 1.3,
        fontWeight: FontWeight.w800,
        color: p.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// Signed transaction amount (R-093): heavy 20 px numeral,
  /// tabular figures (R-329).
  static TextStyle money(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 20,
        height: 1.3,
        fontWeight: FontWeight.w800,
        color: p.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// Heavy numeral for a balance (Paradise hero money lockup).
  static TextStyle balanceLarge(ParadisePalette p) => moneyLarge(p);

  /// Signed transaction amount (R-093): heavy 20 px numeral.
  static TextStyle balanceSmall(ParadisePalette p) => money(p);
}

/// Builds a Paradise [ThemeData] from one palette. Cards cast no
/// shadow; the hairline border is the separation (R-207, kept by
/// R-329). Inputs are pills with a hairline border (R-329).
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
  final pillRadius = BorderRadius.circular(ParadiseRadii.full);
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
    // R-329: chips are stadium pills, solid pine when selected,
    // cream with a hairline otherwise, no checkmark noise.
    chipTheme: ChipThemeData(
      showCheckmark: false,
      backgroundColor: p.surface,
      selectedColor: p.primary,
      side: BorderSide(color: p.border),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 12,
        color: p.textSecondary,
      ),
      secondaryLabelStyle: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 12,
        color: p.onPrimary,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.primary,
        foregroundColor: p.onPrimary,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(ParadiseRadii.full)),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: ParadiseSpacing.xl,
          vertical: ParadiseSpacing.lg,
        ),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 14,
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
    dividerTheme: DividerThemeData(
      color: p.border,
      thickness: 1,
      space: 1,
    ),
    // R-329: pill search/text fields — hairline enabled border,
    // pine focused ring.
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 18,
        vertical: 14,
      ),
      border: OutlineInputBorder(
        borderRadius: pillRadius,
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: pillRadius,
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: pillRadius,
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
