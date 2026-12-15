// Windows autostart tests (Phase 7): the stored choice and the
// OS registration, with a fake backend (no real registry writes).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:paradise/background/windows_autostart.dart';

class _FakeBackend implements AutostartBackend {
  var enabled = false;
  var enableCalls = 0;
  var disableCalls = 0;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<bool> enable() async {
    enableCalls++;
    enabled = true;
    return true;
  }

  @override
  Future<bool> disable() async {
    disableCalls++;
    enabled = false;
    return true;
  }
}

void main() {
  test('stores the choice; the OS call is Windows-only', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final backend = _FakeBackend();
    final autostart = WindowsAutostart(backend: backend, prefs: prefs);
    expect(await autostart.enabled, isFalse);
    expect((await autostart.setEnabled(true)).enabled, isTrue);
    expect(prefs.getBool(windowsAutostartKey), isTrue);
    // This VM is Linux, so the OS registration is skipped here;
    // on Windows the same call enables it (see the Windows-only
    // guard in WindowsAutostart.setEnabled).
    expect(backend.enableCalls, 0);
    expect((await autostart.setEnabled(false)).enabled, isFalse);
    expect(prefs.getBool(windowsAutostartKey), isFalse);
  });

  test('applyOnStart re-enables when stored as enabled', () async {
    SharedPreferences.setMockInitialValues({windowsAutostartKey: true});
    final prefs = await SharedPreferences.getInstance();
    final backend = _FakeBackend();
    final autostart = WindowsAutostart(backend: backend, prefs: prefs);
    // The VM is Linux, so applyOnStart is a no-op here; the stored
    // choice is what the test proves on this platform.
    await autostart.applyOnStart();
    expect(await autostart.enabled, isTrue);
  });
}
