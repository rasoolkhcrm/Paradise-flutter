// R-062 sample tests — ported from Locket SMS Engine v0.15.0
// (locket-sms-engine/dart/tests/sms_r062_samples_test.dart).
//
// KEPT: every Locket test case and guard (Refah/Sepah purchases,
// Tejarat Rial messages, Blu detection/parsing/OTP/ad, Mellat old
// format, Blu ledger routing without an account clue, the duplicate
// guard, OTP never creating a ledger document).
//
// CHANGED (Rial): Locket stored money in Toman and divided Rial values
// by 10 (see its R-151 note). Paradise stores integer Rial everywhere
// (1 Toman = 10 Rial), so every Locket Toman expectation below is
// multiplied by 10 and every Rial value passes through unchanged —
// no division anywhere. The Blu R-104 case is the proof: the stated
// balance 21,775,398 Rial is NOT a whole number of Tomans, so Locket
// truncated it to 2,177,539 Toman; Paradise keeps the exact Rial
// value, remainder and all.
//
// MASKING: account numbers are masked exactly as in
// sms_pack_samples_test.dart — every digit zeroed except the last
// four (e.g. 0251325339000 -> 0000000009000). The zeroed prefix keeps
// the token length, so the parser's ">12 digits = account number,
// never an amount" rule behaves exactly as on the real message.
// Locket's samples were already synthetic (invented numbers), never
// the owner's real data.
//
// These are pure-Dart logic tests (package:test, not flutter_test):
// the parser, detector and ledger import no Flutter code, so they run
// with the Dart SDK alone (`dart test`). Locket imported its
// `memory_backend.dart` (MemoryBackend); Paradise uses the in-memory
// backend already defined in lib/accounting/storage.dart
// (MemoryLedgerBackend) — no duplicate test backend is written.

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:test/test.dart';

// Tests for R-062: SMS detection improved from the owner's sample
// messages. Every sample below is SYNTHETIC: invented account numbers,
// amounts and balances in the same format as the real messages, never
// the owner's real data. The real screenshots stay out of the repo.
//
// NOTE (R-151, 2026-12-09): the Refah and Sepah samples state no unit
// word, and their amounts are Rial by the same banking convention as
// Mellat (a unit-less bank SMS is Rial). Changed from Locket: Locket
// stored those Rial amounts divided by 10 as Toman; Paradise keeps
// the raw Rial numbers.

void main() {
  group('Refah purchases (R-062)', () {
    // Sender is the Rightel gateway name, not the bank: detection
    // comes from "بانک رفاه" in the body.
    const body =
        'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';

    test('detects Refah from the body when the sender is the gateway', () {
      final bank = detectBank('RighTel', body);
      expect(bank, isNotNull);
      expect(bank!.englishName, 'Refah');
    });

    test('خرید parses as a withdrawal, not a missed message', () {
      final tx = parseTransaction(body);
      expect(tx, isNotNull);
      expect(tx!.amount, -150000); // R-151: 150,000 Rial, kept as Rial
      expect(tx.isDeposit, isFalse);
    });

    test('balance and account clue parse from the same message', () {
      expect(parseBalance(body), 2000000); // R-151: 2,000,000 Rial
      expect(extractAccountClue(body), '000006789');
    });

    test('a Refah deposit still parses (regression)', () {
      const deposit =
          'بانک رفاه\nحساب 000006789\nواریز +1,000,000\nمانده 3,000,000\n5/09/01-20:07';
      expect(detectBank('RighTel', deposit)!.englishName, 'Refah');
      final tx = parseTransaction(deposit);
      expect(tx!.amount, 1000000); // R-151: 1,000,000 Rial
      expect(tx.isDeposit, isTrue);
      expect(parseBalance(deposit), 3000000); // R-151: 3,000,000 Rial
    });

    test('the account number before خرید is never the amount', () {
      // The clue (000006789) sits one line above خرید; a nearest-
      // number search could grab it instead of the purchase amount.
      const tricky =
          'بانک رفاه\nحساب 000006789\nخرید پایانه فروش: -240,000\nمانده 1,760,000';
      expect(parseTransaction(tricky)!.amount, -240000); // R-151: 240,000 Rial
    });
  });

  group('Sepah purchases (R-062)', () {
    const pos =
        'بانک سپه\nخرید پایانه فروش: 25,000,000\nحساب: 0000000004000\nمانده: 1,500,000,000\n8/26-18:46';

    test('detects Sepah and parses a point-of-sale purchase', () {
      final bank = detectBank('+989121234567', pos);
      expect(bank, isNotNull);
      expect(bank!.englishName, 'Sepah');
      final tx = parseTransaction(pos);
      expect(tx!.amount, -25000000); // R-151: 25,000,000 Rial
      expect(tx.isDeposit, isFalse);
      expect(parseBalance(pos), 1500000000); // R-151: 1,500,000,000 Rial
      expect(extractAccountClue(pos), '0000000004000');
    });

    test('parses an internet purchase', () {
      const online =
          'بانک سپه\nخرید اینترنتی: 750,000\nحساب: 0000000004000\nمانده: 1,499,250,000\n8/26-20:10';
      final tx = parseTransaction(online);
      expect(tx!.amount, -750000); // R-151: 750,000 Rial
      expect(parseBalance(online), 1499250000); // R-151: 1,499,250,000 Rial
    });
  });

  group('Tejarat Rial messages (regression)', () {
    const withdrawal =
        '*بانک تجارت*\nحساب: 0000000009000\nبرداشت: 2,000,000 ریال\nاز طریق: پایانه فروش\nمانده: 8,000,000 ریال\n1405/07/07\n19:27';

    test('detects Tejarat and keeps Rial as Rial', () {
      // Changed from Locket: Locket converted Rial to Toman (÷10);
      // Paradise keeps the Rial value — 2,000,000 Rial, not 200,000.
      final bank = detectBank('Tejarat', withdrawal);
      expect(bank, isNotNull);
      expect(bank!.englishName, 'Tejarat');
      final tx = parseTransaction(withdrawal);
      expect(tx!.amount, -2000000);
      expect(tx.isDeposit, isFalse);
      expect(parseBalance(withdrawal), 8000000);
      expect(extractAccountClue(withdrawal), '0000000009000');
    });

    test('a Tejarat deposit keeps Rial the same way', () {
      const deposit =
          '*بانک تجارت*\nحساب: 0000000009000\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 18,000,000 ریال\n1405/07/07\n19:27';
      final tx = parseTransaction(deposit);
      expect(tx!.amount, 10000000);
      expect(tx.isDeposit, isTrue);
      expect(parseBalance(deposit), 18000000);
    });
  });

  group('Blu (R-062)', () {
    const withdrawal =
        'بلو\nبرداشت پول\nمیلاد عزیز، 1,500,000 ریال از حساب شما پرید.\nموجودی: 20,000,000 ریال\n۱۸:۳۴\n۱۴۰۵.۰۸.۲۶';
    const deposit =
        'بلو\nواریز پول\nمیلاد عزیز، 3,000,000 ریال به حساب شما نشست.\nموجودی: 23,000,000 ریال\n۲۳:۴۶\n۱۴۰۵.۰۸.۲۴';
    const referral =
        'بلو\nاز دوست رسید\nمیلاد عزیز، 3,000,000 ریال بابت معرفی بلو به سارا احمدی در حساب نشست\nموجودی: 26,000,000 ریال\n۰۴:۱۶\n۱۴۰۵.۰۸.۲۵';
    const otp =
        'بلو\nبفرمایید رمز پویا\nخرید\nشرکت ارتباطات مبین نت\nمبلغ: 1,500,000 ریال\nرمز: 123456\n02:29';
    const ad =
        'بلو\nگل در دقیقه ۹۰\nمیلاد عزیز، فقط ۳ روز تا پایان مسابقه سوپرلیگ مانده است. با دعوت دوستان به بلو یا بلومجونیور به جز دریافت ۳۰۰ هزار تومان برای هر دعوت برنده کارت آل‌بالویی شوید.\nhttps://campaign.blubank.com/super-league';
    const welcome = 'بلو\nمیلاد عزیز خوش آمدید.\n21:41:48\n1405.08.28';

    test('detects Blu from the body header, sender irrelevant', () {
      expect(detectBank('Blu', withdrawal)!.englishName, 'Blu');
      expect(detectBank('blubank', withdrawal)!.englishName, 'Blu');
    });

    test('detects Blu from the first-line header with an unknown sender', () {
      expect(detectBank('3000123456', withdrawal)!.englishName, 'Blu');
    });

    test('برداشت پول parses as a Rial withdrawal with a موجودی balance', () {
      // Changed from Locket: −1,500,000 Rial (was −150,000 Toman),
      // balance 20,000,000 Rial (was 2,000,000 Toman).
      final tx = parseTransaction(withdrawal);
      expect(tx!.amount, -1500000);
      expect(tx.isDeposit, isFalse);
      expect(parseBalance(withdrawal), 20000000);
    });

    test('Blu messages carry no account clue', () {
      expect(extractAccountClue(withdrawal), isNull);
      expect(extractAccountClue(deposit), isNull);
    });

    test('واریز پول parses as a Rial deposit', () {
      // Changed from Locket: 3,000,000 Rial (was 300,000 Toman),
      // balance 23,000,000 Rial (was 2,300,000 Toman).
      final tx = parseTransaction(deposit);
      expect(tx!.amount, 3000000);
      expect(tx.isDeposit, isTrue);
      expect(parseBalance(deposit), 23000000);
    });

    test('a referral reward that only says نشست parses as a deposit', () {
      // Changed from Locket: 3,000,000 Rial (was 300,000 Toman),
      // balance 26,000,000 Rial (was 2,600,000 Toman).
      final tx = parseTransaction(referral);
      expect(tx, isNotNull);
      expect(tx!.amount, 3000000);
      expect(tx.isDeposit, isTrue);
      expect(parseBalance(referral), 26000000);
    });

    test(
      'a dynamic-password message is OTP even though it quotes an amount',
      () {
        expect(isOtpOrAd(otp), isTrue);
        expect(parseTransaction(otp), isNull);
        expect(parseBalance(otp), isNull);
      },
    );

    test('the promo message is an ad and parses nothing', () {
      // "مانده است" means "remains" here, not a balance: the promo
      // word plus no parseable transaction or balance marks it an ad.
      expect(isOtpOrAd(ad), isTrue);
      expect(parseTransaction(ad), isNull);
      expect(parseBalance(ad), isNull);
    });

    test('a welcome message detects no bank and parses nothing', () {
      expect(detectBank('Blu', welcome), isNull);
      expect(parseTransaction(welcome), isNull);
      expect(parseBalance(welcome), isNull);
    });

    test('the owner-reported withdrawal parses its real balance (R-104)', () {
      // The exact SMS from the owner's screenshot: 990,000 Rial out,
      // balance 21,775,398 Rial. Changed from Locket: Locket divided
      // by 10 and stored 2,177,539 Toman, truncating the 8 Rial
      // remainder; Paradise keeps the exact 21,775,398 Rial.
      const reported =
          'بلو\nبرداشت پول\nمیلاد عزیز، 990,000 ریال از حساب شما پرید.\nموجودی: 21,775,398 ریال\n23:09\n1405.09.11';
      final tx = parseTransaction(reported);
      expect(tx!.amount, -990000);
      expect(tx.isDeposit, isFalse);
      expect(parseBalance(reported), 21775398);
    });

    test('the Blu 2x campaign SMS parses nothing (R-104)', () {
      const campaign =
          'بلو\nروی موجودیت ۲ بار حساب کن\nهر دقیقه موجودی یک نفر در بلو، دو برابر می‌شود.\nبا افزایش موجودی، می‌توانید مبلغ جایزه خود را بالاتر ببرید.\nhttps://campaign.blubank.com/2x';
      expect(isOtpOrAd(campaign), isTrue);
      expect(parseTransaction(campaign), isNull);
      expect(parseBalance(campaign), isNull);
    });

    test('an OTP-only Blu sender is not a candidate', () {
      final candidates = buildCandidates([
        SmsRecord(sender: 'Blu', body: otp, dateMillis: 1000),
      ]);
      expect(candidates, isEmpty);
    });

    test('a Blu sender with an OTP and a transaction is a candidate', () {
      final candidates = buildCandidates([
        SmsRecord(sender: 'Blu', body: otp, dateMillis: 1000),
        SmsRecord(sender: 'Blu', body: withdrawal, dateMillis: 2000),
      ]);
      expect(candidates.length, 1);
      expect(candidates.first.bankName, 'Blu');
      expect(candidates.first.messageCount, 2);
    });
  });

  group('Mellat old format (R-062)', () {
    // The older Mellat format states no bank name at all: its
    // bare body shape identifies the bank (never the sender).
    const body =
        'حساب 0000003000\nبرداشت 1,000,000\nمانده 100,000,000\n03/05/29-18:31';

    test('detects Mellat from the bare body shape (sender 300033)', () {
      final bank = detectBank('300033', body);
      expect(bank, isNotNull);
      expect(bank!.englishName, 'Mellat');
    });

    test('detects Mellat from the bare body shape (any sender)', () {
      expect(detectBank('Mellat', body)!.englishName, 'Mellat');
    });

    test('parses the withdrawal, balance and clue', () {
      // R-151: this Mellat format states no unit word, so the amounts
      // are Rial. Changed from Locket: Locket divided by 10 —
      // 1,000,000 Rial became 100,000 Toman and 100,000,000 Rial
      // became 10,000,000 Toman; Paradise keeps the Rial values.
      final tx = parseTransaction(body);
      expect(tx!.amount, -1000000);
      expect(tx.isDeposit, isFalse);
      expect(parseBalance(body), 100000000);
      expect(extractAccountClue(body), '0000003000');
    });
  });

  group('Blu ledger routing without an account clue', () {
    test('a clueless Blu SMS routes to the single Blu account', () async {
      // Changed from Locket: opening balance 20,000,000 Rial (was
      // 2,000,000 Toman); the stated balance 18,500,000 Rial (was
      // 1,850,000 Toman) is the ledger sum after the −1,500,000 Rial
      // withdrawal.
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'Blu',
        bankName: 'Blu',
        clue: null,
        openingBalance: 20000000,
        smsDateMillis: 1000,
      );
      const body =
          'بلو\nبرداشت پول\nمیلاد عزیز، 1,500,000 ریال از حساب شما پرید.\nموجودی: 18,500,000 ریال';
      final routed = await store.findAccountForSms(sender: 'Blu', body: body);
      expect(routed, isNotNull);
      expect(routed!.id, account.id);
      final updated = await store.applyBankSms(
        account: routed,
        sender: 'Blu',
        body: body,
        smsDateMillis: 2000,
        parsedAmount: parseTransaction(body)!.amount,
        statedBalance: parseBalance(body),
      );
      expect(updated.balanceRial, 18500000);
      expect(await store.accountBalance(account.id), 18500000);
    });

    test('re-applying the same Blu SMS never duplicates the transaction',
        () async {
      // Changed from Locket: opening balance 20,000,000 Rial (was
      // 2,000,000 Toman); the +3,000,000 Rial deposit (was 300,000
      // Toman) lands once, ending at 23,000,000 Rial.
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'Blu',
        bankName: 'Blu',
        clue: null,
        openingBalance: 20000000,
        smsDateMillis: 1000,
      );
      const body =
          'بلو\nواریز پول\nمیلاد عزیز، 3,000,000 ریال به حساب شما نشست.\nموجودی: 23,000,000 ریال';
      Future<void> apply() async {
        await store.applyBankSms(
          account: account,
          sender: 'Blu',
          body: body,
          smsDateMillis: 2000,
          parsedAmount: parseTransaction(body)!.amount,
          statedBalance: parseBalance(body),
        );
      }

      await apply();
      await apply();
      expect(await store.accountBalance(account.id), 23000000);
      expect((await store.loadDocuments()).length, 2);
    });

    test('a Blu OTP message never creates a ledger document', () async {
      // Changed from Locket: opening balance 20,000,000 Rial (was
      // 2,000,000 Toman); the quoted OTP amount is 1,500,000 Rial
      // (was 150,000 Toman) and must still never land.
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'Blu',
        bankName: 'Blu',
        clue: null,
        openingBalance: 20000000,
        smsDateMillis: 1000,
      );
      const otpBody =
          'بلو\nبفرمایید رمز پویا\nخرید\nشرکت ارتباطات مبین نت\nمبلغ: 1,500,000 ریال\nرمز: 123456\n02:29';
      // Even a caller that parsed the quoted amount must not get a
      // transaction through: the ledger refuses OTP bodies itself.
      await store.applyBankSms(
        account: account,
        sender: 'Blu',
        body: otpBody,
        smsDateMillis: 3000,
        parsedAmount: 1500000,
        statedBalance: null,
      );
      expect(await store.accountBalance(account.id), 20000000);
      expect((await store.loadDocuments()).length, 1);
    });
  });
}
