// Windows autostart (Phase 7): the app starts with Windows.
//
// The choice lives in SharedPreferences under `windows_autostart`
// and is applied to the OS at every launch (re-applying the
// registry entry after an in-place upgrade, where the app path
// may have changed). The settings page shows the toggle only on
// Windows. The OS call itself goes through the `launch_at_startup`
// package; this wrapper keeps the OS behind a small interface so
// tests can use a fake.
library;

import 'dart:io';

import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the autostart choice.
const String windowsAutostartKey = 'windows_autostart';

/// The OS-level autostart operations, behind an interface so
/// tests can substitute a fake.
abstract class AutostartBackend {
  Future<bool> isEnabled();
  Future<bool> enable();
  Future<bool> disable();
}

/// The real backend: the `launch_at_startup` package (0.6.x
/// native API, `LaunchAtLogin`).
///
/// The native handle is created on Windows only: the nativeapi
/// library exists on desktop alone, and only Windows ever
/// registers here, so no other platform touches the FFI binding.
/// The registry id stays `Paradise`, the same value name the old
/// 0.3.x package wrote, so an upgrade replaces the existing Run
/// entry instead of adding a second one.
class LaunchAtStartupBackend implements AutostartBackend {
  LaunchAtStartupBackend() : _launch = _create();

  static LaunchAtLogin? _create() {
    if (!Platform.isWindows) return null;
    final handle = LaunchAtLogin.createWithIdAndDisplayName(
      'Paradise',
      'Paradise',
    );
    handle?.setProgram(Platform.resolvedExecutable, const []);
    return handle;
  }

  final LaunchAtLogin? _launch;

  @override
  Future<bool> isEnabled() async => _launch?.isEnabled ?? false;

  @override
  Future<bool> enable() async => _launch?.enable() ?? false;

  @override
  Future<bool> disable() async => _launch?.disable() ?? false;
}

/// Owns the Windows autostart choice: the stored preference plus
/// the OS registration. On any other platform the methods are
/// no-ops (the settings page hides the toggle there).
class WindowsAutostart {
  WindowsAutostart({AutostartBackend? backend, SharedPreferences? prefs})
      : _backend = backend ?? LaunchAtStartupBackend(),
        _prefs = prefs;

  final AutostartBackend _backend;
  final SharedPreferences? _prefs;

  /// The stored choice; false when nothing is stored.
  Future<bool> get enabled async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    return prefs.getBool(windowsAutostartKey) ?? false;
  }

  /// Stores a new choice and applies it to the OS. Returns the
  /// stored value; an OS failure leaves the stored choice as the
  /// owner set it (the next launch retries the registration).
  Future<bool> setEnabled(bool value) async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    await prefs.setBool(windowsAutostartKey, value);
    if (!Platform.isWindows) {
      return value;
    }
    try {
      if (value) {
        await _backend.enable();
      } else {
        await _backend.disable();
      }
    } catch (_) {
      // The choice stays stored; the next launch retries.
    }
    return value;
  }

  /// Re-applies the stored choice at startup (after an upgrade
  /// the app path may have changed, so the registry entry is
  /// rewritten). No-op on other platforms or when disabled.
  Future<void> applyOnStart() async {
    if (!Platform.isWindows) return;
    if (!await enabled) return;
    try {
      await _backend.enable();
    } catch (_) {
      // Autostart is a convenience, never a gate: the app opens.
    }
  }
}
