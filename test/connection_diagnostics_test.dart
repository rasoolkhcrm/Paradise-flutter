// Connection diagnostics and legacy-person outbox drop tests
// (R-268, R-269, R-285, R-286, R-287).
//
// R-268: the notification still said "offline" on v1.3.1 even
// though the R-255 listener was in place — because the connect
// itself never succeeded on the owner's slow network path and
// every failure was swallowed silently (initialize() returned
// false with no record of why). initialize() now records every
// attempt (last attempt, last success, last error kind) and runs
// a lightweight reachability probe before the heavy GoTrue
// restore, and the Settings page shows those diagnostics live.
//
// R-269: sync-ingest v6 rejects a legacy 'person' entry with a
// clean 400, but the uploader kept it queued with a growing
// attempt count and re-fired the repeated-failure notification
// at 3 attempts. The uploader now DROPS entries the server no
// longer accepts, and legacy person deletes resolve locally
// (trash_record only, no server-row delete).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/phase5_sync.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';

const _packageInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/package_info',
);

OutboxEntry _entry(String entity, String payloadJson) {
  return OutboxEntry(
    id: 'test-$entity',
    entity: entity,
    entityId: '11111111-1111-4111-8111-111111111111',
    payloadJson: payloadJson,
    createdAtMillis: 0,
  );
}

void main() {
  group('SupabaseService connection diagnostics (R-268)', () {
    setUp(SupabaseService.resetDiagnosticsForTest);
    tearDown(SupabaseService.resetDiagnosticsForTest);

    test('a failed probe records unreachable and never reaches Supabase',
        () async {
      var probeCalled = false;
      final ok = await SupabaseService.instance.initialize(
        reachabilityProbe: () async {
          probeCalled = true;
          return false;
        },
      );

      expect(ok, isFalse);
      expect(probeCalled, isTrue);
      expect(SupabaseService.lastErrorKind, 'unreachable');
      expect(SupabaseService.connectAttempts, 1);
      expect(SupabaseService.lastAttemptAt, isNotNull);
      expect(SupabaseService.lastSuccessfulConnectAt, isNull);
      expect(SupabaseService.isConnected.value, isFalse);
    });

    test('a reachable probe with no anon key records no_key', () async {
      // No .env file exists under test and no --dart-define key
      // is passed, so the key check fails before any network
      // call to Supabase itself.
      final ok = await SupabaseService.instance.initialize(
        reachabilityProbe: () async => true,
      );

      expect(ok, isFalse);
      expect(SupabaseService.lastErrorKind, 'no_key');
      expect(SupabaseService.connectAttempts, 1);
    });

    test('a probe that merely times out still attempts the connect (R-328)',
        () async {
      // The owner's network path (Iran + VPN) can need 10-20 s for
      // a real answer; a probe that merely times out is NOT proof
      // the path is down, so initialize must still proceed past it
      // instead of recording unreachable forever. Here it stops at
      // the key check — the stage right after the probe — which
      // proves the fall-through. (Costs the real 10 s probe timeout;
      // there is no injectable clock for it.)
      final neverCompletes = Completer<bool>();
      final ok = await SupabaseService.instance.initialize(
        reachabilityProbe: () => neverCompletes.future,
      );

      expect(ok, isFalse);
      expect(SupabaseService.lastErrorKind, 'no_key');
      expect(SupabaseService.connectAttempts, 1);
      expect(SupabaseService.isConnected.value, isFalse);
    });

    test('errorKindFor maps timeouts and network errors', () {
      expect(
        SupabaseService.errorKindFor(Exception('x'), timedOut: true),
        'timeout',
      );
      expect(
        SupabaseService.errorKindFor(
          Exception('SocketException: Failed host lookup'),
        ),
        'dns',
        reason: 'a failed host lookup is DNS, not the server',
      );
      expect(
        SupabaseService.errorKindFor(
          Exception(
            'SocketException: Connection failed '
            '(OS Error: Permission denied, errno = 13)',
          ),
        ),
        'permission',
        reason: 'Android refused the socket itself: the app has '
            'no INTERNET permission (R-285), not a network outage',
      );
      expect(
        SupabaseService.errorKindFor(Exception('TimeoutException')),
        'timeout',
      );
      expect(
        SupabaseService.errorKindFor(Exception('something else')),
        'failed',
      );
    });

    test('errorKindFor maps a 401 with a skewed clock to clock_skew (P-11)',
        () {
      // A 401 while the measured skew is beyond the proof
      // window: the phone clock is wrong, not the key.
      expect(
        SupabaseService.errorKindFor(
          Exception('sync-ingest did not confirm the batch (status 401)'),
          clockSkewBeyondWindow: true,
        ),
        'clock_skew',
      );
      expect(
        SupabaseService.errorKindFor(
          const SyncIngestException('unauthorized', status: 401),
          clockSkewBeyondWindow: true,
        ),
        'clock_skew',
      );
      // The same 401 with a correct clock stays a plain
      // failure: a bad key must never be misreported as a
      // clock problem.
      expect(
        SupabaseService.errorKindFor(
          const SyncIngestException('unauthorized', status: 401),
        ),
        'failed',
      );
      // And a skewed clock alone does not re-label other errors.
      expect(
        SupabaseService.errorKindFor(
          Exception('SocketException: Connection failed'),
          clockSkewBeyondWindow: true,
        ),
        'unreachable',
      );
    });

    test('a 401 upload with a skewed clock records clock_skew', () async {
      ClockSkew.recordServerDate(
        DateTime.now().add(const Duration(hours: 1)),
      );
      addTearDown(ClockSkew.resetForTest);
      SupabaseService.instance.markInitializedForTest();
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('transaction', '{"amount_rial":100}'));

      final confirmed = await SupabaseService.instance.uploadOutbox(
        outbox,
        registerDevice: () async => true,
        ingestEntries: (entries) async {
          throw const SyncIngestException(
            'sync-ingest did not confirm the batch (status 401)',
            status: 401,
          );
        },
      );

      expect(confirmed, 0);
      expect(outbox.pendingCount, 1);
      expect(SupabaseService.lastErrorKind, 'clock_skew');
    });
  });

  group('legacy person outbox entries are dropped, not retried (R-269)', () {
    test('isLegacyDroppedEntry drops person and people-deletes only', () {
      expect(
        SupabaseService.isLegacyDroppedEntry(
          _entry('person', '{"name":"x"}'),
        ),
        isTrue,
      );
      expect(
        SupabaseService.isLegacyDroppedEntry(
          _entry(
            'delete',
            jsonEncode({
              'table': 'people',
              'id': '11111111-1111-4111-8111-111111111111',
            }),
          ),
        ),
        isTrue,
      );
      expect(
        SupabaseService.isLegacyDroppedEntry(
          _entry(
            'delete',
            jsonEncode({
              'table': 'properties',
              'id': '11111111-1111-4111-8111-111111111111',
            }),
          ),
        ),
        isFalse,
      );
      expect(
        SupabaseService.isLegacyDroppedEntry(
          _entry('transaction', '{"amount_rial":100}'),
        ),
        isFalse,
      );
      expect(
        SupabaseService.isLegacyDroppedEntry(
          _entry('trash_record', '{"kind":"person"}'),
        ),
        isFalse,
        reason: 'a person trash_record still uploads: the server '
            'accepts any non-empty trash kind',
      );
      expect(
        SupabaseService.isLegacyDroppedEntry(
          _entry('delete', 'not-json'),
        ),
        isFalse,
      );
    });

    test('uploadOutbox drops legacy entries even while uninitialized',
        () async {
      final outbox = SyncOutbox();
      outbox.enqueue(_entry('person', '{"name":"x"}'));
      outbox.enqueue(
        _entry(
          'delete',
          jsonEncode({
            'table': 'people',
            'id': '11111111-1111-4111-8111-111111111111',
          }),
        ),
      );
      final kept = _entry('transaction', '{"amount_rial":100}');
      outbox.enqueue(kept);

      // The service is not initialized in tests, so no upload is
      // attempted at all — but the legacy entries must still be
      // gone afterwards, and the real entry must still be queued.
      final confirmed = await SupabaseService.instance.uploadOutbox(outbox);

      expect(confirmed, 0);
      expect(outbox.pendingCount, 1);
      expect(outbox.entries.single.entity, 'transaction');
    });

    test('legacy person deletes resolve locally: trash only, no delete', () {
      final record = TrashRecord(
        id: 'rec1',
        kind: 'person',
        entityId: 'person1',
        data: const {'name': 'x'},
        deletedAtMillis: 0,
      );

      final entries = deleteEntriesForTrash(record);

      expect(entries.length, 1);
      expect(entries.single.entity, 'trash_record');
    });

    test('deleteSyncEntry refuses the dropped people table', () {
      expect(
        () => deleteSyncEntry('people', 'person1'),
        throwsArgumentError,
      );
      expect(
        () => deleteSyncEntry('properties', 'prop1'),
        returnsNormally,
      );
    });
  });

  group('Settings connection diagnostics view (R-268)', () {
    setUp(SupabaseService.resetDiagnosticsForTest);
    tearDown(() {
      SupabaseService.resetDiagnosticsForTest();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_packageInfoChannel, null);
    });

    Future<void> pumpSettings(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_packageInfoChannel, (call) async {
        return <String, dynamic>{
          'appName': 'Paradise',
          'packageName': 'com.paradise.paradise',
          'version': '1.0.0',
          'buildNumber': '8',
          'buildSignature': '',
        };
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: const SettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows offline, last error and never-connected',
        (tester) async {
      SupabaseService.lastErrorKind = 'unreachable';
      SupabaseService.lastAttemptAt = DateTime(2026, 12, 11, 1, 56);

      await pumpSettings(tester);

      expect(find.text('وضعیت اتصال'), findsOneWidget);
      expect(find.text('آفلاین'), findsOneWidget);
      expect(find.text('هرگز'), findsOneWidget);
      expect(
        find.text('سرور در دسترس نیست؛ اینترنت یا فیلترشکن را بررسی کنید'),
        findsOneWidget,
      );
      expect(find.text('خیر'), findsOneWidget);
    });

    testWidgets('shows the clock-skew message in Persian (P-11)',
        (tester) async {
      SupabaseService.lastErrorKind = 'clock_skew';
      SupabaseService.lastAttemptAt = DateTime(2026, 12, 11, 1, 56);

      await pumpSettings(tester);

      expect(find.text('وضعیت اتصال'), findsOneWidget);
      expect(find.text('آفلاین'), findsOneWidget);
      expect(
        find.text(
          'ساعت گوشی با سرور هماهنگ نیست؛ ساعت را روی خودکار بگذارید و دوباره تلاش کنید',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows connected and the last success in Jalali',
        (tester) async {
      final success = DateTime(2026, 12, 11, 1, 56);
      SupabaseService.isConnected.value = true;
      SupabaseService.lastSuccessfulConnectAt = success;
      SupabaseService.lastErrorKind = null;

      await pumpSettings(tester);

      expect(find.text('متصل'), findsOneWidget);
      expect(
        find.text(
          formatDateTimeMillis(success.millisecondsSinceEpoch, 'fa'),
        ),
        findsOneWidget,
      );
      expect(find.text('—'), findsOneWidget);
    });

    testWidgets('shows the server host and a retry button (R-286)',
        (tester) async {
      await pumpSettings(tester);

      expect(
          find.text('نشانی سرور همگام‌سازی (برای عیب‌یابی)'), findsOneWidget);
      expect(
        find.text('rswkfachflzbpzzhhesg.supabase.co'),
        findsOneWidget,
      );
      expect(find.text('تلاش دوباره برای اتصال'), findsOneWidget);
    });

    testWidgets('a long error text wraps instead of overflowing (R-287)',
        (tester) async {
      // The exact text from the owner's phone: it used to run off
      // the card and clip the label itself ("آخرین خطا" rendered
      // as "خرین خطا"). At 360 px wide it must wrap, not overflow.
      SupabaseService.lastErrorKind = 'unreachable';

      await pumpSettings(tester);

      expect(
        find.text('سرور در دسترس نیست؛ اینترنت یا فیلترشکن را بررسی کنید'),
        findsOneWidget,
      );
      expect(find.text('آخرین خطا'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Registration diagnostics (D-106 open first registration)', () {
    Future<void> pumpSettingsWith(
      WidgetTester tester,
      Map<String, Object> initialValues,
    ) async {
      SharedPreferences.setMockInitialValues(initialValues);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_packageInfoChannel, (call) async {
        return <String, dynamic>{
          'appName': 'Paradise',
          'packageName': 'com.paradise.paradise',
          'version': '1.0.0',
          'buildNumber': '8',
          'buildSignature': '',
        };
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          theme: paradiseLightTheme(),
          home: const SettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows the honest not-registered state, no code UI',
        (tester) async {
      await pumpSettingsWith(tester, <String, Object>{});

      expect(find.text('دستگاه در سرور ثبت شده'), findsOneWidget);
      expect(find.text('خیر'), findsOneWidget);
      // The one-time bootstrap code is gone (R-334): nothing to
      // enter, no dialog, no button — registration happens by
      // itself on the next online sync.
      expect(find.text('وارد کردن کد راه‌اندازی'), findsNothing);
      expect(find.textContaining('کد یک‌بارمصرف'), findsNothing);
    });

    testWidgets('shows the registered state once confirmed', (tester) async {
      await pumpSettingsWith(
        tester,
        <String, Object>{'sync_key_registered': true},
      );

      expect(find.text('بله'), findsOneWidget);
      expect(find.text('وارد کردن کد راه‌اندازی'), findsNothing);
    });
  });
}
