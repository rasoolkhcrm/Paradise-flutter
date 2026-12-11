// One shared "is the device online?" check for UI that cannot
// continue offline (the map picker and the property form's location
// section, R-085): map tiles need the internet, so when this says
// offline the page asks the owner to go online instead of offering
// a manual workaround. The check is injectable so widget tests can
// fake offline/online without a real network or platform channel.
// A check that throws (for example no platform channel in a widget
// test) fails open — online — matching the upload scheduler's
// fail-open rule: an undetermined connection must never block a
// page that could work.
//
// R-328, the VPN hole in the fast path: connectivity_plus only
// reports what the OS network stack exposes, and on many Android
// devices with an active VPN tunnel (routine in Iran) it reports
// `none` while the internet actually works — the owner saw exactly
// that: the data-wipe gate said "دستگاه آفلاین است" with the VPN
// key showing in the status bar. So when the OS reports no
// connection the answer is no longer trusted directly: a real HTTP
// probe (probeRealInternet) runs first, and only when NO endpoint
// answers at all is the device declared offline. Any HTTP answer at
// all — even an error status — proves the network path works.
library;

import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import 'package:paradise/supabase/paradise_supabase_url.dart';

/// True when the device has a usable network connection.
///
/// Fast path: any interface the OS reports (Wi-Fi, cellular,
/// ethernet, VPN). Fallback when the OS reports none: a real HTTP
/// probe, because a VPN tunnel can hide the active network from
/// connectivity_plus while the internet works. A probe that throws
/// fails open — the same rule a throwing plugin follows.
Future<bool> isDeviceOnline({
  Future<bool> Function()? checkOnline,
  Future<bool> Function()? probeInternet,
}) async {
  if (checkOnline != null) {
    try {
      return await checkOnline();
    } catch (_) {
      return true;
    }
  }
  final probe = probeInternet ?? probeRealInternet;
  return resolveDeviceOnline(
    checkConnectivity: () => Connectivity().checkConnectivity(),
    probe: probe,
  );
}

/// The offline-decision policy, split out so tests can drive it
/// with fakes instead of the real plugin: any reported interface
/// means online; `none` means whatever the real probe says; a
/// throwing check or a throwing probe fails open (undetermined
/// never blocks a page that could work).
@visibleForTesting
Future<bool> resolveDeviceOnline({
  required Future<List<ConnectivityResult>> Function() checkConnectivity,
  required Future<bool> Function() probe,
}) async {
  List<ConnectivityResult> results;
  try {
    results = await checkConnectivity();
  } catch (_) {
    return true;
  }
  if (results.any((r) => r != ConnectivityResult.none)) {
    return true;
  }
  try {
    return await probe();
  } catch (_) {
    return true;
  }
}

/// Endpoints probed in order (R-328). The app's own Supabase auth
/// health endpoint comes first — any answer from it proves both the
/// internet and the sync server path work. Cloudflare's and
/// Google's connectivity endpoints follow: a VPN whose exit cannot
/// reach AWS must still be detected as online, and the domestic
/// Iranian network reaches Cloudflare far more often than Google.
const List<String> _probeUrls = [
  '$paradiseSupabaseUrl/auth/v1/health',
  'https://cp.cloudflare.com/generate_204',
  'https://www.gstatic.com/generate_204',
];

/// A real reachability probe: GETs each endpoint until ANY HTTP
/// response arrives (status does not matter — 204, 401, 404, 5xx
/// all prove the path is up). Answers nothing only when every
/// endpoint stays silent, which on a phone means genuinely offline
/// (or a network so broken that map tiles and sync would fail
/// anyway). Injectable through isDeviceOnline's [probeInternet] so
/// tests can fake both outcomes without a real network.
Future<bool> probeRealInternet() async {
  for (final url in _probeUrls) {
    final client = HttpClient();
    try {
      client.connectionTimeout = const Duration(seconds: 4);
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 6));
      final response = await request.close().timeout(
            const Duration(seconds: 6),
          );
      // Drain the (tiny) body so the connection closes cleanly.
      await response.drain<void>().timeout(const Duration(seconds: 3));
      return true;
    } catch (_) {
      // This endpoint stayed silent: try the next one.
    } finally {
      client.close();
    }
  }
  return false;
}
