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
  // Platform is injected (audit Low, batch 11): assertions no
  // longer depend on the host OS the suite happens to run on.
  test('on Windows the OS backend is called and stored', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final backend = _FakeBackend();
    final autostart =
        WindowsAutostart(backend: backend, prefs: prefs, isWindows: true);
    expect(await autostart.enabled, isFalse);
    expect((await autostart.setEnabled(true)).enabled, isTrue);
    expect(backend.enableCalls, 1);
    expect(prefs.getBool(windowsAutostartKey), isTrue);
    expect((await autostart.setEnabled(false)).enabled, isFalse);
    expect(backend.disableCalls, 1);
    expect(prefs.getBool(windowsAutostartKey), isFalse);
  });

  test('off Windows the OS backend is never called', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final backend = _FakeBackend();
    final autostart =
        WindowsAutostart(backend: backend, prefs: prefs, isWindows: false);
    await autostart.setEnabled(true);
    expect(backend.enableCalls, 0);
    await autostart.applyOnStart();
    expect(backend.enableCalls, 0);
  });

  test('applyOnStart refreshes the OS entry when stored enabled', () async {
    SharedPreferences.setMockInitialValues({windowsAutostartKey: true});
    final prefs = await SharedPreferences.getInstance();
    final backend = _FakeBackend()..enabled = true;
    final autostart =
        WindowsAutostart(backend: backend, prefs: prefs, isWindows: true);
    await autostart.applyOnStart();
    expect(await autostart.enabled, isTrue);
  });
}
