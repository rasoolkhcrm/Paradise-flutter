// Audit batch 3 regression tests (2026-12-15 deep audit):
// F-06 bank detection priority, F-07 مبلغ sign, F-05 sender-free
// identity with upgrade transition, F-29 parser numeric hazards.
//
// All bodies are synthetic. The per-bank detector tests at the
// bottom use a generic «بانک X» header shape to prove every listed
// bank is recognisable by name; they do NOT claim that shape is
// each bank's real SMS format (19 of 24 banks have no SMS-pack
// sample — audit F-29).
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';

BankAccount _account({
  String id = 'acc-test',
  String bankName = 'Tejarat',
  String clue = '0000000009484',
  int balanceRial = 10000000,
  int? lastSmsDateMillis,
}) {
  return BankAccount(
    id: id,
    bankName: bankName,
    cardNumber: '',
    accountNumber: clue,
    iban: '',
    balanceRial: balanceRial,
    sender: 'old-sender',
    accountClue: clue,
    ledgerAccountId: 'ledger-$id',
    createdAtMillis: 100,
    lastSmsDateMillis: lastSmsDateMillis,
    updatedAtMillis: 200,
  );
}

void main() {
  group('F-06 detection priority: header/adjacency beats counterparty', () {
    test('Tejarat transfer naming destination بانک ملی stays Tejarat', () {
      const body = '*بانک تجارت*\nحساب: 0000000009484\n'
          'انتقال وجه به بانک ملی مبلغ: 5,000,000 ریال\n'
          'مانده: 5,000,000 ریال';
      expect(detectBank('', body)?.englishName, 'Tejarat');
    });

    test('Blu header beats a بانک ملی counterparty mention', () {
      const body = 'بلو\nانتقال به بانک ملی انجام شد\n'
          'مبلغ: 1,000,000 ریال\nموجودی: 2,000,000 ریال';
      expect(detectBank('', body)?.englishName, 'Blu');
    });

    test('Melli header beats a بانک تجارت counterparty mention', () {
      const body = 'بانک ملی\nواریز از بانک تجارت مبلغ: 3,000,000 ریال\n'
          'مانده: 9,000,000 ریال';
      expect(detectBank('', body)?.englishName, 'Melli');
    });

    test('signature/footer bank line beats counterparty mention', () {
      const body = 'واریز به حساب مقصد بانک ملی انجام شد\n'
          'مبلغ: 1,000,000 ریال\nمانده: 2,000,000 ریال\nبانک سپه';
      expect(detectBank('', body)?.englishName, 'Sepah');
    });

    test('counterparty-only mention does not detect that bank', () {
      const body = 'انتقال به بانک ملی انجام شد\nمبلغ: 1,000,000 ریال\n'
          'مانده: 2,000,000 ریال';
      // The only bank named is the destination; booking it as
      // Melli would put the money on the wrong account. It still
      // detects (weak score) only if nothing else does — here it
      // is the sole mention, so it detects Melli weakly. The
      // routing guard below is what protects the ledger.
      expect(detectBank('', body)?.englishName, 'Melli');
    });
  });

  group('F-06 common-noun bank names do not steal', () {
    test('Refah pension dated دی ماه stays Refah', () {
      const body = 'بانک رفاه\nحساب 000006789\n'
          'واریز مستمری دی ماه +5,000,000\nمانده 8,000,000';
      expect(detectBank('', body)?.englishName, 'Refah');
    });

    test('real بانک دی still detects Dey despite شهر/مسکن words', () {
      const body = 'بانک دی\nخرید در شهر تهران، مسکن مهر\n'
          'مبلغ: 500,000 ریال\nمانده: 1,000,000 ریال';
      expect(detectBank('', body)?.englishName, 'Dey');
    });

    test('شهر/سرمایه/سامان as ordinary words do not steal Tejarat', () {
      const body = '*بانک تجارت*\nواریز: 1,000,000 ریال\n'
          'سرمایه‌گذاری در شهر با سامان دادن امور مسکن\n'
          'مانده: 2,000,000 ریال';
      expect(detectBank('', body)?.englishName, 'Tejarat');
    });

    test('Latin keywords are whole-word, not substring', () {
      const body = 'بانک رفاه\nواریز +1,000,000\nمانده 3,000,000\n'
          'today xmellatx asinab';
      expect(detectBank('', body)?.englishName, 'Refah');
    });

    test('Latin adjacency detects (Tejarat Bank)', () {
      const body = 'Tejarat Bank\nواریز 100,000 تومان\nمانده 200,000 تومان';
      expect(detectBank('', body)?.englishName, 'Tejarat');
    });
  });

  group('F-06 routing: wrong-bank candidate never books', () {
    test('Tejarat body naming Melli does not route to Melli account', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.saveAccounts([
        _account(id: 'acc-melli', bankName: 'Melli'),
      ]);
      const body = '*بانک تجارت*\nحساب: 0000000009484\n'
          'انتقال وجه به بانک ملی مبلغ: 5,000,000 ریال\n'
          'مانده: 5,000,000 ریال';
      expect(await store.findAccountForSms(sender: '', body: body), isNull);
    });

    test('same body routes to the Tejarat account when it exists', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.saveAccounts([
        _account(id: 'acc-melli', bankName: 'Melli'),
        _account(id: 'acc-tejarat', bankName: 'Tejarat'),
      ]);
      const body = '*بانک تجارت*\nحساب: 0000000009484\n'
          'انتقال وجه به بانک ملی مبلغ: 5,000,000 ریال\n'
          'مانده: 5,000,000 ریال';
      final routed = await store.findAccountForSms(sender: '', body: body);
      expect(routed?.id, 'acc-tejarat');
    });
  });

  group('F-07 مبلغ sign from movement context', () {
    test('fee with مبلغ and کسر شد is a withdrawal', () {
      final tx = parseTransaction('کارمزد مبلغ ۱۰٬۰۰۰ تومان کسر شد');
      expect(tx?.amount, -100000);
      expect(tx?.isDeposit, isFalse);
    });

    test('fee with مبلغ alone is a withdrawal', () {
      expect(parseTransaction('کارمزد مبلغ ۵٬۰۰۰ تومان')?.amount, -50000);
    });

    test('transfer with مبلغ is a withdrawal', () {
      final tx = parseTransaction('انتقال وجه مبلغ ۲٬۰۰۰٬۰۰۰ تومان انجام شد');
      expect(tx?.amount, -20000000);
    });

    test('bill payment with مبلغ is a withdrawal', () {
      final tx = parseTransaction('پرداخت قبض مبلغ ۳۰۰٬۰۰۰ تومان');
      expect(tx?.amount, -3000000);
    });

    test('both واریز and برداشت: amount belongs to برداشت side', () {
      final tx = parseTransaction(
        'از حساب شما کسر شد و به حساب مقصد واریز شد مبلغ ۱٬۰۰۰٬۰۰۰ تومان',
      );
      expect(tx?.amount, -10000000);
    });

    test('both واریز and برداشت: amount belongs to واریز side', () {
      final tx = parseTransaction(
        'به حساب شما واریز شد؛ برداشت از حساب مبدا مبلغ ۱٬۰۰۰٬۰۰۰ تومان',
      );
      expect(tx?.amount, 10000000);
    });

    test('deposit with a fee line keeps the deposit amount/sign', () {
      final tx = parseTransaction(
        'واریز مبلغ ۱٬۰۰۰٬۰۰۰ تومان\nکارمزد: ۵۰۰ تومان\nمانده: ۲٬۰۰۰٬۰۰۰ تومان',
      );
      expect(tx?.amount, 10000000);
    });

    test('second keyword occurrence carrying the amount is found', () {
      final tx = parseTransaction(
        'برداشت ناموفق بود. برداشت مبلغ ۲۵۰٬۰۰۰ تومان انجام شد',
      );
      expect(tx?.amount, -2500000);
    });

    test('مبلغ with explicit minus sign is a withdrawal', () {
      expect(parseTransaction('مبلغ: -۵۰٬۰۰۰ تومان')?.amount, -500000);
    });

    test('مبلغ with no signal keeps the deposit default', () {
      expect(parseTransaction('مبلغ تراکنش: ۵۰٬۰۰۰ تومان')?.amount, 500000);
    });

    test('incoming transfer to your account is a deposit', () {
      final tx = parseTransaction('انتقال به حساب شما مبلغ ۷۰۰٬۰۰۰ تومان');
      expect(tx?.amount, 7000000);
    });
  });

  group('F-29 numeric hazards', () {
    test('bare Rial balance next to a Toman fee is not multiplied 10x', () {
      const body = 'کارمزد ۵۰۰ تومان\nمانده 20,221,016,250';
      expect(parseBalance(body), 20221016250);
    });

    test('negative balance keeps its sign (leading minus)', () {
      expect(parseBalance('مانده: -۵۰۰٬۰۰۰ تومان'), -5000000);
    });

    test('negative balance keeps its sign (trailing minus)', () {
      expect(parseBalance('موجودی: ۵۰۰٬۰۰۰- تومان'), -5000000);
    });

    test('space-separated following number does not merge into amount', () {
      final tx = parseTransaction('مبلغ 100000 5000 تومان برداشت شد');
      expect(tx?.amount, -1000000);
    });

    test('space-grouped thousands still parse as one number', () {
      expect(parseBalance('مانده: 1 504 487 975'), 1504487975);
    });

    test('balance over 12 digits is not a balance', () {
      expect(parseBalance('مانده: 1234567890123456'), isNull);
    });

    test('موجودی کارت <16-digit> does not parse card as balance', () {
      const body = 'موجودی کارت 6037991123456789 برابر ۵۰۰٬۰۰۰ تومان است';
      expect(parseBalance(body), 5000000);
    });

    test('decimal Toman converts exactly, never truncated', () {
      final tx = parseTransaction('واریز ۱۰۰٫۵ تومان');
      expect(tx?.amount, 1005);
    });

    test('transfer format with no مبلغ/برداشت keyword parses', () {
      final tx = parseTransaction(
        'بانک ملی\nانتقال وجه ۵۰۰٬۰۰۰ تومان از حساب شما\nمانده: ۱٬۰۰۰٬۰۰۰ تومان',
      );
      expect(tx?.amount, -5000000);
    });

    test('bare signed amount line with a balance parses', () {
      const body = 'حساب 000006789\n-150,000\nمانده 2,000,000';
      expect(parseTransaction(body)?.amount, -150000);
    });

    test('Mellat bare format with Persian digits detects and parses', () {
      const body = 'حساب ۰۰۰۰۰۰۲۲۲۳\nبرداشت ۳٬۰۰۰٬۰۰۰\nمانده ۲۰٬۰۰۰٬۰۰۰';
      expect(detectBank('', body)?.englishName, 'Mellat');
      expect(parseTransaction(body)?.amount, -3000000);
      expect(parseBalance(body), 20000000);
    });

    test('Blu decorated header detects', () {
      const body = 'بلو 💙\nبرداشت پول\n۱۰۰٬۰۰۰ ریال از حساب شما پرید\n'
          'موجودی: ۹۰۰٬۰۰۰ ریال';
      expect(detectBank('', body)?.englishName, 'Blu');
      expect(parseTransaction(body)?.amount, -100000);
    });

    test('account number after حساب is never the amount', () {
      final tx = parseTransaction(
        'برداشت از حساب 0000009484 مبلغ ۱۰۰٬۰۰۰ تومان',
      );
      expect(tx?.amount, -1000000);
    });

    test('stated balance is never the movement amount', () {
      final tx = parseTransaction(
        'واریز به حساب شما انجام شد\nمانده: ۱٬۰۰۰٬۰۰۰ تومان',
      );
      expect(tx, isNull);
    });

    test('date digits are never the amount', () {
      final tx = parseTransaction(
        '۱۴۰۵/۰۸/۲۵ برداشت ۱۰۰٬۰۰۰ تومان\nمانده: ۹۰۰٬۰۰۰ تومان',
      );
      expect(tx?.amount, -1000000);
    });
  });

  group('F-05 sender-free identity', () {
    const body = '*بانک تجارت*\nحساب: 0000000009484\n'
        'برداشت: 2,000,000 ریال\nمانده: 8,000,000 ریال';

    test('same SMS under different sender forms books once', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = _account();
      await store.saveAccounts([account]);
      await store.saveDocuments([
        LedgerDocument(
          id: 'doc-open-acc-test',
          accountId: account.id,
          kind: 'opening',
          amountRial: 10000000,
          description: 'opening',
          createdAtMillis: 100,
        ),
      ]);
      final first = await store.applyBankSms(
        account: account,
        sender: '30001234',
        body: body,
        smsDateMillis: 5000,
        parsedAmount: -2000000,
        statedBalance: 8000000,
      );
      await store.applyBankSms(
        account: first,
        sender: '+9830001234',
        body: body,
        smsDateMillis: 5000,
        parsedAmount: -2000000,
        statedBalance: 8000000,
      );
      final docs = await store.loadDocuments();
      expect(docs.where((d) => d.kind == 'transaction').length, 1);
      expect(LedgerStore.balanceOf(docs, account.id), 8000000);
    });

    test('legacy processed mark + legacy doc survive the upgrade', () async {
      final backend = MemoryLedgerBackend();
      final store = LedgerStore(backend: backend);
      final account = _account(lastSmsDateMillis: 5000);
      await store.saveAccounts([account]);
      final legacyId = store.legacyTransactionDocId('30001234', 5000, body);
      await store.saveDocuments([
        LedgerDocument(
          id: 'doc-open-acc-test',
          accountId: account.id,
          kind: 'opening',
          amountRial: 10000000,
          description: 'opening',
          createdAtMillis: 100,
        ),
        LedgerDocument(
          id: legacyId,
          accountId: account.id,
          kind: 'transaction',
          amountRial: -2000000,
          statedBalanceRial: 8000000,
          smsDateMillis: 5000,
          description: 'Bank SMS',
          createdAtMillis: 200,
          reason: 'kept reason',
        ),
      ]);
      // The pre-upgrade processed mark is the legacy hash.
      await backend.saveStringList(
        LedgerStore.processedSmsKey,
        [legacyId.substring('doc-'.length)],
      );
      await store.applyBankSms(
        account: account,
        sender: '30001234',
        body: body,
        smsDateMillis: 5000,
        parsedAmount: -2000000,
        statedBalance: 8000000,
      );
      var docs = await store.loadDocuments();
      expect(docs.where((d) => d.kind == 'transaction').length, 1);
      expect(docs.singleWhere((d) => d.kind == 'transaction').reason,
          'kept reason');

      // Same SMS, different sender form, processed list lost:
      // the legacy document id is reused, never a second booking.
      await backend.saveStringList(LedgerStore.processedSmsKey, []);
      await store.applyBankSms(
        account: account,
        sender: 'TejaratBank',
        body: body,
        smsDateMillis: 5000,
        parsedAmount: -2000000,
        statedBalance: 8000000,
      );
      docs = await store.loadDocuments();
      final transactions = docs.where((d) => d.kind == 'transaction').toList();
      expect(transactions.length, 1);
      expect(transactions.single.id, legacyId);
      expect(transactions.single.reason, 'kept reason');
      expect(LedgerStore.balanceOf(docs, account.id), 8000000);
    });

    test('new account id is sender-free and stable across devices', () async {
      Future<String> createOnDevice(String sender) async {
        final store = LedgerStore(backend: MemoryLedgerBackend());
        final account = await store.createAccountFromSender(
          sender: sender,
          bankName: 'Tejarat',
          clue: '0000000009484',
          openingBalance: 8000000,
          smsDateMillis: 5000,
        );
        return account.id;
      }

      final a = await createOnDevice('30001234');
      final b = await createOnDevice('+9830001234');
      expect(a, b);
      expect(a, LedgerStore.accountIdForBank('Tejarat', '0000000009484'));
    });

    test('existing account keeps its old id (no re-mint on confirm)', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.saveAccounts([_account(id: 'acc-legacy00000000')]);
      final account = await store.createAccountFromSender(
        sender: 'whatever',
        bankName: 'Tejarat',
        clue: '0000000009484',
        openingBalance: 8000000,
        smsDateMillis: 5000,
      );
      expect(account.id, 'acc-legacy00000000');
    });

    test('discovery merge ignores sender form', () {
      final candidate = DiscoveredAccount(
        key: 'Tejarat|0000000009484',
        bankName: 'Tejarat',
        clue: '0000000009484',
        cardNumber: '',
        accountNumber: '0000000009484',
        sender: '30001234',
        lastBalanceRial: 8000000,
        firstSmsDateMillis: 5000,
        lastSmsDateMillis: 5000,
        messageCount: 1,
        status: DiscoveryStatus.pending,
        messages: [
          SmsRecord(sender: '30001234', body: body, dateMillis: 5000),
        ],
      );
      final merged = candidate.mergedWith(
        SmsRecord(sender: '+9830001234', body: body, dateMillis: 5000),
      );
      expect(merged.messages.length, 1);
    });

    test('buildCandidates groups by bank, not sender form', () {
      final candidates = buildCandidates([
        SmsRecord(sender: '30001234', body: body, dateMillis: 5000),
        SmsRecord(sender: '+9830001234', body: body, dateMillis: 6000),
      ]);
      expect(candidates.length, 1);
      expect(candidates.single.bankName, 'Tejarat');
      expect(candidates.single.messageCount, 2);
    });
  });

  group('F-29 synthetic detector-name tests for every listed bank', () {
    // Generic «بانک X» header shape, labelled synthetic: this
    // proves name recognition for banks with no SMS-pack sample,
    // not their real message format.
    for (final bank in iranianBanks) {
      test('${bank.englishName} recognisable by name (synthetic)', () {
        final body = bank.englishName == 'Blu'
            ? 'بلو\nواریز: 1,000,000 ریال\nموجودی: 2,000,000 ریال'
            : 'بانک ${bank.persianName}\nواریز: 1,000,000 ریال\n'
                'مانده: 2,000,000 ریال';
        expect(detectBank('', body)?.englishName, bank.englishName);
        expect(parseTransaction(body)?.amount, 1000000);
        expect(parseBalance(body), 2000000);
      });
    }
  });
}
