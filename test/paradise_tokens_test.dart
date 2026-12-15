// Token tests for the Paradise design system: the token values
// themselves, the WCAG AA contrast ratios they must hold, and the
// motion bounds. These tests lock the fixes from docs/UI_AUDIT.md
// (light gold, white on bank gradients) so a later token change
// that breaks AA fails loudly here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/paradise_tokens.dart';

/// WCAG contrast ratio between two colours.
double contrastRatio(Color foreground, Color background) {
  final light = foreground.computeLuminance();
  final dark = background.computeLuminance();
  final high = light > dark ? light : dark;
  final low = light > dark ? dark : light;
  return (high + 0.05) / (low + 0.05);
}

void main() {
  test('light gold passes WCAG AA on surface and on goldSoft', () {
    const p = paradiseLightPalette;
    expect(contrastRatio(p.gold, p.surface), greaterThanOrEqualTo(4.5));
    expect(contrastRatio(p.gold, p.goldSoft), greaterThanOrEqualTo(4.5));
    expect(contrastRatio(p.gold, p.background), greaterThanOrEqualTo(4.5));
  });

  test('body and secondary text pass AA in both themes', () {
    // R-332: textTertiary is the prototype's faint (#93A198) —
    // placeholders and decorative marks only. Readable small text
    // (caption/secondary) uses muted, which passes AA; the
    // caption style is asserted to carry the muted colour.
    for (final p in [paradiseLightPalette, paradiseDarkPalette]) {
      expect(contrastRatio(p.text, p.surface), greaterThanOrEqualTo(4.5));
      expect(
        contrastRatio(p.textSecondary, p.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(p.text, p.background),
        greaterThanOrEqualTo(4.5),
      );
      // Small text carries the AA-safe muted step, never faint.
      expect(
        contrastRatio(ParadiseTypography.caption(p).color!, p.background),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(ParadiseTypography.secondary(p).color!, p.background),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  test('financial direction colours pass AA in both themes', () {
    for (final p in [paradiseLightPalette, paradiseDarkPalette]) {
      expect(contrastRatio(p.success, p.surface), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(p.danger, p.surface), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(p.warning, p.surface), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(p.info, p.surface), greaterThanOrEqualTo(4.5));
      expect(
        contrastRatio(p.success, p.successSoft),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(p.danger, p.dangerSoft),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(p.warning, p.warningSoft),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  test('primary and on-primary pass AA in both themes', () {
    for (final p in [paradiseLightPalette, paradiseDarkPalette]) {
      expect(contrastRatio(p.primary, p.surface), greaterThanOrEqualTo(4.5));
      expect(
        contrastRatio(p.onPrimary, p.primary),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  test('white text passes AA on bank gradient dark stops', () {
    // R-332 prototype pairs run deep -> bright; the balance is
    // large bold text (AA large = 3:1) and small labels sit on
    // the deep end. Every deep stop passes full AA, every bright
    // stop passes AA for large text.
    for (final pair in bankCardGradients.values) {
      expect(
        contrastRatio(Colors.white, pair.$1),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(Colors.white, pair.$2),
        greaterThanOrEqualTo(3.0),
      );
    }
    expect(
      contrastRatio(Colors.white, ParadiseColors.heroFrom),
      greaterThanOrEqualTo(4.5),
    );
  });

  test('no blue in the palette (brand gradients excluded)', () {
    // The palette is emerald + gold on warm stone; a blue hue is a
    // regression. Bank gradients keep their own brand colours.
    for (final p in [paradiseLightPalette, paradiseDarkPalette]) {
      for (final color in [
        p.background,
        p.surface,
        p.primary,
        p.gold,
        p.success,
        p.danger,
        p.warning,
        p.info,
      ]) {
        final hsl = HSLColor.fromColor(color);
        final hue = hsl.hue;
        // Blue sits at 200-260 degrees; teal info stops at ~190.
        expect(
          hue < 200 || hue > 260,
          isTrue,
          reason: 'blue hue $hue in $color',
        );
      }
    }
  });

  test('spacing, radii and targets match the scale', () {
    expect(ParadiseSpacing.xs, 4);
    expect(ParadiseSpacing.sm, 8);
    expect(ParadiseSpacing.md, 12);
    expect(ParadiseSpacing.lg, 16);
    expect(ParadiseSpacing.xl, 24);
    expect(ParadiseSpacing.xxl, 32);
    expect(ParadiseSpacing.pagePadding, 18);
    expect(ParadiseSpacing.section, 24);
    // R-332 corner scale: card 16, control 12, hero 16, bank 24,
    // sheet top 24, pill 999.
    expect(ParadiseRadii.card, 16);
    expect(ParadiseRadii.control, 12);
    expect(ParadiseRadii.hero, 16);
    expect(ParadiseRadii.bank, 24);
    expect(ParadiseRadii.sheet, 24);
    expect(ParadiseRadii.inner, 12);
    expect(ParadiseRadii.full, 999);
    expect(ParadiseTargets.min, 48);
  });

  test('typography has Persian line heights and no letter spacing', () {
    const p = paradiseLightPalette;
    expect(ParadiseTypography.body(p).height, 1.6);
    expect(ParadiseTypography.caption(p).height, 1.5);
    expect(ParadiseTypography.display(p).height, 1.35);
    expect(ParadiseTypography.body(p).letterSpacing, isNull);
    expect(ParadiseTypography.title(p).letterSpacing, isNull);
    // R-332 real hierarchy: caption 11.5, secondary 12.5, body
    // 13.5, section 16, page title 20, hero number 30.5.
    expect(ParadiseTypography.caption(p).fontSize, 11.5);
    expect(ParadiseTypography.secondary(p).fontSize, 12.5);
    expect(ParadiseTypography.body(p).fontSize, 13.5);
    expect(ParadiseTypography.money(p).fontSize, 14.5);
    expect(ParadiseTypography.moneyLarge(p).fontSize, 20);
    expect(ParadiseTypography.heading(p).fontSize, 16);
    expect(ParadiseTypography.title(p).fontSize, 20);
    expect(ParadiseTypography.heroNumber(p).fontSize, 30.5);
    // R-329: money styles carry tabular figures (typography-only
    // styling on top of paradise_format.dart, never a formatting
    // change).
    expect(
      ParadiseTypography.money(p).fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    expect(
      ParadiseTypography.moneyLarge(p).fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
  });

  test('the hero gradient is the R-332 dark ramp', () {
    expect(
      ParadiseColors.paradiseHeroGradient.colors,
      [ParadiseColors.heroFrom, ParadiseColors.heroMid, ParadiseColors.heroTo],
    );
    expect(ParadiseColors.paradiseHeroGradient.stops, [0, 0.58, 1]);
    expect(ParadiseColors.heroFrom, const Color(0xFF17382A));
    expect(ParadiseColors.heroMid, const Color(0xFF102A1F));
    expect(ParadiseColors.heroTo, const Color(0xFF0D2319));
    // The one brand accent and the fixed direction colours.
    expect(ParadiseColors.brand, const Color(0xFF0C5A41));
    expect(ParadiseColors.brandDeep, const Color(0xFF08452F));
    expect(ParadiseColors.up, const Color(0xFF0C7A4D));
    expect(ParadiseColors.down, const Color(0xFFB42318));
    expect(ParadiseColors.chartIncome, const Color(0xFF3ECF8E));
    expect(ParadiseColors.chartExpense, const Color(0xFFF0836F));
  });

  test('motion durations stay inside the R-332 bounds', () {
    // Press feedback 100-150 ms; state changes/entrances
    // 200-300 ms ease-out.
    expect(
      ParadiseMotion.instant,
      const Duration(milliseconds: 120),
    );
    expect(ParadiseMotion.fast, const Duration(milliseconds: 200));
    expect(
      ParadiseMotion.standard,
      const Duration(milliseconds: 250),
    );
    expect(ParadiseMotion.slow, const Duration(milliseconds: 300));
    expect(
      ParadiseMotion.maxEntrance,
      const Duration(milliseconds: 300),
    );
    expect(
      ParadiseMotion.standard <= ParadiseMotion.maxEntrance,
      isTrue,
    );
    expect(ParadiseMotion.slow <= ParadiseMotion.maxEntrance, isTrue);
  });
}
