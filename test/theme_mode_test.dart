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
      // R-332 tokens: light bg #F4F6F5 (prototype), dark derived
      // from the same family (deep green-charcoal, bright brand).
      expect(scaffold.backgroundColor, const Color(0xFF0C1713));
      expect(paradiseDarkPalette.text, const Color(0xFFE6EEE9));
      expect(paradiseDarkPalette.primary, const Color(0xFF6FE3AE));
      expect(paradiseDarkPalette.surface, const Color(0xFF14211B));
      expect(paradiseLightPalette.background, const Color(0xFFF4F6F5));
      expect(paradiseLightPalette.surface, const Color(0xFFFFFFFF));
      expect(paradiseLightPalette.primary, const Color(0xFF0C5A41));
    });

    test('bank card gradients cover the main banks', () {
      // R-332 prototype pairs (145deg).
      expect(
        bankCardGradient('Tejarat'),
        (const Color(0xFF16265C), const Color(0xFF2456B8)),
      );
      expect(
        bankCardGradient('Blu'),
        (const Color(0xFF0A4D8F), const Color(0xFF0B7FD4)),
      );
      expect(
        bankCardGradient('Mellat'),
        (const Color(0xFF7F1218), const Color(0xFFC0272D)),
      );
      expect(
        bankCardGradient('Saman'),
        (const Color(0xFF065F56), const Color(0xFF0E9484)),
      );
      // Unknown banks fall back to the hero gradient, never crash.
      expect(bankCardGradient('Unknown Bank').$1, isA<Color>());
      expect(parentBankName('Blu'), 'Saman');
      expect(parentBankName('Vipad'), 'Pasargad');
      expect(parentBankName('Tejarat'), 'Tejarat');
    });
  });
}
