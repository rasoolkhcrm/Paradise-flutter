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

  test('body, secondary and tertiary text pass AA in both themes', () {
    for (final p in [paradiseLightPalette, paradiseDarkPalette]) {
      expect(contrastRatio(p.text, p.surface), greaterThanOrEqualTo(4.5));
      expect(
        contrastRatio(p.textSecondary, p.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(p.textTertiary, p.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(p.text, p.background),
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

  test('white text passes AA on every bank gradient stop', () {
    for (final pair in bankCardGradients.values) {
      expect(
        contrastRatio(Colors.white, pair.$1),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(Colors.white, pair.$2),
        greaterThanOrEqualTo(4.5),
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
    expect(ParadiseSpacing.pagePadding, 20);
    expect(ParadiseSpacing.section, 24);
    // R-329 corner scale: card 24, hero 28, bank 26; the
    // Trigen nested-corner rule keeps inner = card - 8.
    expect(ParadiseRadii.card, 24);
    expect(ParadiseRadii.hero, 28);
    expect(ParadiseRadii.bank, 26);
    expect(ParadiseRadii.inner, 16);
    expect(ParadiseTargets.min, 48);
  });

  test('typography has Persian line heights and no letter spacing', () {
    const p = paradiseLightPalette;
    expect(ParadiseTypography.body(p).height, 1.6);
    expect(ParadiseTypography.caption(p).height, 1.5);
    expect(ParadiseTypography.display(p).height, 1.3);
    expect(ParadiseTypography.body(p).letterSpacing, isNull);
    expect(ParadiseTypography.title(p).letterSpacing, isNull);
    expect(ParadiseTypography.money(p).fontSize, 20);
    expect(ParadiseTypography.moneyLarge(p).fontSize, 24);
    expect(ParadiseTypography.heading(p).fontSize, 18);
    // R-329: money styles carry tabular figures (typography-only
    // styling on top of paradise_format.dart, never a formatting
    // change).
    expect(
      ParadiseTypography.money(p).fontFeatures,
      contains(FontFeature.tabularFigures()),
    );
    expect(
      ParadiseTypography.moneyLarge(p).fontFeatures,
      contains(FontFeature.tabularFigures()),
    );
  });

  test('the hero gradient is the R-329 deep-pine ramp', () {
    expect(
      ParadiseColors.paradiseHeroGradient.colors,
      [ParadiseColors.heroFrom, ParadiseColors.heroMid, ParadiseColors.heroTo],
    );
    expect(ParadiseColors.heroFrom, const Color(0xFF14724F));
    expect(ParadiseColors.heroMid, const Color(0xFF0E5B40));
    expect(ParadiseColors.heroTo, const Color(0xFF06231A));
  });

  test('motion durations stay inside the 150-500 ms bounds', () {
    expect(
      ParadiseMotion.instant,
      const Duration(milliseconds: 150),
    );
    expect(
      ParadiseMotion.standard,
      const Duration(milliseconds: 250),
    );
    expect(ParadiseMotion.slow, const Duration(milliseconds: 400));
    expect(
      ParadiseMotion.maxEntrance,
      const Duration(milliseconds: 500),
    );
    expect(
      ParadiseMotion.standard <= ParadiseMotion.maxEntrance,
      isTrue,
    );
    expect(ParadiseMotion.slow <= ParadiseMotion.maxEntrance, isTrue);
  });
}
