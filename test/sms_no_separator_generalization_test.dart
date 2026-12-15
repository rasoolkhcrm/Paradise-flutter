// R-366 generalization (owner 2026-12-15 «اینو یه چیز کلی کن دیگه،
// ممکنه بانک‌های دیگه هم باشن که این مدلی باشن»): Mellat glues the
// number straight onto the label with no separator; other banks may
// do the same. Every label-to-number and word-to-word separator in
// detection/parsing is therefore optional: no-space variants of the
// known bank shapes must detect and parse identically to the spaced
// originals, while OTP/ad rejection and sender independence hold.
//
// Account numbers are synthetic/masked (public repo rule).

import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:test/test.dart';

void main() {
  group('no-separator variants parse identically', () {
    test('Sepah shape glued', () {
      const spaced =
          'بانک سپه\nخرید پایانه فروش: 30,000,000\nحساب: 0000000004456\nمانده: 1,504,487,975\n8/26-18:46';
      const glued =
          'بانکسپه\nخریدپایانه فروش30,000,000\nحساب0000000004456\nمانده1,504,487,975\n8/26-18:46';
      expect(detectBank('', glued)?.englishName, 'Sepah');
      expect(parseTransaction(glued)?.amount, parseTransaction(spaced)?.amount);
      expect(parseTransaction(glued)?.amount, -30000000);
      expect(parseBalance(glued), parseBalance(spaced));
      expect(extractAccountClue(glued), extractAccountClue(spaced));
      expect(isOtpOrAd(glued), isFalse);
    });

    test('Tejarat shape glued, unit glued to amount', () {
      const glued =
          '*بانکتجارت*\nحساب0000000009484\nواریز10,000,000ریال\nازطریق: همراه بانک\nمانده10,154,839ریال\n1405/07/07\n19:27';
      expect(detectBank('', glued)?.englishName, 'Tejarat');
      expect(parseTransaction(glued)?.amount, 10000000);
      expect(parseBalance(glued), 10154839);
      expect(extractAccountClue(glued), '0000000009484');
    });

    test('Persian digits glued to labels and bank name', () {
      const body = 'بانک تجارت۱۲۳\nبرداشت۲,۰۵۰,۰۰۰ریال\nمانده۸,۱۰۴,۸۳۹ریال';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -2050000);
      expect(parseBalance(body), 8104839);
    });

    test('Blu header glued to a number still heads the message', () {
      const body = 'بلو123\nبرداشت500,000تومان\nموجودی2,000,000تومان';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, -5000000);
      expect(parseBalance(body), 20000000);
    });

    test('name glued before بانک (ملتبانک shape, other bank)', () {
      const body = 'سپهبانک\nواریز1,000,000ریال\nمانده5,000,000ریال';
      expect(detectBank('', body)?.englishName, 'Sepah');
      expect(parseTransaction(body)?.amount, 1000000);
    });

    test('multi-word bank name glued (اقتصادنوین)', () {
      const body =
          'بانک اقتصادنوین\nبرداشت: 1,000,000 ریال\nمانده: 9,000,000 ریال';
      expect(detectBank('', body)?.englishName, 'Eghtesad Novin');
      expect(parseTransaction(body)?.amount, -1000000);
    });

    test('glued direction phrases decide direction', () {
      const out = 'بانک تجارت\nمبلغ100,000تومانکسرشد\nمانده900,000تومان';
      expect(parseTransaction(out)?.amount, -1000000);
      const into =
          'بانک تجارت\nبهحساب شماواریزشد100,000تومان\nمانده900,000تومان';
      expect(parseTransaction(into)?.amount, 1000000);
    });

    test('glued counterparty mention does not steal the bank', () {
      const body =
          'بانک تجارت\nانتقالبه بانکملی مبلغ5,000,000ریال کسر شد\nمانده20,000,000ریال';
      expect(detectBank('', body)?.englishName, 'Tejarat');
    });

    test('misleading sender still ignored on glued shapes', () {
      const body =
          'بانکسپه\nخرید30,000,000\nحساب0000000004456\nمانده1,504,487,975';
      expect(detectBank('300033', body)?.englishName, 'Sepah');
      expect(detectBank('BankMellat', body)?.englishName, 'Sepah');
    });
  });

  group('OTP and ads stay rejected when glued', () {
    test('dynamic password glued', () {
      const body = 'بانک تجارت\nرمزپویا123456\nمبلغ خرید: 500,000 تومان';
      expect(isOtpOrAd(body), isTrue);
      expect(parseTransaction(body), isNull);
    });

    test('code glued to رمز label', () {
      const body = 'بانک سپه\nرمز654321\nاین کد را به کسی ندهید';
      expect(isOtpOrAd(body), isTrue);
      expect(parseTransaction(body), isNull);
    });

    test('ad glued words', () {
      const body = 'بلو\nجشنوارهفروشویژه با تخفیف50درصد';
      expect(isOtpOrAd(body), isTrue);
      expect(parseTransaction(body), isNull);
    });

    test('رمز کارت wording without a code is not OTP', () {
      const body =
          'بانک تجارت\nبرداشت: 100,000 ریال\nمانده: 900,000 ریال\nرمز کارت خود را تغییر دهید';
      expect(isOtpOrAd(body), isFalse);
      expect(parseTransaction(body)?.amount, -100000);
    });
  });
}
