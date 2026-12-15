// Screenshot blocking setting — opt-in FLAG_SECURE (R-339).
//
// When the owner turns this ON in Settings, Android blocks
// screenshots and screen recording of the app and shows a blank
// card in Recents (WindowManager.LayoutParams.FLAG_SECURE), so
// balances and account details do not leak through a screenshot
// or the app-switcher preview.
//
// Default OFF, deliberately: the owner takes his own screenshots
// of the app (for support and review), so this must never be
// enabled by default or by an upgrade — only by the owner's own
// toggle in Settings. The choice is stored in SharedPreferences
// under `screenshot_block_enabled` and survives restarts and
// in-place upgrades (and a data wipe, like the theme choice: it
// is a device preference, not business data).
//
// Applying it: [ScreenSecurityController.setEnabled] persists
// first, then asks the native side through
// [BackgroundService.setScreenshotBlock] (the existing
// `paradise/android/background` channel). At app start main()
// loads the stored value and applies it before runApp, and
// MainActivity also reads the same stored value natively in
// onCreate, so the very first frame (and the Recents card) is
// already protected before Dart runs. On Windows there is no
// FLAG_SECURE; the settings row is Android-only and the native
// call is a no-op there.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/background/background_service.dart';

/// The SharedPreferences key for the screenshot-blocking choice.
/// MainActivity reads the same key natively as
/// `flutter.screenshot_block_enabled` (the shared_preferences
/// plugin's prefix) — keep the two in sync.
const String screenshotBlockKey = 'screenshot_block_enabled';

/// Loads, holds and persists the screenshot-blocking choice.
/// The settings page listens to [enabled] and writes through
/// [setEnabled].
class ScreenSecurityController {
  ScreenSecurityController({
    SharedPreferences? prefs,
    Future<void> Function(bool enabled)? apply,
  })  : _prefs = prefs,
        _apply = apply ?? BackgroundService.setScreenshotBlock;

  /// The singleton main() and the settings page share.
  static final ScreenSecurityController instance = ScreenSecurityController();

  final SharedPreferences? _prefs;
  final Future<void> Function(bool enabled) _apply;

  /// The current choice; false (screenshots allowed) until the
  /// owner turns it on. The settings switch listens to this.
  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);

  /// Loads the stored choice (false when nothing is stored —
  /// the default is OFF) and applies it to the window, so a
  /// restart restores the owner's choice. Called from main()
  /// before runApp.
  Future<void> load() async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    enabled.value = prefs.getBool(screenshotBlockKey) ?? false;
    await _apply(enabled.value);
  }

  /// Stores a new choice, notifies listeners, and applies it to
  /// the window immediately. Returns false when the store
  /// refused the write; the visible choice then stays as it was
  /// and nothing is applied.
  Future<bool> setEnabled(bool next) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    final ok = await prefs.setBool(screenshotBlockKey, next);
    if (!ok) {
      return false;
    }
    enabled.value = next;
    await _apply(next);
    return true;
  }
}

/// SharedPreferences key for hiding notification content on
/// the lock screen (audit Low, batch 11). The native side
/// reads it as `flutter.notification_hide_on_lock_screen`
/// when building every notification: on = VISIBILITY_SECRET,
/// off (default) = VISIBILITY_PRIVATE.
const String notificationHideOnLockScreenKey =
    'notification_hide_on_lock_screen';
