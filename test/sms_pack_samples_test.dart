// SMS Pack samples: real bank messages sent by the user as screenshots
// (SMS_Pack.zip, 2026-12-09), transcribed and tested with the sender
// HIDDEN — detectBank('', body) must recognise the bank from the body
// alone. Amounts and balances are Rial (Paradise storage rule); the
// display rule (Toman, truncating toward zero) lives in
// lib/ui/paradise_format.dart and is tested there, not here.
//
// MASKING: account numbers are masked by zeroing every digit except the
// last four (e.g. …9484 -> 0000000009484). The zeroed prefix
// keeps the token length, so the parser's ">12 digits = account number,
// never an amount" rule behaves exactly as on the real message — a
// bare 4-digit tail would sit closer to the amount keyword than the
// amount itself and change the parse. OTP digits are replaced with
// ****** and referral names with … .
//
// These are pure-Dart logic tests (package:test, not flutter_test):
// the parser and detector import no Flutter code, so they run with
// the Dart SDK alone (`dart test`). flutter_test exposes the same
// test/group/expect API, so the import can be swapped if the Flutter
// app prefers it.
//
// What the pack proved (2026-12-09, all 39 samples pass):
// - Sepah, Tejarat, Refah and Blu are detected from the body alone
//   (bank header / "بانک <name>" in the body).
// - Mellat's old format names no bank anywhere, so it needed a new
//   body-shape fallback in bank_detector.dart (_isMellatBareFormat).
// - A Persian keyword matched as a plain substring matched inside
//   longer words ('دی' inside 'اردیبهشت' stole a Refah pension
//   message for Dey); keywords must now stand as their own word.
// - Blu ads and OTP messages detect Blu but must never parse as a
//   transaction (isOtpOrAd == true, amount/balance null).

import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:test/test.dart';

void main() {
  group('SMS Pack samples — body-only detection (sender hidden)', () {
    test('S1 Sepah POS', () {
      const body =
          'بانک سپه\nخرید پایانه فروش: 30,000,000\nحساب: 0000000004456\nمانده: 1,504,487,975\n8/26-18:46';
      expect(detectBank('', body)?.englishName, 'Sepah');
      expect(parseTransaction(body)?.amount, -30000000);
      expect(parseBalance(body), 1504487975);
      expect(isOtpOrAd(body), isFalse);
    });

    test('S2 Sepah online', () {
      const body =
          'بانک سپه\nخرید اینترنتی: 806,740\nحساب: 0000000004456\nمانده: 1,503,681,235\n8/26-20:10';
      expect(detectBank('', body)?.englishName, 'Sepah');
      expect(parseTransaction(body)?.amount, -806740);
      expect(parseBalance(body), 1503681235);
      expect(isOtpOrAd(body), isFalse);
    });

    test('S3 Sepah online', () {
      const body =
          'بانک سپه\nخرید اینترنتی: 806,740\nحساب: 0000000004456\nمانده: 1,502,874,495\n8/26-20:27';
      expect(detectBank('', body)?.englishName, 'Sepah');
      expect(parseTransaction(body)?.amount, -806740);
      expect(parseBalance(body), 1502874495);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T1 Tejarat deposit', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 10000000);
      expect(parseBalance(body), 10154839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T2 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 2,050,000 ریال\nاز طریق: پایانه فروش\nمانده: 8,104,839 ریال\n1405/07/07\n19:43';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -2050000);
      expect(parseBalance(body), 8104839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T3 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 3,210,000 ریال\nاز طریق: پایانه فروش\nمانده: 4,894,839 ریال\n1405/07/10\n20:23';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -3210000);
      expect(parseBalance(body), 4894839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T4 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 400,000 ریال\nاز طریق: پایانه فروش\nمانده: 4,494,839 ریال\n1405/07/12\n12:11';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -400000);
      expect(parseBalance(body), 4494839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T5 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 80,000 ریال\nاز طریق: پایانه فروش\nمانده: 4,414,839 ریال\n1405/07/12\n12:13';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -80000);
      expect(parseBalance(body), 4414839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T6 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 3,650,000 ریال\nاز طریق: پایانه فروش\nمانده: 764,839 ریال\n1405/07/19\n21:05';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -3650000);
      expect(parseBalance(body), 764839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T7 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 400,000 ریال\nاز طریق: پایانه فروش\nمانده: 364,839 ریال\n1405/07/22\n11:45';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -400000);
      expect(parseBalance(body), 364839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T8 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 80,000 ریال\nاز طریق: پایانه فروش\nمانده: 284,839 ریال\n1405/07/22\n11:48';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -80000);
      expect(parseBalance(body), 284839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T9 Tejarat deposit', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 20,000,000 ریال\nاز طریق: همراه بانک\nمانده: 20,284,839 ریال\n1405/08/25\n01:24';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 20000000);
      expect(parseBalance(body), 20284839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T10 Tejarat Shetab', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000 ریال\nاز طریق: شتاب\nمانده: 20,294,839 ریال\n1405/08/25\n21:13';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 10000);
      expect(parseBalance(body), 20294839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T11 Tejarat Shetab', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 1,000 ریال\nاز طریق: شتاب\nمانده: 20,295,839 ریال\n1405/08/25\n22:06';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 1000);
      expect(parseBalance(body), 20295839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T12 Tejarat Shetab', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 1,000 ریال\nاز طریق: شتاب\nمانده: 20,296,839 ریال\n1405/08/25\n22:13';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 1000);
      expect(parseBalance(body), 20296839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T13 Tejarat Shetab', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 1,000 ریال\nاز طریق: شتاب\nمانده: 20,297,839 ریال\n1405/08/25\n22:29';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 1000);
      expect(parseBalance(body), 20297839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T14 Tejarat POS', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nبرداشت: 2,200,000 ریال\nاز طریق: پایانه فروش\nمانده: 18,097,839 ریال\n1405/08/26\n19:55';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, -2200000);
      expect(parseBalance(body), 18097839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('T15 Tejarat Shetab', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 1,000 ریال\nاز طریق: شتاب\nمانده: 18,098,839 ریال\n1405/08/28\n21:42';
      expect(detectBank('', body)?.englishName, 'Tejarat');
      expect(parseTransaction(body)?.amount, 1000);
      expect(parseBalance(body), 18098839);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B1 Blu withdrawal', () {
      const body =
          'بلو\nبرداشت پول\nمیلاد عزیز، 1,800,000 ریال از حساب شما پرید.\nموجودی: 20,121,688 ریال\n۱۸:۳۴\n۱۴۰۵.۰۸.۲۶';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, -1800000);
      expect(parseBalance(body), 20121688);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B2 Blu ad', () {
      const body =
          'بلو\nگل در دقیقه ۹۰\nمیلاد عزیز، فقط ۳ روز تا پایان مسابقه سوپرلیگ مانده است. با دعوت دوستان به بلو یا بلوجونیور به جز دریافت ۳۰۰ هزار تومان برای هر دعوت برنده کارت آل‌بالویی شوید.\nhttps://campaign.blubank.com/super-league';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body), isNull);
      expect(parseBalance(body), isNull);
      expect(isOtpOrAd(body), isTrue);
    });

    test('B3 Blu welcome', () {
      const body = 'بلو\nمیلاد عزیز خوش آمدید.\n21:41:48\n1405.08.28';
      expect(detectBank('', body), isNull);
      expect(parseTransaction(body), isNull);
      expect(parseBalance(body), isNull);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B4 Blu OTP', () {
      const body =
          'بلو\nبفرمایید رمز پویا\nخرید\nشرکت ارتباطات مبین نت\nمبلغ: 2,200,000 ریال\nرمز: ******\n02:29';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body), isNull);
      expect(parseBalance(body), isNull);
      expect(isOtpOrAd(body), isTrue);
    });

    test('B5 Blu withdrawal', () {
      const body =
          'بلو\nبرداشت پول\nمیلاد عزیز، 2,200,000 ریال از حساب شما پرید.\nموجودی: 18,978,688 ریال\n۲:۲۹\n۱۴۰۵.۰۸.۲۵';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, -2200000);
      expect(parseBalance(body), 18978688);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B6 Blu referral', () {
      const body =
          'بلو\nاز دوست رسید\nمیلاد عزیز، 3,000,000 ریال بابت معرفی بلو به … در حساب نشست\nموجودی: 21,978,688 ریال\n۰۴:۱۶\n۱۴۰۵.۰۸.۲۵';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, 3000000);
      expect(parseBalance(body), 21978688);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B7 Blu referral', () {
      const body =
          'بلو\nاز دوست رسید\nمیلاد عزیز، 3,000,000 ریال بابت معرفی بلو به … در حساب نشست\nموجودی: 16,678,688 ریال\n۲۳:۱۸\n۱۴۰۵.۰۸.۲۴';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, 3000000);
      expect(parseBalance(body), 16678688);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B8 Blu deposit', () {
      const body =
          'بلو\nواریز پول\nمیلاد عزیز، 3,900,000 ریال به حساب شما نشست.\nموجودی: 20,578,688 ریال\n۲۳:۴۶\n۱۴۰۵.۰۸.۲۴';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, 3900000);
      expect(parseBalance(body), 20578688);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B9 Blu deposit', () {
      const body =
          'بلو\nواریز پول\nمیلاد عزیز، 600,000 ریال به حساب شما نشست.\nموجودی: 21,178,688 ریال\n۲۳:۵۹\n۱۴۰۵.۰۸.۲۴';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, 600000);
      expect(parseBalance(body), 21178688);
      expect(isOtpOrAd(body), isFalse);
    });

    test('B10 Blu welcome', () {
      const body = 'بلو\nمیلاد عزیز خوش آمدید.\n00:01:56\n1405.08.25';
      expect(detectBank('', body), isNull);
      expect(parseTransaction(body), isNull);
      expect(parseBalance(body), isNull);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R1 Refah purchase', () {
      const body =
          'بانک رفاه\nحساب 000009788\nخرید -240,000\nمانده 3,680,217\n08/25-12:19';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, -240000);
      expect(parseBalance(body), 3680217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R2 Refah salary', () {
      const body =
          'بانک رفاه\nحساب 000009788\nواریز +6,741,537\nواریز متمرکز حقوق آبان ماه 1405\nمانده 10,341,754\n5/09/01-20:07';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, 6741537);
      expect(parseBalance(body), 10341754);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R3 Refah purchase', () {
      const body =
          'بانک رفاه\nحساب 000009788\nخرید -2,000,000\nمانده 7,700,217\n08/14-18:15';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, -2000000);
      expect(parseBalance(body), 7700217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R4 Refah purchase', () {
      const body =
          'بانک رفاه\nحساب 000009788\nخرید -3,700,000\nمانده 3,920,217\n08/15-21:59';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, -3700000);
      expect(parseBalance(body), 3920217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R5 Refah purchase', () {
      const body =
          'بانک رفاه\nحساب 000009788\nخرید -4,150,000\nمانده 10,180,217\n08/13-21:25';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, -4150000);
      expect(parseBalance(body), 10180217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R6 Refah purchase', () {
      const body =
          'بانک رفاه\nحساب 000009788\nخرید -480,000\nمانده 9,700,217\n08/14-12:01';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, -480000);
      expect(parseBalance(body), 9700217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R7 Refah pension', () {
      const body =
          'بانک رفاه\nحساب 000009788\nواریز +1,344,078\nتفاوت افزایش مستمری اردیبهشت ماه 1405\nمانده 16,010,217\n5/08/06-17:09';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, 1344078);
      expect(parseBalance(body), 16010217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('R8 Refah purchase', () {
      const body =
          'بانک رفاه\nحساب 000009788\nخرید -1,530,000\nمانده 14,480,217\n08/06-21:45';
      expect(detectBank('', body)?.englishName, 'Refah');
      expect(parseTransaction(body)?.amount, -1530000);
      expect(parseBalance(body), 14480217);
      expect(isOtpOrAd(body), isFalse);
    });

    test('M1 Mellat bare', () {
      const body =
          'حساب 0000003014\nبرداشت 1,250,000\nمانده 103,777,322\n03/05/29-18:31';
      expect(detectBank('', body)?.englishName, 'Mellat');
      expect(parseTransaction(body)?.amount, -1250000);
      expect(parseBalance(body), 103777322);
      expect(isOtpOrAd(body), isFalse);
    });

    test('M2 Mellat bare', () {
      const body =
          'حساب 0000003014\nبرداشت 15,500,000\nمانده 88,277,322\n03/05/29-19:37';
      expect(detectBank('', body)?.englishName, 'Mellat');
      expect(parseTransaction(body)?.amount, -15500000);
      expect(parseBalance(body), 88277322);
      expect(isOtpOrAd(body), isFalse);
    });

    test('M3 Mellat chat', () {
      const body =
          'حساب 0000002223\nبرداشت 3,000,000,700\nمانده 20,221,016,250\n05/09/18-21:21';
      expect(detectBank('', body)?.englishName, 'Mellat');
      expect(parseTransaction(body)?.amount, -3000000700);
      expect(parseBalance(body), 20221016250);
      expect(isOtpOrAd(body), isFalse);
    });
  });

  group('SMS Pack regressions — body-only detection (sender ignored)', () {
    test('Mellat bare format is detected from its body, sender 300033 or not',
        () {
      const body =
          'حساب 0000003014\nبرداشت 1,250,000\nمانده 103,777,322\n03/05/29-18:31';
      expect(detectBank('300033', body)?.englishName, 'Mellat');
    });

    test('the body bank wins whatever the sender says', () {
      const body =
          '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';
      expect(detectBank('Tejarat', body)?.englishName, 'Tejarat');
    });

    test('Mellat bare format is not claimed by another bank', () {
      const body =
          'حساب 0000002223\nبرداشت 3,000,000,700\nمانده 20,221,016,250\n05/09/18-21:21';
      // Balance 20,221,016,250 Rial displays as 2,022,101,625 Toman
      // (truncated, never rounded) — see paradise_format.dart.
      expect(detectBank('', body)?.englishName, 'Mellat');
      expect(parseTransaction(body)?.amount, -3000000700);
      expect(parseBalance(body), 20221016250);
    });
  });
}
