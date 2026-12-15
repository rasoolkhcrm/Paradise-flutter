// Background-processing gate (F-03, R-014, R-020, D-021).
//
// Background SMS work — the SMS receiver, the boot receiver and
// the background Flutter engine — may only start after the owner
// has unlocked with the PIN at least once with the permission gate
// complete. Before that moment the phone's SMS stays in the system
// inbox, untouched: no engine starts, no service starts, nothing
// is read, applied or deleted.
//
// The gate is one durable flag in SharedPreferences, [flagKey],
// set only by [PinLock] after a successful unlock (setup, PIN or
// fingerprint — the permission gate is its parent, so it has
// already passed by then). It is fail-closed everywhere it is
// read: absent, false or unreadable means no background work.
//
// The flag alone is not enough: the gate also requires a readable,
// valid PIN record. A wipe deletes the PIN record (and a PIN
// removal does the same), so even if the flag value itself
// survives, background processing stops the moment the PIN is
// gone — without any other file having to remember to clear the
// flag. A corrupt PIN record fails the gate the same way.
//
// The Android receivers read the same values natively (see
// ParadiseSmsReceiver, ParadiseBootReceiver and
// ParadiseForegroundService): the Dart SharedPreferences plugin
// stores key K as `flutter.K` in the `FlutterSharedPreferences`
// file (shared_preferences_android 2.5.x, default `flutter.`
// prefix), so the native read is
// `getBoolean("flutter.background_processing_enabled", false)`
// plus `getBoolean("flutter.pin_auth_set", false)` — the
// "a PIN is set" marker [SecurePinStore] maintains in
// SharedPreferences. The PIN record itself lives in secure
// storage (R-313) and the native side never sees it; the marker
// is what lets the receivers keep gating on "a PIN is set"
// after a wipe or PIN removal. Keep the key in sync with
// lib/auth/pin_store.dart.

import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The durable background-processing gate (F-03).
class BackgroundProcessingGate {
  /// SharedPreferences key for the flag. The Android receivers
  /// read this same value natively as
  /// `flutter.background_processing_enabled` (see the file header).
  static const String flagKey = 'background_processing_enabled';

  /// True only when the flag is set AND a valid PIN record exists.
  /// Never throws: any read or parse failure means "not enabled".
  /// [prefs] and [auth] are injectable so tests can use a fake
  /// store; production passes neither.
  static Future<bool> isEnabled({
    SharedPreferences? prefs,
    PinAuth? auth,
  }) async {
    try {
      final store = prefs ?? await SharedPreferences.getInstance();
      // F-14: a wipe in flight or partial awaiting resume
      // closes the gate in every isolate — the background
      // engine must not apply/enqueue SMS over a data set the
      // server is deleting (or has deleted).
      if (store.containsKey(DataEpoch.wipePendingKey)) {
        return false;
      }
      if (store.getBool(flagKey) != true) {
        return false;
      }
      final pinAuth = auth ??
          PinAuth(
            store: SecurePinStore(
              legacy: SharedPreferencesPinStore(prefs: store),
            ),
          );
      return await pinAuth.status == PinStatus.valid;
    } catch (_) {
      return false;
    }
  }

  /// Sets the flag. Called only from [PinLock] after a successful
  /// unlock, never from the permission gate and never from a
  /// background path. Returns false when the write failed; the
  /// app still opens, and background SMS stays gated until the
  /// next unlock retries the write. Never throws.
  static Future<bool> enable({SharedPreferences? prefs}) async {
    try {
      final store = prefs ?? await SharedPreferences.getInstance();
      return await store.setBool(flagKey, true);
    } catch (_) {
      return false;
    }
  }

  /// Clears the flag. Best-effort hygiene for wipe/PIN-removal
  /// paths; the gate does not depend on it (see the file header:
  /// a missing PIN record already fails the gate). Never throws.
  static Future<bool> disable({SharedPreferences? prefs}) async {
    try {
      final store = prefs ?? await SharedPreferences.getInstance();
      return await store.remove(flagKey);
    } catch (_) {
      return false;
    }
  }
}
