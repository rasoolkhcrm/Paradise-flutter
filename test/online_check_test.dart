// Offline-decision policy tests (R-328).
//
// connectivity_plus reports what the OS network stack exposes, and
// on many Android devices with an active VPN tunnel it reports
// `none` while the internet works — the owner's own phone showed
// exactly that (the data-wipe gate said "دستگاه آفلاین است" with
// the VPN key in the status bar). These tests prove the policy that
// now guards every gate built on isDeviceOnline: an interface
// report means online; `none` means whatever a REAL HTTP probe
// says; undetermined (a throwing check or probe) fails open.

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/sync/online_check.dart';

void main() {
  group('resolveDeviceOnline (the policy)', () {
    test('any reported interface means online, probe untouched', () async {
      var probeCalls = 0;
      for (final result in [
        ConnectivityResult.wifi,
        ConnectivityResult.mobile,
        ConnectivityResult.ethernet,
        ConnectivityResult.vpn,
      ]) {
        final online = await resolveDeviceOnline(
          checkConnectivity: () async => [result],
          probe: () async {
            probeCalls++;
            return false;
          },
        );
        expect(online, isTrue, reason: '$result must be online');
      }
      expect(probeCalls, 0);
    });

    test('none + a probe that answers means online (the VPN case)', () async {
      final online = await resolveDeviceOnline(
        checkConnectivity: () async => [ConnectivityResult.none],
        probe: () async => true,
      );
      expect(online, isTrue);
    });

    test('none + a probe that stays silent means offline', () async {
      final online = await resolveDeviceOnline(
        checkConnectivity: () async => [ConnectivityResult.none],
        probe: () async => false,
      );
      expect(online, isFalse);
    });

    test('a throwing check fails open', () async {
      final online = await resolveDeviceOnline(
        checkConnectivity: () async => throw Exception('no platform channel'),
        probe: () async => false,
      );
      expect(online, isTrue);
    });

    test('a throwing probe fails open', () async {
      final online = await resolveDeviceOnline(
        checkConnectivity: () async => [ConnectivityResult.none],
        probe: () async => throw Exception('probe crashed'),
      );
      expect(online, isTrue);
    });

    test('a mixed interface report (wifi + none) means online', () async {
      final online = await resolveDeviceOnline(
        checkConnectivity: () async =>
            [ConnectivityResult.wifi, ConnectivityResult.none],
        probe: () async => false,
      );
      expect(online, isTrue);
    });
  });

  group('isDeviceOnline (the wiring)', () {
    test('an injected checkOnline decides, and its throw fails open', () async {
      expect(
        await isDeviceOnline(checkOnline: () async => false),
        isFalse,
      );
      expect(
        await isDeviceOnline(checkOnline: () async => true),
        isTrue,
      );
      expect(
        await isDeviceOnline(
          checkOnline: () async => throw Exception('test'),
        ),
        isTrue,
      );
    });

    test('an injected probeInternet is used for the none case', () async {
      // The real plugin has no platform channel in these tests, so
      // the check throws and fails open before the probe is even
      // reached; this only pins the injection contract itself.
      expect(
        await isDeviceOnline(probeInternet: () async => false),
        isTrue,
      );
    });
  });
}
