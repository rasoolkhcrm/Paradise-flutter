// Persistent service notification tests (R-244, D-043).
//
// The text must prove the real state — connected or honestly
// offline — and how many new transactions are waiting, in the
// owner's corrected wording ("N تراکنش جدید", never "بدون دلیل").
// No amount or account identifier can appear: the builder takes
// only a count, and these tests prove the forbidden words never
// show up in any state.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/notifications/service_notification.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';

void main() {
  group('buildServiceNotificationContent', () {
    test('connected, nothing pending: live status only', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 0,
      );
      expect(content.title, 'متصل به سوپابیس');
      expect(content.body, 'در حال بررسی پیامک‌ها');
    });

    test('connected, one new transaction', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 1,
      );
      expect(content.title, '۱ تراکنش جدید');
      expect(content.body, 'متصل به سوپابیس • در حال بررسی پیامک‌ها');
    });

    test('connected, several new transactions use Persian digits', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 12,
      );
      expect(content.title, '۱۲ تراکنش جدید');
      expect(content.body, 'متصل به سوپابیس • در حال بررسی پیامک‌ها');
    });

    test('offline, nothing pending: honest offline line', () {
      final content = buildServiceNotificationContent(
        connected: false,
        newTransactionCount: 0,
      );
      expect(content.title, 'آفلاین');
      expect(content.body, 'به‌محض اتصال همگام می‌شود');
    });

    test('offline, new transactions: count first, then offline', () {
      final content = buildServiceNotificationContent(
        connected: false,
        newTransactionCount: 2,
      );
      expect(content.title, '۲ تراکنش جدید');
      expect(content.body, 'آفلاین — به‌محض اتصال همگام می‌شود');
    });

    test('negative count is treated as zero', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: -5,
      );
      expect(content.title, 'متصل به سوپابیس');
      expect(content.body, 'در حال بررسی پیامک‌ها');
    });

    test('no state ever mentions "without reason" or money', () {
      for (final connected in [true, false]) {
        for (final count in [0, 1, 3]) {
          final content = buildServiceNotificationContent(
            connected: connected,
            newTransactionCount: count,
          );
          // The title is a headline, never a repeated app name.
          expect(content.title, isNot('پارادایس'));
          expect(content.title, isNot(contains('بدون دلیل')));
          expect(content.body, isNot(contains('بدون دلیل')));
          expect(content.body, isNot(contains('دلیل')));
          expect(content.body, isNot(contains('تومان')));
          expect(content.body, isNot(contains('ریال')));
          expect(content.body, isNot(contains('حساب')));
          expect(content.body, isNot(contains('کارت')));
          expect(content.body, isNot(contains('شبا')));
        }
      }
    });
  });

  group('ServiceNotificationRefresher', () {
    test('pushes the built text from the real state', () async {
      String? pushedTitle;
      String? pushedBody;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: ({required title, required body}) async {
          pushedTitle = title;
          pushedBody = body;
        },
      );
      await refresher.refresh(newTransactionCount: 3);
      expect(pushedTitle, '۳ تراکنش جدید');
      expect(pushedBody, 'متصل به سوپابیس • در حال بررسی پیامک‌ها');
    });

    test('offline state is pushed honestly when not connected', () async {
      String? pushedBody;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => false,
        update: ({required title, required body}) async {
          pushedBody = body;
        },
      );
      await refresher.refresh(newTransactionCount: 0);
      expect(pushedBody, 'به‌محض اتصال همگام می‌شود');
    });

    test('a failing updater never throws', () async {
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: ({required title, required body}) async {
          throw StateError('no channel');
        },
      );
      await refresher.refresh(newTransactionCount: 1);
    });
  });
}
