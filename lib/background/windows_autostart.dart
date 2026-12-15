// Windows autostart (Phase 7; audit F-36 honesty).
//
// Reality: autostart opens the full PIN window at logon. There
// is no tray/hidden/background start, and closing the window
// quits — the settings text says exactly that.
//
// The OS state is the truth, both ways (F-36):
// - Disabling in Windows Startup settings is respected: the
//   stored choice is updated to match, never silently undone
//   by re-applying at launch.
// - A leftover Run entry with stored-off is adopted: the
//   toggle shows on, because the app really does autostart.
// - An OS call failure is reported as failure with the real
//   current state; the stored value is only written after
//   the OS confirms.
// The one launch-time write is refreshing the Run entry's
// program path after an in-place upgrade, and only when the
// OS entry already exists and is enabled.
library;

import 'dart:io';

import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the autostart choice (mirror of
/// the OS state, kept for the wipe keep-list and diagnostics).
const String windowsAutostartKey = 'windows_autostart';

/// The OS-level autostart operations, behind an interface so
/// tests can substitute a fake.
abstract class AutostartBackend {
  Future<bool> isEnabled();
  Future<bool> enable();
  Future<bool> disable();
}

/// The real backend: the `launch_at_startup` package (0.6.x
/// native API, `LaunchAtLogin`). Registry id stays `Paradise`,
/// the same value name the old 0.3.x package wrote, so an
/// upgrade replaces the existing Run entry.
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

/// Result of an autostart change: [enabled] is the REAL state
/// after the attempt, [ok] false when the OS call failed.
class AutostartResult {
  const AutostartResult({required this.enabled, required this.ok});
  final bool enabled;
  final bool ok;
}

class WindowsAutostart {
  WindowsAutostart({
    AutostartBackend? backend,
    SharedPreferences? prefs,
    bool? isWindows,
  })  : _backend = backend ?? LaunchAtStartupBackend(),
        _prefs = prefs,
        _isWindows = isWindows ?? Platform.isWindows;

  final AutostartBackend _backend;
  final SharedPreferences? _prefs;
  final bool _isWindows;

  Future<SharedPreferences> get _store async =>
      _prefs ?? await SharedPreferences.getInstance();

  /// The real state: on Windows the OS entry wins and the
  /// stored mirror is corrected to match (both directions).
  /// Elsewhere the stored value (toggle hidden there).
  Future<bool> get enabled async {
    final prefs = await _store;
    if (!_isWindows) return prefs.getBool(windowsAutostartKey) ?? false;
    final os = await _backend.isEnabled();
    if (prefs.getBool(windowsAutostartKey) != os) {
      await prefs.setBool(windowsAutostartKey, os);
    }
    return os;
  }

  /// Applies a new choice to the OS first; only a confirmed
  /// OS state is stored. Failure returns the real current
  /// state with ok=false so the UI can say so honestly.
  Future<AutostartResult> setEnabled(bool value) async {
    final prefs = await _store;
    if (!_isWindows) {
      await prefs.setBool(windowsAutostartKey, value);
      return AutostartResult(enabled: value, ok: true);
    }
    try {
      final done = value ? await _backend.enable() : await _backend.disable();
      final os = await _backend.isEnabled();
      if (!done || os != value) {
        await prefs.setBool(windowsAutostartKey, os);
        return AutostartResult(enabled: os, ok: false);
      }
      await prefs.setBool(windowsAutostartKey, value);
      return AutostartResult(enabled: value, ok: true);
    } catch (_) {
      bool os;
      try {
        os = await _backend.isEnabled();
      } catch (_) {
        os = prefs.getBool(windowsAutostartKey) ?? false;
      }
      await prefs.setBool(windowsAutostartKey, os);
      return AutostartResult(enabled: os, ok: false);
    }
  }

  /// Launch-time reconciliation: adopt the OS state (a Windows
  /// Startup-settings disable stays disabled; a leftover entry
  /// shows as on). Only when the OS entry is enabled is it
  /// rewritten, so an in-place upgrade's new path is picked
  /// up. Never enables an entry the OS says is off.
  Future<void> applyOnStart() async {
    if (!_isWindows) return;
    try {
      final os = await enabled; // also corrects the mirror
      if (os) await _backend.enable();
    } catch (_) {
      // Autostart is a convenience, never a gate: the app opens.
    }
  }
}
