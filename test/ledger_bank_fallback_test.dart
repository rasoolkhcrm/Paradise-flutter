// Bank-level SMS fallback tests (R-090, R-147): when the sender
// is unknown, a message still routes to its account when exactly
// ONE account exists for the bank detected from the message body
// alone. With several accounts of that bank there is no safe
// guess, and the fallback itself never creates an account.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sms/bank_detector.dart';

// Hint-less Tejarat message (no account or card number anywhere,
// like the Blu messages in R-090): the bank is recognised from
// the body alone.
const _tejaratBody =
    '*بانک تجارت*\nواریز: 10,000,000 ریال\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';

void main() {
  group('findAccountForSms bank-level fallback (R-090, R-147)', () {
    test('detects the bank from the hint-less body alone', () {
      expect(detectBank('', _tejaratBody)?.englishName, 'Tejarat');
    });

    test('unknown sender + single account of the bank → matched',
        () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'tejarat-owner',
        bankName: 'Tejarat',
        openingBalance: 0,
        smsDateMillis: 1000,
      );
      final matched = await store.findAccountForSms(
        sender: 'unknown-xyz',
        body: _tejaratBody,
      );
      expect(matched, isNotNull);
      expect(matched!.id, account.id);
      expect(matched.bankName, 'Tejarat');
    });

    test('unknown sender + two accounts of the bank → not matched',
        () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.createAccountFromSender(
        sender: 'sender-a',
        bankName: 'Tejarat',
        clue: '1111',
        openingBalance: 0,
        smsDateMillis: 1000,
      );
      await store.createAccountFromSender(
        sender: 'sender-b',
        bankName: 'Tejarat',
        clue: '2222',
        openingBalance: 0,
        smsDateMillis: 1000,
      );
      final matched = await store.findAccountForSms(
        sender: 'unknown-xyz',
        body: _tejaratBody,
      );
      expect(matched, isNull);
      // The fallback itself creates nothing: still exactly the
      // two accounts that were set up, no duplicate.
      expect((await store.loadAccounts()).length, 2);
    });

    test('unknown sender + single account of another bank → not matched',
        () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      await store.createAccountFromSender(
        sender: 'sepah-owner',
        bankName: 'Sepah',
        openingBalance: 0,
        smsDateMillis: 1000,
      );
      final matched = await store.findAccountForSms(
        sender: 'unknown-xyz',
        body: _tejaratBody,
      );
      expect(matched, isNull);
    });

    test('known sender still matches as before', () async {
      final store = LedgerStore(backend: MemoryLedgerBackend());
      final account = await store.createAccountFromSender(
        sender: 'tejarat-owner',
        bankName: 'Tejarat',
        openingBalance: 0,
        smsDateMillis: 1000,
      );
      final matched = await store.findAccountForSms(
        sender: 'tejarat-owner',
        body: _tejaratBody,
      );
      expect(matched, isNotNull);
      expect(matched!.id, account.id);
    });
  });
}
