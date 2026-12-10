// Theme mode setting — light / dark / system (old R-053, R-207).
//
// The owner's choice is stored in SharedPreferences under
// `theme_mode` ('system' | 'light' | 'dark', default 'system') and
// survives restarts and in-place upgrades. [ThemeModeController]
// exposes the current mode as a [ValueNotifier] so the app root
// rebuilds its MaterialApp when the setting changes; the settings
// page writes through [setMode].
library;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The SharedPreferences key for the theme mode choice.
const String themeModeKey = 'theme_mode';

/// Parses a stored theme-mode string; anything unknown is 'system'.
ThemeMode parseThemeMode(String? raw) {
  switch (raw) {
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    default:
      return ThemeMode.system;
  }
}

/// The stored string for a [ThemeMode].
String themeModeName(ThemeMode mode) {
  switch (mode) {
    case ThemeMode.light:
      return 'light';
    case ThemeMode.dark:
      return 'dark';
    case ThemeMode.system:
      return 'system';
  }
}

/// Loads, holds and persists the theme mode. The app root listens
/// to [mode] and rebuilds the MaterialApp when it changes.
class ThemeModeController {
  ThemeModeController({SharedPreferences? prefs}) : _prefs = prefs;

  /// The singleton the app root and the settings page share.
  static final ThemeModeController instance = ThemeModeController();

  final SharedPreferences? _prefs;

  /// The current mode; the app root listens to this.
  final ValueNotifier<ThemeMode> mode =
      ValueNotifier<ThemeMode>(ThemeMode.system);

  /// Loads the stored choice (or 'system' when nothing is stored).
  Future<void> load() async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    mode.value = parseThemeMode(prefs.getString(themeModeKey));
  }

  /// Stores a new choice and notifies listeners.
  Future<bool> setMode(ThemeMode next) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    final ok = await prefs.setString(themeModeKey, themeModeName(next));
    if (ok) {
      mode.value = next;
    }
    return ok;
  }
}
