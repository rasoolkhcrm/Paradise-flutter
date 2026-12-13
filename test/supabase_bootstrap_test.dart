// Supabase bootstrap tests (R-028, D-015).
//
// Regression test for the bug the owner reported on v0.1.0
// (2026-12-10): after confirming auto-start in the permission
// gate, the app showed only a bare loading spinner forever.
// The cause was verified in code: SupabaseBootstrap awaited an
// initialize that never returned (Supabase.initialize() can hang
// indefinitely on a slow or blocked network), so the spinner
// never left.
//
// The design is now stronger (owner clarification, 2026-12-10):
// the app opens OFFLINE immediately — the bootstrap shows its
// child on the first frame with NO loading spinner and NO await
// before the first frame. Supabase is initialized in the
// background (fire-and-forget) and, if the first attempt fails,
// retried with a growing backoff until it connects, and then the
// sync outbox is uploaded.
//
// These tests prove: the child is shown immediately even when
// initialize never completes; a failing initialize is retried
// until it succeeds and onConnected fires; and a failing
// initialize never shows a spinner. They use an injected
// initialize function, so no real Supabase connection is
// attempted.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/supabase/supabase_bootstrap.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('shows the child immediately, even when initialize hangs',
      (tester) async {
    // An initialize that never completes, like a hung
    // Supabase.initialize() on a blocked network.
    Future<bool> neverCompletes() => Completer<bool>().future;

    await tester.pumpWidget(
      MaterialApp(
        home: SupabaseBootstrap(
          initialize: neverCompletes,
          child: const Text('accounts'),
        ),
      ),
    );

    // The child is there on the very first frame — no spinner,
    // no waiting at all.
    expect(find.text('accounts'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Even after the 60-second per-attempt timeout window
    // (R-268: raised from 10 seconds, so a slow connect is not
    // cut off), nothing changes on screen: the app just keeps
    // working offline.
    await tester.pump(const Duration(seconds: 61));
    expect(find.text('accounts'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Dispose the bootstrap so its retry timer does not outlive
    // the test: the loop stops instead of scheduling the next
    // attempt.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('retries a failing initialize until it connects', (tester) async {
    var attempts = 0;
    var connected = false;
    Future<bool> failTwiceThenSucceed() async {
      attempts++;
      return attempts >= 3;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: SupabaseBootstrap(
          initialize: failTwiceThenSucceed,
          retryDelays: const [Duration.zero, Duration.zero],
          onConnected: () => connected = true,
          child: const Text('accounts'),
        ),
      ),
    );

    // The child is shown immediately while the background
    // connect is still retrying.
    expect(find.text('accounts'), findsOneWidget);

    // Flush the background retry loop: first attempt fails,
    // second fails, third succeeds.
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(attempts, 3);
    expect(connected, isTrue);
    expect(find.text('accounts'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('shows the child immediately when initialize fails',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SupabaseBootstrap(
          initialize: () async => false,
          retryDelays: const [Duration(seconds: 60)],
          child: const Text('accounts'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('accounts'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('uploads the outbox after the background connect succeeds',
      (tester) async {
    // The automatic upload trigger (R-019, D-019): the first
    // successful background connect uploads the queued outbox.
    var attempts = 0;
    Future<bool> failOnceThenSucceed() async {
      attempts++;
      return attempts >= 2;
    }

    final outbox = SyncOutbox();
    outbox.enqueue(
      const OutboxEntry(
        id: 'sync-tx-doc-1',
        entity: 'transaction',
        entityId: '11111111-1111-5111-8111-111111111111',
        payloadJson: '{"id":"x"}',
        createdAtMillis: 1765234567000,
      ),
    );
    var uploadCalls = 0;
    SyncOutbox? uploaded;
    Future<int> fakeUpload(SyncOutbox o) async {
      uploadCalls++;
      uploaded = o;
      return 1;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: SupabaseBootstrap(
          initialize: failOnceThenSucceed,
          retryDelays: const [Duration.zero],
          outbox: outbox,
          uploadOutbox: fakeUpload,
          child: const Text('accounts'),
        ),
      ),
    );

    // Flush the background retry loop: first attempt fails, second
    // succeeds and uploads.
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(attempts, 2);
    expect(uploadCalls, 1);
    expect(identical(uploaded, outbox), isTrue);
    expect(find.text('accounts'), findsOneWidget);
  });

  test('repeated-failure threshold fires exactly at 3 attempts', () {
    // An entry that failed twice and fails a third time is the one
    // the owner hears about (R-020); earlier and later failures do
    // not notify again.
    expect(SupabaseService.reachesRepeatedFailureThreshold(0), isFalse);
    expect(SupabaseService.reachesRepeatedFailureThreshold(1), isFalse);
    expect(SupabaseService.reachesRepeatedFailureThreshold(2), isTrue);
    expect(SupabaseService.reachesRepeatedFailureThreshold(3), isFalse);
  });

  testWidgets(
      'refreshes the service notification when the connection flips '
      'to connected (R-255)', (tester) async {
    // Regression test for the owner's v1.2.0 report (2026-12-10):
    // the lock screen kept saying "آفلاین" even after the app had
    // connected, because nothing listened to
    // SupabaseService.isConnected — the notification was only
    // refreshed at discrete moments (connect callback, page loads).
    // Here the background connect NEVER succeeds (initialize
    // always returns false), so the only way the notification can
    // report "connected" is the live listener: flip the static
    // state by hand and the notification must update.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SupabaseService.isConnected.value = false;
    // Widget tests run on the host OS, where the channel does not
    // exist: without this override, updateServiceNotification
    // returns early and nothing ever reaches the mocked channel.
    BackgroundService.androidOverride = true;
    addTearDown(() {
      BackgroundService.androidOverride = null;
      SupabaseService.isConnected.value = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('paradise/android/background'),
        null,
      );
    });

    final pushed = <Map<String, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('paradise/android/background'),
      (MethodCall call) async {
        if (call.method == 'updateServiceNotification') {
          pushed.add(Map<String, Object?>.from(
              call.arguments as Map<Object?, Object?>));
        }
        return null;
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SupabaseBootstrap(
          initialize: () async => false,
          retryDelays: const [Duration(seconds: 60)],
          child: const Text('accounts'),
        ),
      ),
    );
    await tester.pump();
    expect(pushed, isEmpty,
        reason: 'nothing is connected yet, so nothing is pushed');

    // The connection flips to connected at an arbitrary moment —
    // no page load, no connect callback. The listener must push
    // the live state to the notification on its own.
    SupabaseService.isConnected.value = true;
    await tester.pump();
    await tester.pump();

    expect(pushed, isNotEmpty,
        reason: 'the listener must refresh the notification on the flip');
    // R-345: the headline is the monitoring line and the
    // technical service name never appears.
    expect(pushed.last['title'], 'پایش پیامک فعال است');
    expect(pushed.last['status'], 'متصل • در حال بررسی پیامک‌ها');
    expect(pushed.last['body'], 'متصل • در حال بررسی پیامک‌ها');
    expect(pushed.last['connected'], isTrue);
  });
}
