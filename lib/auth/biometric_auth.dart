// Biometric unlock for the PIN lock screen (R-252).
//
// The lock screen offers fingerprint unlock next to the PIN
// keypad. This file is the seam that makes it testable: the real
// implementation wraps `local_auth`, tests inject a fake.
//
// Security notes:
//   - Biometrics never replace the PIN: the PIN hash stays the
//     only credential, and the device sync key is still derived
//     from the PIN. A biometric unlock only opens the app when a
//     device sync key is already stored from an earlier PIN
//     unlock (see PinLock._tryBiometric); without one, the owner
//     must enter the PIN once first. So biometrics can never
//     skip device registration.
//   - The PIN itself is never passed to, or read from, the
//     biometric API. Nothing here stores or exposes it.
//   - `biometricOnly: true` means the system prompt may not fall
//     back to a device PIN/pattern inside the biometric sheet:
//     the app's own PIN keypad is the fallback, on the lock
//     screen itself.

import 'package:local_auth/local_auth.dart';

/// Biometric authentication, injectable so widget tests can fake
/// the sensor without a device.
abstract class BiometricAuth {
  /// True when this device can do biometric authentication (a
  /// sensor exists, the OS supports it, and biometrics are
  /// enrolled). False on devices without biometrics and in tests
  /// without a sensor.
  Future<bool> get isAvailable;

  /// Shows the system biometric prompt. True when the owner
  /// authenticated; false when they cancelled, it failed, or the
  /// sensor is unavailable. Never throws.
  Future<bool> authenticate();
}

/// The real implementation, on top of `local_auth`.
class LocalAuthBiometricAuth implements BiometricAuth {
  LocalAuthBiometricAuth([LocalAuthentication? auth])
      : _auth = auth ?? LocalAuthentication();

  final LocalAuthentication _auth;

  @override
  Future<bool> get isAvailable async {
    try {
      if (!await _auth.canCheckBiometrics) {
        return false;
      }
      return await _auth.isDeviceSupported();
    } catch (_) {
      // No sensor, no platform plugin (widget tests, Windows
      // without Hello): biometrics are simply unavailable.
      return false;
    }
  }

  @override
  Future<bool> authenticate() async {
    try {
      return await _auth.authenticate(
        localizedReason:
            'برای باز شدن پارادایس، اثر انگشت خود را وارد کنید.',
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
    } catch (_) {
      return false;
    }
  }
}
