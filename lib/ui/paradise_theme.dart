import 'package:flutter/material.dart';

// Paradise design tokens — R-332 (2026-12-12), stage 1 of the
// owner-approved full UI/UX redesign matching the approved
// prototype. The light palette is the prototype's exact token set:
// a cool green-grey canvas, white surfaces, ink text, ONE dark
// green brand accent (primary action + active state only), and the
// fixed financial direction colours. No large green blocks except
// the design's dark hero / rate surfaces.
//
// DARK TOKENS: the prototype is light-only, so the dark palette is
// derived from the same family — deep green-charcoal background,
// raised green-charcoal surface, light ink, the brand brightened
// to the prototype's bright-on-dark green for contrast, and
// up/down/warn lifted until readable on dark. The hero, rate and
// bank gradients are theme-independent and unchanged in dark.
//
// Shape: card radius 16, control radius 12, pill 999, bottom-sheet
// top corners 24. Most cards are flat with a 1 px line border;
// shadows are minimal and soft (see paradise_tokens.dart).
//
// Financial direction is FIXED app-wide: money in / received =
// up green, money out / owed / overdue = down red, pending =
// warning amber. No page may re-map them.
//
// Typography: Vazirmatn (bundled Regular + Bold). Real hierarchy —
// caption ~11.5, secondary ~12.5, body ~13.5, section title ~16,
// page title ~20, hero number ~30.5. Not everything large and bold.
//
// Theme use: widgets read colours through `context.paradisePalette`
// and text styles through `ParadiseTypography.<style>(palette)`,
// so both themes render correctly. [ParadiseColors] keeps the
// theme-independent constants (brand identity, gradients, chart
// colours) and the light values for reference.

class ParadiseColors {
  const ParadiseColors._();

  // --bg / --surface / raised / track / grab (prototype tokens).
  static const Color background = Color(0xFFF4F6F5);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceRaised = Color(0xFFFFFFFF);

  /// Segmented-control track / inset fill (prototype .seg #E9EDEA).
  static const Color surface2 = Color(0xFFE9EDEA);

  /// Stronger inset fill (sheet grab handle family #D5DDD8).
  static const Color surface3 = Color(0xFFD5DDD8);

  // --line / --line-soft / strong border (faint).
  static const Color border = Color(0xFFE2E8E4);
  static const Color borderSoft = Color(0xFFEDF1EE);
  static const Color borderStrong = Color(0xFF93A198);

  // --ink / --muted / --faint (audit F-41 contrast): muted
  // measures 5.24:1 on --bg and 4.81:1 on the segmented track;
  // faint, which readable captions use, measures 5.34:1 on --bg
  // and 4.90:1 on the track. Both clear AA 4.5:1 for small text.
  static const Color ink = Color(0xFF17201C);
  static const Color muted = Color(0xFF5C6A62);

  /// Muted darkened one step for readable small text on the
  /// canvas: exact muted measures 4.39:1 on --bg (below AA for
  /// 11.5 px captions); this step keeps AA everywhere while
  /// staying in the same family. [muted] itself stays the token
  /// for larger secondary text and icons.
  static const Color mutedStrong = Color(0xFF5C6A62);
  static const Color faint = Color(0xFF5A6960);
  static const Color textHeading = ink;
  static const Color text = ink;
  static const Color textSecondary = muted;
  static const Color textTertiary = faint;

  // --brand / --brand-deep / --brand-soft / --brand-tint: the ONE
  // accent. Dark green is for the primary action and the active
  // state only.
  static const Color brand = Color(0xFF0C5A41);
  static const Color brandDeep = Color(0xFF08452F);
  static const Color brandSoft = Color(0xFFE4F0EA);
  static const Color brandTint = Color(0xFFF0F6F2);
  static const Color primary = brand;

  /// Pressed/hover step toward the FAB gradient's bright stop.
  static const Color primaryHover = Color(0xFF117A57);
  static const Color onPrimary = Color(0xFFFFFFFF);
  static const Color primarySoft = brandSoft;

  // --up / --down / --danger-soft / --warn / --warn-soft
  // (financial direction, fixed app-wide).
  static const Color up = Color(0xFF0C7A4D);
  static const Color down = Color(0xFFB42318);
  static const Color success = up;
  static const Color successSoft = brandSoft;
  static const Color danger = down;
  static const Color dangerSoft = Color(0xFFFDF0EF);
  static const Color onDanger = Color(0xFFFFFFFF);
  static const Color warn = Color(0xFF8A5A00);
  static const Color warnSoft = Color(0xFFFDF3DD);
  static const Color warning = warn;
  static const Color warningSoft = warnSoft;
  static const Color onWarning = Color(0xFFFFFFFF);

  // Info is the brand green: this palette carries no second accent.
  static const Color info = brand;
  static const Color infoSoft = brandTint;

  // Gold family (rate card + warm highlights only). Text-grade
  // gold is the warn amber, which keeps AA on white and warn-soft;
  // the pale stops are decorative tints on the dark gold surface.
  static const Color gold = warn;
  static const Color goldSoft = warnSoft;
  static const Color brandGold = Color(0xFFB3A888);
  static const Color goldAccent = Color(0xFFB3A888);
  static const Color goldAccentDeep = Color(0xFF968B6E);
  static const Color goldTint = Color(0xFFF0DFAE);
  static const Color goldTintSoft = Color(0xFFEFE3C2);

  // Chart + on-dark colours (theme-independent: they sit on the
  // dark hero / rate surfaces in both themes).
  static const Color chartIncome = Color(0xFF3ECF8E);
  static const Color chartExpense = Color(0xFFF0836F);
  static const Color brightOnDark = Color(0xFF6FE3AE);
  static const Color mutedOnDark = Color(0xFF9DB8AA);
  static const Color mutedOnDark2 = Color(0xFF8FA89A);
  static const Color mutedOnDark3 = Color(0xFF7E9488);

  // Hero gradient stops (165deg: #17382A -> #102A1F 58% ->
  // #0D2319), fixed in both themes.
  static const Color heroFrom = Color(0xFF17382A);
  static const Color heroMid = Color(0xFF102A1F);
  static const Color heroTo = Color(0xFF0D2319);

  // Rate-card gradients (165deg), fixed in both themes.
  static const Color rateDollarFrom = Color(0xFF12291F);
  static const Color rateDollarMid = Color(0xFF0C1F17);
  static const Color rateDollarTo = Color(0xFF0A1A13);
  static const Color rateGoldFrom = Color(0xFF241D10);
  static const Color rateGoldMid = Color(0xFF1A160D);
  static const Color rateGoldTo = Color(0xFF14110A);

  // Legacy ramp names (R-329) kept stable for existing pages,
  // re-mapped onto the R-332 family. New code uses the names
  // above.
  static const Color pine950 = heroTo;
  static const Color pine900 = heroMid;
  static const Color pine800 = heroFrom;
  static const Color pine700 = brandDeep;
  static const Color pine600 = brand;
  static const Color pine500 = primaryHover;
  static const Color pine100 = brandSoft;
  static const Color pine50 = brandTint;
  static const Color gold600 = goldAccentDeep;
  static const Color gold500 = goldAccent;
  static const Color gold400 = goldTint;
  static const Color gold100 = goldTintSoft;
  static const Color clay600 = danger;
  static const Color clay100 = dangerSoft;

  // --- Dark theme, derived from the same family (see header). ---
  static const Color darkBackground = Color(0xFF0C1713);
  static const Color darkSurface = Color(0xFF14211B);
  static const Color darkSurfaceRaised = Color(0xFF1A2A22);
  static const Color darkSurface2 = Color(0xFF1E2F27);
  static const Color darkSurface3 = Color(0xFF2A3D34);
  static const Color darkBorder = Color(0xFF24362D);
  static const Color darkBorderSoft = Color(0xFF1C2C24);
  static const Color darkBorderStrong = Color(0xFF7E9488);
  static const Color darkTextHeading = Color(0xFFF2F7F4);
  static const Color darkText = Color(0xFFE6EEE9);
  static const Color darkTextSecondary = mutedOnDark;
  static const Color darkTextTertiary = mutedOnDark2;

  /// Brand brightened to the prototype's bright-on-dark green so
  /// primary text/actions keep contrast on the dark surface; the
  /// filled primary button carries deep-green text on it.
  static const Color darkPrimary = brightOnDark;
  static const Color darkPrimaryHover = Color(0xFF8FEBC0);
  static const Color darkOnPrimary = heroTo;
  static const Color darkPrimarySoft = heroFrom;
  static const Color darkBrandTint = Color(0xFF12291F);
  static const Color darkGold = goldTint;
  static const Color darkGoldSoft = Color(0xFF2A2415);
  static const Color darkSuccess = chartIncome;
  static const Color darkSuccessSoft = Color(0xFF143327);
  static const Color darkDanger = chartExpense;
  static const Color darkDangerSoft = Color(0xFF3A1E1A);
  static const Color darkOnDanger = Color(0xFF2A0F0C);
  static const Color darkWarning = Color(0xFFE8C87A);
  static const Color darkWarningSoft = Color(0xFF332A14);
  static const Color darkOnWarning = Color(0xFF241D10);
  static const Color darkInfo = brightOnDark;
  static const Color darkInfoSoft = Color(0xFF143327);

  /// The fixed dark hero gradient (165deg in the prototype; the
  /// alignment pair is the Flutter equivalent — mostly downward,
  /// leaning toward the reading start).
  static const LinearGradient paradiseHeroGradient = LinearGradient(
    begin: Alignment(0.26, -1),
    end: Alignment(-0.26, 1),
    colors: [heroFrom, heroMid, heroTo],
    stops: [0, 0.58, 1],
  );

  /// Dollar rate-card gradient (165deg), both themes.
  static const LinearGradient rateDollarGradient = LinearGradient(
    begin: Alignment(0.26, -1),
    end: Alignment(-0.26, 1),
    colors: [rateDollarFrom, rateDollarMid, rateDollarTo],
    stops: [0, 0.58, 1],
  );

  /// Gold rate-card gradient (165deg), both themes.
  static const LinearGradient rateGoldGradient = LinearGradient(
    begin: Alignment(0.26, -1),
    end: Alignment(-0.26, 1),
    colors: [rateGoldFrom, rateGoldMid, rateGoldTo],
    stops: [0, 0.58, 1],
  );

  /// FAB gradient (150deg: #117A57 -> #08452F).
  static const LinearGradient fabGradient = LinearGradient(
    begin: Alignment(0.5, -1),
    end: Alignment(-0.5, 1),
    colors: [Color(0xFF117A57), brandDeep],
  );

  /// Login logo gradient (145deg: #159A6C -> #08452F).
  static const LinearGradient loginLogoGradient = LinearGradient(
    begin: Alignment(0.57, -1),
    end: Alignment(-0.57, 1),
    colors: [Color(0xFF159A6C), brandDeep],
  );

  /// Login background (180deg: #F7FAF8 -> #F4F6F5), light theme.
  static const LinearGradient loginBackgroundGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFF7FAF8), background],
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
    required this.borderSoft,
    required this.borderStrong,
    required this.textHeading,
    required this.text,
    required this.textSecondary,
    required this.textTertiary,
    required this.primary,
    required this.primaryHover,
    required this.onPrimary,
    required this.primarySoft,
    required this.brandTint,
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

  /// 1 px card/divider line (--line).
  final Color border;

  /// Softer divider inside a group (--line-soft).
  final Color borderSoft;
  final Color borderStrong;
  final Color textHeading;
  final Color text;

  /// Muted secondary text (--muted).
  final Color textSecondary;

  /// Faint text (--faint): placeholders and decorative marks;
  /// readable small text uses [textSecondary].
  final Color textTertiary;
  final Color primary;
  final Color primaryHover;
  final Color onPrimary;

  /// Brand soft fill (--brand-soft): active nav, income tile.
  final Color primarySoft;

  /// Brand tint fill (--brand-tint): pressed rows, empty states.
  final Color brandTint;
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
  borderSoft: ParadiseColors.borderSoft,
  borderStrong: ParadiseColors.borderStrong,
  textHeading: ParadiseColors.textHeading,
  text: ParadiseColors.text,
  textSecondary: ParadiseColors.textSecondary,
  textTertiary: ParadiseColors.textTertiary,
  primary: ParadiseColors.primary,
  primaryHover: ParadiseColors.primaryHover,
  onPrimary: ParadiseColors.onPrimary,
  primarySoft: ParadiseColors.primarySoft,
  brandTint: ParadiseColors.brandTint,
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
  borderSoft: ParadiseColors.darkBorderSoft,
  borderStrong: ParadiseColors.darkBorderStrong,
  textHeading: ParadiseColors.darkTextHeading,
  text: ParadiseColors.darkText,
  textSecondary: ParadiseColors.darkTextSecondary,
  textTertiary: ParadiseColors.darkTextTertiary,
  primary: ParadiseColors.darkPrimary,
  primaryHover: ParadiseColors.darkPrimaryHover,
  onPrimary: ParadiseColors.darkOnPrimary,
  primarySoft: ParadiseColors.darkPrimarySoft,
  brandTint: ParadiseColors.darkBrandTint,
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

/// Per-bank card gradient pairs (R-332: 145deg, deep professional
/// stops; Blu/Mellat/Saman/Tejarat are the prototype's exact
/// pairs, the rest derived in the same register). Theme-
/// independent like the hero gradient — a bank card looks the
/// same in light and dark, white text on top. Banks without a
/// pair take the hero gradient. Keys are the detector's English
/// bank names; see [bankCardGradient].
const Map<String, (Color, Color)> bankCardGradients = {
  'Blu': (Color(0xFF0A4D8F), Color(0xFF0A6CB8)),
  'Mellat': (Color(0xFF7F1218), Color(0xFFC0272D)),
  'Saman': (Color(0xFF065F56), Color(0xFF0B7A6E)),
  'Tejarat': (Color(0xFF16265C), Color(0xFF2456B8)),
  'Melli': (Color(0xFF7A1020), Color(0xFFB01E32)),
  'Saderat': (Color(0xFF0A3D66), Color(0xFF1266A8)),
  'Pasargad': (Color(0xFF1C1A12), Color(0xFF3A3423)),
  'Parsian': (Color(0xFF6E1F4E), Color(0xFFA83274)),
  'Refah': (Color(0xFF3B2A7A), Color(0xFF5B45B8)),
  'Maskan': (Color(0xFF7A3E0A), Color(0xFF9C5512)),
  'Sepah': (Color(0xFF1E4D1A), Color(0xFF357A2B)),
  'Keshavarzi': (Color(0xFF14532D), Color(0xFF1E7A46)),
  'Shahr': (Color(0xFF7A1F3D), Color(0xFFB02A57)),
  'Middle East': (Color(0xFF4A2C6D), Color(0xFF6D45A0)),
};

/// The card gradient for a bank: its own brand pair when one is
/// defined (R-332 — Blu has its own blue, distinct from Saman's
/// teal), else its parent bank's pair (old R-076: Vipad to
/// Pasargad, Bankino to Middle East), else the hero gradient.
/// The brand NAME is still shown on the card either way.
(Color, Color) bankCardGradient(String englishBankName) {
  final pair = bankCardGradients[englishBankName] ??
      bankCardGradients[parentBankName(englishBankName)];
  return pair ?? (ParadiseColors.heroFrom, ParadiseColors.heroTo);
}

/// The parent bank of a digital brand (old R-076): BluBank belongs
/// to Saman, Vipad to Pasargad, Bankino to Middle East Bank. Other
/// banks are their own parent. The brand NAME is still shown on
/// the card; only the attribution (grouping) uses the parent.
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

/// Spacing scale (dp): page padding 18 (prototype .page), card
/// gap 12, section rhythm 24.
class ParadiseSpacing {
  const ParadiseSpacing._();

  static const double hairline = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double pagePadding = 18;
  static const double cardGap = 12;

  /// Gap between page sections (the prototype's 24 px rhythm —
  /// same value as [xl], named for intent).
  static const double section = 24;

  /// Extra bottom padding for scrollable lists under a floating
  /// action button (R-209): the 56 dp FAB plus its margin clears
  /// the last list item instead of covering it.
  static const double fabClearance = 88;
}

/// R-332 corner scale: card 16, control 12, pill 999, bottom-sheet
/// top corners 24, bank card 24. Nested surfaces step down one
/// level (a control inside a card takes [control]).
class ParadiseRadii {
  const ParadiseRadii._();

  static const double card = 16;

  /// Buttons, inputs, search, segmented track segments.
  static const double control = 12;

  /// The dark hero card (same radius as a standard card).
  static const double hero = 16;

  /// A bank brand card in the Assets carousel.
  static const double bank = 24;

  /// The large property-file photo card (prototype .file-card).
  static const double fileCard = 20;

  /// Bottom-sheet top corners.
  static const double sheet = 24;

  /// Inner surface inside a card.
  static const double inner = 12;
  static const double small = 8;
  static const double full = 999;
}

class ParadiseTypography {
  const ParadiseTypography._();

  /// The Paradise font (Vazirmatn, bundled — see pubspec.yaml).
  static const String fontFamily = 'Vazirmatn';

  /// Every style takes the palette so the same call renders the
  /// right colour in the light and the dark theme. R-332 real
  /// hierarchy: caption 11.5, secondary/label 12.5, body 13.5,
  /// card title 14.5, section title 16, page title 20, hero
  /// number 30.5. No letter spacing anywhere (Persian rule).
  static TextStyle display(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 24,
        height: 1.35,
        fontWeight: FontWeight.w800,
        color: p.textHeading,
      );

  /// Page title (prototype .page-head h2: 20 px, weight 800).
  static TextStyle title(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 20,
        height: 1.4,
        fontWeight: FontWeight.w800,
        color: p.textHeading,
      );

  /// Section title (prototype .sec-head h3: 16 px, weight 700).
  static TextStyle heading(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 16,
        height: 1.5,
        fontWeight: FontWeight.w700,
        color: p.textHeading,
      );

  /// Alias of [heading], named for intent in new code.
  static TextStyle sectionTitle(ParadisePalette p) => heading(p);

  /// Card / row title (prototype .tx .t: 14 px, weight 600).
  static TextStyle cardTitle(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 14,
        height: 1.55,
        fontWeight: FontWeight.w600,
        color: p.text,
      );
  static TextStyle body(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 13.5,
        height: 1.6,
        fontWeight: FontWeight.w400,
        color: p.text,
      );

  /// Readable small-text colour: mutedStrong in light (AA on
  /// the canvas), muted-on-dark in dark.
  static Color _smallText(ParadisePalette p) =>
      p.background.computeLuminance() > 0.5
          ? ParadiseColors.mutedStrong
          : p.textSecondary;

  /// Secondary line (dates, bank + time under a row title).
  static TextStyle secondary(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 12.5,
        height: 1.55,
        fontWeight: FontWeight.w400,
        color: _smallText(p),
      );
  static TextStyle label(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 12.5,
        height: 1.5,
        fontWeight: FontWeight.w600,
        color: _smallText(p),
      );

  /// Smallest readable text; mutedStrong (not faint) for AA.
  static TextStyle caption(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 11.5,
        height: 1.5,
        fontWeight: FontWeight.w400,
        color: _smallText(p),
      );

  /// The one hero number per screen (~30.5 px, weight 800,
  /// tabular figures so the digits never jitter).
  static TextStyle heroNumber(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 30.5,
        height: 1.3,
        fontWeight: FontWeight.w800,
        color: p.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// Balance / total numeral (bank card, summary values).
  static TextStyle moneyLarge(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 20,
        height: 1.35,
        fontWeight: FontWeight.w800,
        color: p.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// Signed transaction amount (prototype .tx .amt .v: 14.5 px,
  /// weight 700, tabular figures).
  static TextStyle money(ParadisePalette p) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 14.5,
        height: 1.4,
        fontWeight: FontWeight.w700,
        color: p.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  /// Heavy numeral for a balance (Paradise hero money lockup).
  static TextStyle balanceLarge(ParadisePalette p) => moneyLarge(p);

  /// Signed transaction amount.
  static TextStyle balanceSmall(ParadisePalette p) => money(p);
}

/// Builds a Paradise [ThemeData] from one palette. Cards are flat
/// with the 1 px line border; controls take the 12 px radius.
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
  final controlRadius = BorderRadius.circular(ParadiseRadii.control);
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
      // Stage 8: titles sit at the reading start, like the tab
      // page heads — never centred.
      centerTitle: false,
    ),
    // Stage 8: every raw Material surface a page might still
    // reach for (dialog, sheet, list tile, radio/checkbox/switch,
    // dropdown menu, date/time picker, progress) carries the
    // same tokens, so no screen can fall back to the old look.
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
      ),
      titleTextStyle: ParadiseTypography.title(p).copyWith(fontSize: 17),
      contentTextStyle: ParadiseTypography.body(p),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(ParadiseRadii.sheet),
        ),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: p.textSecondary,
      textColor: p.text,
      titleTextStyle: ParadiseTypography.cardTitle(p),
      subtitleTextStyle: ParadiseTypography.caption(p),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.control),
        ),
      ),
      minTileHeight: 56,
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? p.primary : p.textTertiary,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? p.primary
            : Colors.transparent,
      ),
      checkColor: WidgetStateProperty.all(p.onPrimary),
      side: BorderSide(color: p.borderStrong, width: 1.5),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(6)),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? p.onPrimary
            : p.textSecondary,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? p.primary : p.surface2,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? Colors.transparent
            : p.textSecondary,
      ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: WidgetStateProperty.all(p.surface),
        surfaceTintColor: WidgetStateProperty.all(Colors.transparent),
        shape: WidgetStateProperty.all(
          const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(ParadiseRadii.control),
            ),
          ),
        ),
      ),
      textStyle: ParadiseTypography.body(p),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.control),
        ),
      ),
      textStyle: ParadiseTypography.body(p),
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
      ),
      headerBackgroundColor: p.primarySoft,
      headerForegroundColor: p.textHeading,
      dayForegroundColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? p.onPrimary : p.text,
      ),
      dayBackgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? p.primary
            : Colors.transparent,
      ),
      todayForegroundColor: WidgetStateProperty.all(p.primary),
      todayBorder: BorderSide(color: p.primary),
    ),
    timePickerTheme: TimePickerThemeData(
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
      ),
      hourMinuteColor: p.primarySoft,
      hourMinuteTextColor: p.textHeading,
      dialHandColor: p.primary,
      dialBackgroundColor: p.surface2,
      entryModeIconColor: p.textSecondary,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: p.primary,
      linearTrackColor: p.surface2,
      circularTrackColor: p.surface2,
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.primary,
        textStyle: const TextStyle(
          fontFamily: ParadiseTypography.fontFamily,
          fontSize: 13.5,
          fontWeight: FontWeight.w700,
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(ParadiseRadii.control),
          ),
        ),
        minimumSize: const Size(44, 44),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: p.textSecondary,
        minimumSize: const Size(48, 48),
      ),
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
    // Chips are stadium pills, solid brand when selected, surface
    // with a line border otherwise, no checkmark noise.
    chipTheme: ChipThemeData(
      showCheckmark: false,
      backgroundColor: p.surface,
      selectedColor: p.primary,
      side: BorderSide(color: p.border),
      shape: const StadiumBorder(),
      labelStyle: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 13.5,
        color: p.textSecondary,
      ),
      secondaryLabelStyle: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 13.5,
        color: p.onPrimary,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.primary,
        foregroundColor: p.onPrimary,
        shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.all(Radius.circular(ParadiseRadii.control)),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: ParadiseSpacing.lg,
          vertical: ParadiseSpacing.md,
        ),
        textStyle: const TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 14.5,
        ),
      ),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: p.surface,
      selectedItemColor: p.primary,
      unselectedItemColor: p.textSecondary,
      selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w700),
      type: BottomNavigationBarType.fixed,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: p.primary,
      unselectedLabelColor: p.textSecondary,
      indicatorColor: p.primary,
    ),
    dividerTheme: DividerThemeData(
      color: p.borderSoft,
      thickness: 1,
      space: 1,
    ),
    // Search/text fields: white surface, line border, control
    // radius, brand focused ring.
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 14,
      ),
      border: OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: p.primary, width: 1.5),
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

/// The Paradise light theme (R-332 prototype tokens).
ThemeData paradiseLightTheme() =>
    _paradiseTheme(paradiseLightPalette, Brightness.light);

/// The Paradise dark theme (R-332 derived dark family).
ThemeData paradiseDarkTheme() =>
    _paradiseTheme(paradiseDarkPalette, Brightness.dark);
