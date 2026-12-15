// Persistent service notification tests (R-244, D-043; card
// redesign R-345).
//
// The content must prove the real state — connected or honestly
// offline — and how many new transactions are waiting, in the
// owner's corrected wording ("N تراکنش جدید", never "بدون
// دلیل"). The word «سوپابیس» must never appear (owner order
// 2026-12-13). The warning row names only the due kind and the
// relative day; the rate chips are public market rates with a
// change arrow only against a real previous quote. No amount
// of the owner's money or account identifier can appear: the
// builder takes only a count, a warning line and quotes, and
// these tests prove the forbidden words never show up.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/service_notification.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/tgju_prices.dart';

TgjuPrices _rates({required int atMillis, int dollar = 2910000}) {
  return TgjuPrices(
    quotes: {
      dollarRateKey: TgjuQuote(rateKey: dollarRateKey, priceRial: dollar),
      goldRateKey: TgjuQuote(rateKey: goldRateKey, priceRial: 263392000),
    },
    fetchedAtMillis: atMillis,
  );
}

Obligation _obligation({
  String kind = 'cheque',
  required int dueMillis,
  String status = 'pending',
}) {
  return Obligation(
    id: 'ob-$kind-$dueMillis',
    kind: kind,
    title: 'چک اجاره',
    amountRial: 500000000,
    // Settled means fully paid (Obligation.isSettled).
    paidRial: status == 'settled' ? 500000000 : 0,
    dueDateMillis: dueMillis,
    status: status,
  );
}

void main() {
  group('buildServiceNotificationContent (R-345)', () {
    test('connected, nothing pending: monitoring headline', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 0,
      );
      expect(content.title, 'پایش پیامک فعال است');
      expect(content.statusLine, 'متصل • در حال بررسی پیامک‌ها');
      expect(content.body, 'متصل • در حال بررسی پیامک‌ها');
      expect(content.connected, isTrue);
      expect(content.pendingCount, 0);
      expect(content.warningLine, isNull);
    });

    test('connected, one new transaction', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 1,
      );
      expect(content.title, '۱ تراکنش جدید');
      expect(content.statusLine, 'متصل • در حال بررسی پیامک‌ها');
      expect(content.pendingCount, 1);
    });

    test('connected, several new transactions use Persian digits', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 12,
      );
      expect(content.title, '۱۲ تراکنش جدید');
    });

    test('offline, nothing pending: honest offline line', () {
      final content = buildServiceNotificationContent(
        connected: false,
        newTransactionCount: 0,
      );
      expect(content.title, 'آفلاین');
      expect(content.statusLine, 'آفلاین — به‌محض اتصال همگام می‌شود');
      expect(content.connected, isFalse);
    });

    test('offline, new transactions: count first, then offline', () {
      final content = buildServiceNotificationContent(
        connected: false,
        newTransactionCount: 2,
      );
      expect(content.title, '۲ تراکنش جدید');
      expect(content.statusLine, 'آفلاین — به‌محض اتصال همگام می‌شود');
    });

    test('negative count is treated as zero', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: -5,
      );
      expect(content.title, 'پایش پیامک فعال است');
      expect(content.pendingCount, 0);
    });

    test('warning row rides the card and the plain body', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 1,
        warningLine: 'چک سررسید فردا است',
      );
      expect(content.warningLine, 'چک سررسید فردا است');
      expect(
        content.body,
        'متصل • در حال بررسی پیامک‌ها • چک سررسید فردا است',
      );
    });

    test('blank warning is omitted cleanly', () {
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 0,
        warningLine: '  ',
      );
      expect(content.warningLine, isNull);
      expect(content.body, 'متصل • در حال بررسی پیامک‌ها');
    });

    test('no state ever names the service, "without reason" or money', () {
      for (final connected in [true, false]) {
        for (final count in [0, 1, 3]) {
          final content = buildServiceNotificationContent(
            connected: connected,
            newTransactionCount: count,
            warningLine: 'چک سررسید فردا است',
          );
          for (final text in [
            content.title,
            content.body,
            content.statusLine,
          ]) {
            expect(text, isNot(contains('سوپابیس')));
            expect(text, isNot(contains('بدون دلیل')));
            expect(text, isNot(contains('ریال')));
            expect(text, isNot(contains('حساب')));
            expect(text, isNot(contains('کارت')));
            expect(text, isNot(contains('شبا')));
          }
          // The title is a headline, never a repeated app name.
          expect(content.title, isNot('پارادایس'));
          expect(content.title, isNot('Paradise'));
        }
      }
    });
  });

  group('rate chips (R-271, R-345)', () {
    test('fresh rates become two chips, dollar and gold', () {
      final chips = buildNotificationRateChips(
        rates: _rates(atMillis: 1796000000000),
        fresh: true,
      );
      expect(chips.dollar, 'دلار ۲۹۱٬۰۰۰ تومان');
      expect(chips.gold, 'طلای ۱۸ عیار ۲۶٬۳۳۹٬۲۰۰ تومان');
      expect(chips.staleNote, isNull);
    });

    test('change arrow only against a real previous quote', () {
      final up = buildNotificationRateChips(
        rates: _rates(atMillis: 2000, dollar: 3000000),
        fresh: true,
        previous: _rates(atMillis: 1000, dollar: 2910000),
      );
      expect(up.dollar, 'دلار ۳۰۰٬۰۰۰ تومان ↑');
      // Gold unchanged: no arrow is invented.
      expect(up.gold, 'طلای ۱۸ عیار ۲۶٬۳۳۹٬۲۰۰ تومان');

      final down = buildNotificationRateChips(
        rates: _rates(atMillis: 2000, dollar: 2800000),
        fresh: true,
        previous: _rates(atMillis: 1000, dollar: 2910000),
      );
      expect(down.dollar, 'دلار ۲۸۰٬۰۰۰ تومان ↓');
    });

    test('stale rates always carry their fetch time', () {
      final chips = buildNotificationRateChips(
        rates: _rates(atMillis: 1796000000000),
        fresh: false,
      );
      expect(chips.staleNote, isNotNull);
      expect(chips.staleNote, contains('آخرین نرخ:'));
      expect(chips.staleNote, contains('۹ آذر'));
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 0,
        rateChips: chips,
      );
      expect(content.dollarChip, 'دلار ۲۹۱٬۰۰۰ تومان');
      expect(content.body, contains('آخرین نرخ:'));
    });

    test('unknown rates omit the chips cleanly', () {
      final none = buildNotificationRateChips(rates: null, fresh: true);
      expect(none.dollar, isNull);
      expect(none.gold, isNull);
      final empty = buildNotificationRateChips(
        rates: TgjuPrices(quotes: const {}, fetchedAtMillis: 0),
        fresh: true,
      );
      expect(empty.dollar, isNull);
      expect(empty.gold, isNull);
      final content = buildServiceNotificationContent(
        connected: true,
        newTransactionCount: 0,
        rateChips: none,
      );
      expect(content.body, isNot(contains('دلار')));
    });

    test('chips survive the offline body too', () {
      final content = buildServiceNotificationContent(
        connected: false,
        newTransactionCount: 2,
        rateChips: buildNotificationRateChips(
          rates: _rates(atMillis: 1796000000000),
          fresh: true,
        ),
      );
      expect(content.title, '۲ تراکنش جدید');
      expect(content.body, contains('دلار ۲۹۱٬۰۰۰ تومان'));
      expect(content.body, contains('طلای ۱۸ عیار ۲۶٬۳۳۹٬۲۰۰ تومان'));
    });
  });

  group('notificationWarningLine (R-345)', () {
    // 2026-12-13 12:00 local.
    final now = DateTime(2026, 12, 13, 12).millisecondsSinceEpoch;
    int day(int offset) =>
        DateTime(2026, 12, 13 + offset, 9).millisecondsSinceEpoch;

    test('cheque due tomorrow warns with kind and day only', () {
      final line = notificationWarningLine(
        [_obligation(dueMillis: day(1))],
        now,
      );
      expect(line, 'چک سررسید فردا است');
    });

    test('due today, overdue and in N days', () {
      expect(
        notificationWarningLine([_obligation(dueMillis: day(0))], now),
        'چک سررسید امروز است',
      );
      expect(
        notificationWarningLine([_obligation(dueMillis: day(-2))], now),
        'چک سررسید گذشته است',
      );
      expect(
        notificationWarningLine(
          [_obligation(kind: 'installment', dueMillis: day(5))],
          now,
        ),
        'قسط تا ۵ روز دیگر سررسید می‌شود',
      );
      expect(
        notificationWarningLine(
          [_obligation(kind: 'debt', dueMillis: day(2))],
          now,
        ),
        'بدهی تا ۲ روز دیگر سررسید می‌شود',
      );
    });

    test('soonest candidate wins; settled and far dues stay silent', () {
      final line = notificationWarningLine(
        [
          _obligation(kind: 'debt', dueMillis: day(6)),
          _obligation(dueMillis: day(1)),
        ],
        now,
      );
      expect(line, 'چک سررسید فردا است');
      // Cheque beyond its 3-day alert window: no warning.
      expect(
        notificationWarningLine([_obligation(dueMillis: day(4))], now),
        isNull,
      );
      // Settled never warns, even overdue.
      expect(
        notificationWarningLine(
          [_obligation(dueMillis: day(-1), status: 'settled')],
          now,
        ),
        isNull,
      );
      expect(notificationWarningLine(const [], now), isNull);
    });

    test('warning never carries an amount or a title', () {
      final line = notificationWarningLine(
        [_obligation(dueMillis: day(1))],
        now,
      )!;
      expect(line, isNot(contains('تومان')));
      expect(line, isNot(contains('اجاره')));
      expect(line, isNot(contains('۵۰۰')));
    });
  });

  group('ServiceNotificationRefresher (R-345)', () {
    test('pushes the built content from the real state', () async {
      ServiceNotificationContent? pushed;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: (content) async => pushed = content,
        loadObligations: () async => const [],
        loadRatesHistory: () async => const [],
      );
      await refresher.refresh(newTransactionCount: 3);
      expect(pushed!.title, '۳ تراکنش جدید');
      expect(pushed!.statusLine, 'متصل • در حال بررسی پیامک‌ها');
      expect(pushed!.body, isNot(contains('سوپابیس')));
    });

    test('offline state is pushed honestly when not connected', () async {
      ServiceNotificationContent? pushed;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => false,
        update: (content) async => pushed = content,
        loadObligations: () async => const [],
        loadRatesHistory: () async => const [],
      );
      await refresher.refresh(newTransactionCount: 0);
      expect(pushed!.title, 'آفلاین');
      expect(pushed!.statusLine, 'آفلاین — به‌محض اتصال همگام می‌شود');
    });

    test('warning row is loaded when the caller passes none', () async {
      ServiceNotificationContent? pushed;
      final now = DateTime(2026, 12, 13, 12).millisecondsSinceEpoch;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: (content) async => pushed = content,
        loadObligations: () async => [
          _obligation(
            dueMillis: DateTime(2026, 12, 14, 9).millisecondsSinceEpoch,
          ),
        ],
        loadRatesHistory: () async => const [],
      );
      await refresher.refresh(newTransactionCount: 1, nowMillis: now);
      expect(pushed!.warningLine, 'چک سررسید فردا است');
    });

    test('rate chips fall back to cached history with its time', () async {
      ServiceNotificationContent? pushed;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: (content) async => pushed = content,
        loadObligations: () async => const [],
        loadRatesHistory: () async => [
          _rates(atMillis: 1796000000000, dollar: 3000000),
          _rates(atMillis: 1795900000000, dollar: 2910000),
        ],
      );
      await refresher.refresh(newTransactionCount: 0);
      expect(pushed!.dollarChip, 'دلار ۳۰۰٬۰۰۰ تومان ↑');
      expect(pushed!.goldChip, 'طلای ۱۸ عیار ۲۶٬۳۳۹٬۲۰۰ تومان');
      expect(pushed!.body, contains('آخرین نرخ:'));
    });

    test('fresh rates get their arrow base from history', () async {
      ServiceNotificationContent? pushed;
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: (content) async => pushed = content,
        loadObligations: () async => const [],
        loadRatesHistory: () async => [
          _rates(atMillis: 1796000000000, dollar: 3000000),
          _rates(atMillis: 1795900000000, dollar: 2910000),
        ],
      );
      await refresher.refresh(
        newTransactionCount: 0,
        rates: _rates(atMillis: 1796000000000, dollar: 3000000),
        ratesFresh: true,
        nowMillis: 1796000000000,
      );
      expect(pushed!.dollarChip, 'دلار ۳۰۰٬۰۰۰ تومان ↑');
      expect(pushed!.body, isNot(contains('آخرین نرخ')));
    });

    test('a failing updater never throws', () async {
      final refresher = ServiceNotificationRefresher(
        isConnected: () => true,
        update: (content) async => throw StateError('no channel'),
        loadObligations: () async => const [],
        loadRatesHistory: () async => const [],
      );
      await refresher.refresh(newTransactionCount: 1);
    });
  });
}
