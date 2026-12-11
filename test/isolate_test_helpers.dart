// Helpers for widget tests that trigger worker-isolate work
// (PIN hashing, P-09; device-key derivation, D-033).
//
// A testWidgets body runs in a zone where real async never
// completes: isolate replies, like dart:io, only arrive inside
// tester.runAsync (see test/data_wipe_test.dart). pumpAndSettle
// alone never waits for an isolate — it settles as soon as no
// frame is scheduled, while the isolate is still working — and
// a second auto-submit fired meanwhile is dropped by the
// widget's busy guard. So anything that hashes a PIN must run
// inside runAsync and be given real time until its visible
// effect lands; only then may the UI settle.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

/// Awaits [work] — a direct PIN or device-key call such as
/// `setPin` or `verify` — inside runAsync, so the isolate
/// reply can arrive in a testWidgets body. Use for direct calls
/// in the test body, never for UI interactions (use
/// [runIsolateInteraction] for those).
Future<T> runIsolateWork<T>(
  WidgetTester tester,
  Future<T> Function() work,
) async {
  // WidgetTester.runAsync reports Future<T?> (the callback
  // result is null only when the callback itself returns null,
  // which a non-nullable T never does).
  return await tester.runAsync(work) as T;
}

/// Runs [interact] (taps, text entry) inside runAsync, then
/// waits in real time until [done] is true — polling every
/// 50 ms, up to 10 s — and settles the UI. [done] must read
/// state the interaction changes when its isolate work lands,
/// for example a store record, an `onUnlocked` flag, or a
/// preference written after the work (a device key stored
/// fire-and-forget lands after the record it follows, so a
/// record alone is too early a signal for those). Never use a
/// finder as [done]: finders only update after a pump.
Future<void> runIsolateInteraction(
  WidgetTester tester,
  Future<void> Function() interact,
  FutureOr<bool> Function() done,
) async {
  await tester.runAsync(() async {
    await interact();
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!(await done()) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });
  await tester.pumpAndSettle();
}
