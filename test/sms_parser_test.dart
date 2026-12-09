// SMS parser tests — ported from Locket SMS Engine v0.15.0
// (locket-sms-engine/dart/tests/sms_parser_test.dart).
//
// KEPT: every Locket test case and guard (R-104 campaign/bare-count
// guards, R-151 Mellat with no unit word, R-104 Blu campaign, OTP/ad
// never a transaction).
//
// CHANGED (Rial): Locket stored money in Toman and divided Rial values
// by 10. Paradise stores integer Rial everywhere (1 Toman = 10 Rial),
// so every Locket Toman expectation below is multiplied by 10, and
// Rial values pass through unchanged — no division anywhere. Where a
// Locket comment described a ÷10 conversion, the comment now says what
// the Rial behaviour is instead. The Mellat expectations are the
// headline case: withdrawal −3,000,000,700 Rial, balance
// 20,221,016,250 Rial.
//
// These are pure-Dart logic tests (package:test, not flutter_test):
// the parser imports no Flutter code, so they run with the Dart SDK
// alone (`dart test`).

import 'package:paradise/sms/sms_parser.dart';
import 'package:test/test.dart';

void main() {
  group('toLatinDigits', () {
    test('converts Persian digits to Latin digits', () {
      expect(toLatinDigits('۰۱۲۳۴۵۶۷۸۹'), '0123456789');
    });

    test('converts Arabic digits to Latin digits', () {
      expect(toLatinDigits('٠١٢٣٤٥٦٧٨٩'), '0123456789');
    });

    test('leaves other characters alone', () {
      expect(toLatinDigits('a۱b٢c'), 'a1b2c');
    });
  });

  group('parseBalance', () {
    test('finds balance after مانده with Persian digits and separators', () {
      // Changed from Locket: 1,234,567 Toman is 12,345,670 Rial
      // (Toman × 10), not 1,234,567.
      expect(parseBalance('مانده: ۱٬۲۳۴٬۵۶۷ تومان'), 12345670);
    });

    test('finds balance after موجودی with Latin digits, Rial unchanged', () {
      // Changed from Locket: the message states the balance in Rial
      // and the ledger stores Rial, so 5,000,000 Rial stays
      // 5,000,000 — Locket divided by 10 to store 500,000 Toman.
      expect(parseBalance('موجودی حساب 5000000 ریال'), 5000000);
    });

    test('handles Arabic digits and separators', () {
      // Changed from Locket: 1,000,000 Toman is 10,000,000 Rial.
      expect(parseBalance('موجودی: ١٬٠٠٠٬٠٠٠ تومان'), 10000000);
    });

    test('handles commas and spaces as separators', () {
      // Changed from Locket: 1,234,567 Toman is 12,345,670 Rial.
      expect(parseBalance('مانده: 1,234,567 تومان'), 12345670);
      expect(parseBalance('مانده 1234567 تومان'), 12345670);
    });

    test('takes the last balance when several appear', () {
      // Changed from Locket: 2,000 Toman is 20,000 Rial.
      expect(parseBalance('مانده قبلی: ۱۰۰۰ تومان، مانده: ۲۰۰۰ تومان'), 20000);
    });

    test('returns null when no balance keyword is present', () {
      expect(parseBalance('سلام، روز خوبی داشته باشید'), isNull);
    });

    test('ignores موجودیت in a Blu campaign message (R-104)', () {
      // "روی موجودیت ۲ بار حساب کن" is a promo: موجودیت is not the
      // balance word موجودی, and the ۲ after it is a count, not money.
      // Before the fix this parsed as a stated balance of 2 Toman.
      const campaign =
          'بلو\nروی موجودیت ۲ بار حساب کن\nهر دقیقه موجودی یک نفر در بلو، دو برابر می‌شود.\nبا افزایش موجودی، می‌توانید مبلغ جایزه خود را بالاتر ببرید.\nhttps://campaign.blubank.com/2x';
      expect(parseBalance(campaign), isNull);
    });

    test('ignores a bare single-digit count after موجودی (R-104)', () {
      expect(parseBalance('موجودی شما ۲ برابر شد'), isNull);
    });

    test('keeps a small balance when its unit is stated (R-104)', () {
      // Changed from Locket: 500 Toman is 5,000 Rial.
      expect(parseBalance('موجودی: ۵۰۰ تومان'), 5000);
    });

    test('Mellat SMS with no unit word is Rial (R-151)', () {
      // Owner's exact Mellat SMS 2026-12-09: no ریال, no تومان anywhere.
      // Iranian banks state bare amounts in Rial, so the balance is
      // 20,221,016,250 Rial. Changed from Locket: Locket divided by 10
      // and stored 2,022,101,625 Toman; Paradise keeps the Rial value.
      const mellat =
          'حساب 0000002223\nبرداشت 3,000,000,700\nمانده 20,221,016,250\n05/09/18-21:21';
      expect(parseBalance(mellat), 20221016250);
    });
  });

  group('parseTransaction', () {
    test('withdrawal after برداشت is negative', () {
      final tx = parseTransaction('برداشت ۱۰۰٬۰۰۰ تومان از حساب شما');
      expect(tx, isNotNull);
      // Changed from Locket: 100,000 Toman is 1,000,000 Rial.
      expect(tx!.amount, -1000000);
      expect(tx.isDeposit, isFalse);
    });

    test('deposit after واریز is positive', () {
      final tx = parseTransaction('واریز ۲۵۰٬۰۰۰ تومان به حساب شما');
      expect(tx, isNotNull);
      // Changed from Locket: 250,000 Toman is 2,500,000 Rial.
      expect(tx!.amount, 2500000);
      expect(tx.isDeposit, isTrue);
    });

    test('amount after مبلغ defaults to positive', () {
      final tx = parseTransaction('مبلغ تراکنش: ۵۰٬۰۰۰ تومان');
      expect(tx, isNotNull);
      // Changed from Locket: 50,000 Toman is 500,000 Rial.
      expect(tx!.amount, 500000);
      expect(tx.isDeposit, isTrue);
    });

    test('amount before برداشت is a withdrawal', () {
      final tx = parseTransaction('حساب شما ۱۰۰٬۰۰۰ تومان برداشت شد');
      expect(tx, isNotNull);
      // Changed from Locket: 100,000 Toman is 1,000,000 Rial.
      expect(tx!.amount, -1000000);
      expect(tx.isDeposit, isFalse);
    });

    test('a card number after برداشت is not mistaken for the amount', () {
      final tx = parseTransaction(
        'برداشت از کارت 6037991123456789 مبلغ ۱۰۰٬۰۰۰ تومان',
      );
      expect(tx, isNotNull);
      // Changed from Locket: 100,000 Toman is 1,000,000 Rial.
      expect(tx!.amount, -1000000);
    });

    test('returns null when no amount keyword is present', () {
      expect(parseTransaction('سلام، روز خوبی داشته باشید'), isNull);
    });

    test('Mellat withdrawal with no unit word is Rial (R-151)', () {
      // Owner's exact Mellat SMS 2026-12-09: no ریال, no تومان anywhere.
      // The withdrawal is 3,000,000,700 Rial. Changed from Locket:
      // Locket divided by 10 and stored −300,000,070 Toman; Paradise
      // keeps the Rial value, so no 10x error and no lost remainder.
      const mellat =
          'حساب 0000002223\nبرداشت 3,000,000,700\nمانده 20,221,016,250\n05/09/18-21:21';
      final tx = parseTransaction(mellat);
      expect(tx, isNotNull);
      expect(tx!.amount, -3000000700);
      expect(tx.isDeposit, isFalse);
    });
  });

  group('extractAccountClue', () {
    test('finds a 16-digit card number', () {
      expect(extractAccountClue('کارت 6037991123456789'), '6037991123456789');
    });

    test('finds a spaced 16-digit card number', () {
      expect(
        extractAccountClue('کارت 6037 9911 2345 6789'),
        '6037991123456789',
      );
    });

    test('finds an account number after شماره حساب', () {
      expect(extractAccountClue('شماره حساب: 1234567890'), '1234567890');
    });

    test('returns null when no clue is present', () {
      expect(extractAccountClue('سلام، روز خوبی داشته باشید'), isNull);
    });
  });

  group('isOtpOrAd', () {
    test('a one-time code message is OTP', () {
      expect(isOtpOrAd('کد تایید شما: 123456'), isTrue);
      expect(isOtpOrAd('Your OTP is 123456'), isTrue);
    });

    test('an ad or promo message is an ad', () {
      expect(isOtpOrAd('تخفیف ویژه جشنواره! حراج بزرگ'), isTrue);
      expect(isOtpOrAd('فروش ویژه، قرعه‌کشی بزرگ'), isTrue);
    });

    test('a bank transaction message is neither', () {
      expect(isOtpOrAd('برداشت ۱۰۰٬۰۰۰ تومان، مانده: ۵۰۰٬۰۰۰ تومان'), isFalse);
    });

    test('a code message that also states a balance is not OTP', () {
      expect(isOtpOrAd('کد شما 1234، مانده: 5000 تومان'), isFalse);
    });

    test('a Blu campaign message is an ad and parses nothing (R-104)', () {
      const campaign =
          'بلو\nروی موجودیت ۲ بار حساب کن\nهر دقیقه موجودی یک نفر در بلو، دو برابر می‌شود.\nبا افزایش موجودی، می‌توانید مبلغ جایزه خود را بالاتر ببرید.\nhttps://campaign.blubank.com/2x';
      expect(isOtpOrAd(campaign), isTrue);
      expect(parseTransaction(campaign), isNull);
      expect(parseBalance(campaign), isNull);
    });
  });
}
