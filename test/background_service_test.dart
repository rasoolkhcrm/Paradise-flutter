// Background service and notification tests (R-020, D-020, D-021).
//
// The Dart side talks to Android through the
// `paradise/android/background` MethodChannel. These tests mock the
// channel and prove the exact method calls — and, for notifications,
// that no amount ever appears in a title or body: a notification
// carries the bank name and the direction only.
//
// The channel calls are Android-only in production, so the tests set
// [BackgroundService.androidOverride] to true to exercise them on
// the host, and prove the no-op path with the override off.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/notifications/paradise_notifications.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('paradise/android/background');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    BackgroundService.androidOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'isServiceRunning') {
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    BackgroundService.androidOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('start calls startForegroundService on the channel', () async {
    await BackgroundService.start();
    expect(calls, hasLength(1));
    expect(calls.single.method, 'startForegroundService');
  });

  test('stop calls stopForegroundService on the channel', () async {
    await BackgroundService.stop();
    expect(calls.single.method, 'stopForegroundService');
  });

  test('isRunning reads the channel answer', () async {
    expect(await BackgroundService.isRunning(), isTrue);
    expect(calls.single.method, 'isServiceRunning');
  });

  test('without the channel, every call is a silent no-op', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await BackgroundService.start();
    await BackgroundService.stop();
    expect(await BackgroundService.isRunning(), isFalse);
    await BackgroundService.showNotification(
      title: 'Paradise',
      body: 'x',
      kind: 'transaction',
    );
  });

  test('without Android, start is a no-op and never touches the channel',
      () async {
    BackgroundService.androidOverride = false;
    await BackgroundService.start();
    await BackgroundService.showNotification(
      title: 'Paradise',
      body: 'x',
      kind: 'transaction',
    );
    expect(calls, isEmpty);
  });

  group('ParadiseNotifications', () {
    test('transaction notification: bank name and direction, no amount',
        () async {
      String? sentBody;
      String? sentTitle;
      String? sentKind;
      final notifications = ParadiseNotifications(
        sender: ({
          required String title,
          required String body,
          required String kind,
          String? itemKey,
        }) async {
          sentTitle = title;
          sentBody = body;
          sentKind = kind;
        },
      );
      await notifications.showTransaction(
        bankName: 'بانک تجارت',
        moneyIn: true,
      );
      expect(sentTitle, 'تراکنش جدید');
      expect(sentKind, 'transaction');
      expect(sentBody, contains('بانک تجارت'));
      expect(sentBody, contains('واریز'));
      // No amount anywhere: the body carries no digits at all.
      expect(RegExp(r'[0-9۰-۹]').hasMatch(sentBody!), isFalse);
    });

    test('withdrawal says برداشت, not واریز', () async {
      String? sentBody;
      final notifications = ParadiseNotifications(
        sender: ({
          required String title,
          required String body,
          required String kind,
          String? itemKey,
        }) async {
          sentBody = body;
        },
      );
      await notifications.showTransaction(
        bankName: 'بانک ملت',
        moneyIn: false,
      );
      expect(sentBody, contains('برداشت'));
      expect(sentBody, isNot(contains('واریز')));
      expect(RegExp(r'[0-9۰-۹]').hasMatch(sentBody!), isFalse);
    });

    test('sync problem notification names no amount or account', () async {
      String? sentBody;
      String? sentKind;
      final notifications = ParadiseNotifications(
        sender: ({
          required String title,
          required String body,
          required String kind,
          String? itemKey,
        }) async {
          sentBody = body;
          sentKind = kind;
        },
      );
      await notifications.showSyncProblem(failedCount: 2);
      expect(sentKind, 'sync');
      expect(sentBody, contains('همگام‌سازی'));
      // No money figure: the body must not look like an amount.
      expect(sentBody, isNot(contains('ریال')));
      expect(sentBody, isNot(contains('تومان')));
    });

    test('default sender posts through the background channel', () async {
      await ParadiseNotifications.instance.showTransaction(
        bankName: 'بانک تجارت',
        moneyIn: true,
      );
      expect(calls, hasLength(1));
      expect(calls.single.method, 'showNotification');
      final args = calls.single.arguments as Map;
      expect(args['kind'], 'transaction');
      expect(args['title'], 'تراکنش جدید');
      final body = args['body'] as String;
      expect(body, contains('بانک تجارت'));
      expect(body, contains('واریز'));
      expect(RegExp(r'[0-9۰-۹]').hasMatch(body), isFalse);
    });
  });
}
