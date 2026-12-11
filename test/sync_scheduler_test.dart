// Sync upload trigger tests (R-019, D-019).
//
// The app has no manual sync button. Uploads happen when
// connectivity returns and right after a local change lands while
// online — never while offline, so a failed attempt always means the
// server rejected it, not that there is no internet. These tests
// fake the connectivity stream and prove each trigger.
//
// R-328: the last group fakes a lying plugin — connectivity_plus
// reporting `none` while a real HTTP probe says the internet works
// (the owner's VPN phone) — and proves every "offline" decision is
// now verified by the probe before it suppresses anything.

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/sync/sync_scheduler.dart';

/// Lets the scheduler's fire-and-forget triggers run.
Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late StreamController<List<ConnectivityResult>> connectivity;
  late int uploads;

  SyncUploadScheduler scheduler({
    Future<List<ConnectivityResult>> Function()? checkConnectivity,
    Future<int> Function()? upload,
    Future<bool> Function()? verifyOnline,
  }) {
    return SyncUploadScheduler(
      upload: upload ??
          () async {
            uploads++;
            return uploads;
          },
      connectivityStream: connectivity.stream,
      checkConnectivity:
          checkConnectivity ?? () async => [ConnectivityResult.none],
      verifyOnline: verifyOnline,
    );
  }

  setUp(() {
    connectivity = StreamController<List<ConnectivityResult>>();
    uploads = 0;
  });

  tearDown(() async {
    await connectivity.close();
  });

  test('starts offline and uploads nothing', () async {
    final s = scheduler();
    await s.start();
    await settle();
    expect(s.isOnline, isFalse);
    expect(uploads, 0);
  });

  test('uploads when connectivity returns', () async {
    final s = scheduler();
    await s.start();
    connectivity.add([ConnectivityResult.wifi]);
    await settle();
    expect(s.isOnline, isTrue);
    expect(uploads, 1);
    // Staying online uploads nothing more on its own.
    connectivity.add([ConnectivityResult.wifi]);
    await settle();
    expect(uploads, 1);
  });

  test('a local change uploads when online, not when offline', () async {
    final s = scheduler();
    await s.start();
    s.notifyLocalChange();
    await settle();
    expect(uploads, 0);

    connectivity.add([ConnectivityResult.mobile]);
    await settle();
    expect(uploads, 1);

    s.notifyLocalChange();
    await settle();
    expect(uploads, 2);
  });

  test('going offline and back online uploads again', () async {
    final s = scheduler();
    await s.start();
    connectivity.add([ConnectivityResult.wifi]);
    await settle();
    expect(uploads, 1);
    connectivity.add([ConnectivityResult.none]);
    await settle();
    expect(s.isOnline, isFalse);
    expect(uploads, 1);
    connectivity.add([ConnectivityResult.ethernet]);
    await settle();
    expect(uploads, 2);
  });

  test('starts online and uploads the queue at once', () async {
    final s = scheduler(
      checkConnectivity: () async => [ConnectivityResult.wifi],
    );
    await s.start();
    await settle();
    expect(s.isOnline, isTrue);
    expect(uploads, 1);
  });

  test('a trigger during an upload runs once right after', () async {
    final release = Completer<void>();
    var running = 0;
    final s = scheduler(
      checkConnectivity: () async => [ConnectivityResult.wifi],
      upload: () async {
        running++;
        await release.future;
        uploads++;
        return uploads;
      },
    );
    await s.start();
    await settle();
    expect(running, 1);
    // Two triggers while the first upload is still running.
    await s.triggerUpload();
    await s.triggerUpload();
    release.complete();
    await settle();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await settle();
    expect(uploads, 2);
  });

  test('an upload failure never throws out of the scheduler', () async {
    final s = scheduler(
      checkConnectivity: () async => [ConnectivityResult.wifi],
      upload: () async => throw Exception('server down'),
    );
    await s.start();
    await settle();
    // No throw, and a later trigger still runs.
    await s.triggerUpload();
    await settle();
  });

  group('R-328: a lying plugin is verified by a real probe', () {
    test('starts falsely offline: the probe uploads the queue', () async {
      final s = scheduler(verifyOnline: () async => true);
      await s.start();
      await settle();
      expect(s.isOnline, isTrue);
      expect(uploads, 1);
    });

    test('starts offline and the probe agrees: nothing uploads', () async {
      final s = scheduler(verifyOnline: () async => false);
      await s.start();
      await settle();
      expect(s.isOnline, isFalse);
      expect(uploads, 0);
    });

    test('an offline event the probe contradicts stays online', () async {
      final s = scheduler(verifyOnline: () async => true);
      await s.start();
      await settle();
      expect(uploads, 1);
      // The plugin now reports `none` — the VPN lie. The probe
      // contradicts it, so the scheduler must NOT flip to offline
      // (and must re-upload, exactly like a connectivity regain,
      // because everything queued while the plugin lied was never
      // uploaded).
      connectivity.add([ConnectivityResult.none]);
      await settle();
      expect(s.isOnline, isTrue);
      expect(uploads, 2);
    });

    test('an offline event the probe confirms goes offline', () async {
      final s = scheduler(verifyOnline: () async => false);
      await s.start();
      await settle();
      connectivity.add([ConnectivityResult.wifi]);
      await settle();
      expect(s.isOnline, isTrue);
      connectivity.add([ConnectivityResult.none]);
      await settle();
      expect(s.isOnline, isFalse);
    });

    test('a local change while falsely offline uploads via the probe',
        () async {
      var reallyOnline = false;
      final s = scheduler(verifyOnline: () async => reallyOnline);
      await s.start();
      await settle();
      expect(uploads, 0);
      // The owner's phone is on a VPN: connectivity says none but
      // the internet now works. The next local change verifies,
      // flips the state and uploads.
      reallyOnline = true;
      s.notifyLocalChange();
      await settle();
      expect(s.isOnline, isTrue);
      expect(uploads, 1);
    });

    test('a local change while genuinely offline stays queued', () async {
      final s = scheduler(verifyOnline: () async => false);
      await s.start();
      await settle();
      s.notifyLocalChange();
      await settle();
      expect(uploads, 0);
    });

    test('a probe that throws fails open and uploads', () async {
      final s = scheduler(
        verifyOnline: () async => throw Exception('probe crashed'),
      );
      await s.start();
      await settle();
      expect(s.isOnline, isTrue);
      expect(uploads, 1);
    });
  });
}
