// Screenshot-blocking setting tests (R-339).
//
// The opt-in FLAG_SECURE switch: default OFF (the owner takes
// his own screenshots — it must never enable itself), the
// choice persists in SharedPreferences, toggling applies it
// through the background channel immediately, and the Settings
// row shows the stored state and writes through on tap.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/ui/screen_security_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ScreenSecurityController', () {
    test('defaults to OFF and applies off on load', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final applied = <bool>[];
      final controller = ScreenSecurityController(
        prefs: prefs,
        apply: (enabled) async => applied.add(enabled),
      );
      await controller.load();
      expect(controller.enabled.value, isFalse);
      expect(applied, [false]);
      expect(prefs.getBool(screenshotBlockKey), isNull);
    });

    test('toggle persists, applies immediately, survives reload', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final applied = <bool>[];
      final controller = ScreenSecurityController(
        prefs: prefs,
        apply: (enabled) async => applied.add(enabled),
      );
      await controller.load();
      expect(await controller.setEnabled(true), isTrue);
      expect(controller.enabled.value, isTrue);
      expect(prefs.getBool(screenshotBlockKey), isTrue);
      expect(applied, [false, true]);

      // A fresh controller (next launch) restores ON and applies
      // it at load, before any toggle.
      final reloadedApplied = <bool>[];
      final reloaded = ScreenSecurityController(
        prefs: prefs,
        apply: (enabled) async => reloadedApplied.add(enabled),
      );
      await reloaded.load();
      expect(reloaded.enabled.value, isTrue);
      expect(reloadedApplied, [true]);

      expect(await reloaded.setEnabled(false), isTrue);
      expect(prefs.getBool(screenshotBlockKey), isFalse);
      expect(reloadedApplied, [true, false]);
    });

    test('default apply goes through the background channel', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      const channel = MethodChannel('paradise/android/background');
      final calls = <MethodCall>[];
      BackgroundService.androidOverride = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() {
        BackgroundService.androidOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final controller = ScreenSecurityController(prefs: prefs);
      await controller.setEnabled(true);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'setFlagSecure');
      expect((calls.single.arguments as Map)['enabled'], isTrue);
    });
  });

  group('Settings screenshot-blocking row', () {
    testWidgets('shows off by default; tapping persists and applies',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final applied = <bool>[];
      final controller = ScreenSecurityController(
        prefs: prefs,
        apply: (enabled) async => applied.add(enabled),
      );
      await controller.load();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          home: SettingsPage(
            screenSecurity: controller,
            showScreenshotBlock: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final label = find.text('جلوگیری از اسکرین‌شات');
      await tester.scrollUntilVisible(
        label,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(label, findsOneWidget);
      final tile = tester.widget<SwitchListTile>(
        find.ancestor(of: label, matching: find.byType(SwitchListTile)),
      );
      expect(tile.value, isFalse, reason: 'default must be OFF');

      await tester.tap(label);
      await tester.pumpAndSettle();
      expect(controller.enabled.value, isTrue);
      expect(prefs.getBool(screenshotBlockKey), isTrue);
      expect(applied.last, isTrue);
      final tileAfter = tester.widget<SwitchListTile>(
        find.ancestor(of: label, matching: find.byType(SwitchListTile)),
      );
      expect(tileAfter.value, isTrue);
    });

    testWidgets('row is hidden when not supported (Windows)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('fa'),
          home: SettingsPage(showScreenshotBlock: false),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('جلوگیری از اسکرین‌شات'), findsNothing);
    });
  });
}
