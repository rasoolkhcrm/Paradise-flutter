// Theme mode + dark theme tests (old R-053, R-207): the stored
// choice survives reloads, and the dark theme renders with the
// exact tokens taken from the old app.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/theme_mode_store.dart';

void main() {
  group('ThemeModeController', () {
    test('defaults to system and round-trips through storage', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final controller = ThemeModeController(prefs: prefs);
      await controller.load();
      expect(controller.mode.value, ThemeMode.system);
      expect(await controller.setMode(ThemeMode.dark), isTrue);
      expect(controller.mode.value, ThemeMode.dark);
      expect(prefs.getString(themeModeKey), 'dark');
      final reloaded = ThemeModeController(prefs: prefs);
      await reloaded.load();
      expect(reloaded.mode.value, ThemeMode.dark);
    });

    test('unknown stored values fall back to system', () async {
      SharedPreferences.setMockInitialValues({themeModeKey: 'neon'});
      final prefs = await SharedPreferences.getInstance();
      final controller = ThemeModeController(prefs: prefs);
      await controller.load();
      expect(controller.mode.value, ThemeMode.system);
      expect(parseThemeMode('light'), ThemeMode.light);
      expect(themeModeName(ThemeMode.dark), 'dark');
    });
  });

  group('dark theme tokens', () {
    testWidgets('dark palette uses the old-app tokens', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: paradiseDarkTheme(),
          home: Builder(
            builder: (context) {
              final palette = context.paradisePalette;
              return Scaffold(
                backgroundColor: palette.background,
                body: Text(
                  'dark',
                  style: TextStyle(color: palette.text),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      // Old-app dark tokens, verbatim: bg #0c110d, text #e4eae0.
      expect(scaffold.backgroundColor, const Color(0xFF0C110D));
      expect(paradiseDarkPalette.text, const Color(0xFFE4EAE0));
      expect(paradiseDarkPalette.primary, const Color(0xFF79D2AC));
      expect(paradiseDarkPalette.surface, const Color(0xFF141A15));
      expect(paradiseLightPalette.background, const Color(0xFFF3F1EA));
    });

    test('bank card gradients cover the main banks', () {
      expect(
        bankCardGradient('Tejarat'),
        (const Color(0xFF0B5FA5), const Color(0xFF06355E)),
      );
      expect(
        bankCardGradient('Melli'),
        (const Color(0xFF8E2434), const Color(0xFF4E101D)),
      );
      // Unknown banks fall back to the hero gradient, never crash.
      expect(bankCardGradient('Unknown Bank').$1, isA<Color>());
      expect(parentBankName('Blu'), 'Saman');
      expect(parentBankName('Vipad'), 'Pasargad');
      expect(parentBankName('Tejarat'), 'Tejarat');
    });
  });
}
