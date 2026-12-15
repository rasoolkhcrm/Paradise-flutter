// Confirm-first account discovery logic tests (R-246, D-046).
//
// Pure-logic tests for lib/sms/account_discovery.dart: the scan
// only DETECTS candidate accounts from message bodies and creates
// nothing until the owner confirms a candidate on the review page.
// The SMS bodies below are SYNTHETIC (invented numbers in the same
// format as the real messages, copied from the R-062 test samples),
// never the owner's real data.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A Tejarat deposit SMS for account 0000000009484.
const String _tejaratBody =
    '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';

/// The same account, a later message with a newer balance.
const String _tejaratLaterBody =
    '*بانک تجارت*\nحساب: 0000000009484\nواریز: 5,000,000 ریال\nاز طریق: همراه بانک\nمانده: 9,000,000 ریال\n1405/07/08\n10:15';

/// A Refah purchase SMS for account 000006789.
const String _refahBody =
    'بانک رفاه\nحساب 000006789\nخرید -150,000\nمانده 2,000,000\n08/25-12:19';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LedgerStore ledger;
  late AccountDiscoveryStore discovery;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ledger = LedgerStore(backend: MemoryLedgerBackend());
    discovery = AccountDiscoveryStore();
  });

  group('candidateFromMessage', () {
    test('returns null for an OTP message', () {
      final candidate = candidateFromMessage(
        SmsRecord(
          sender: 'Blu',
          body: 'رمز پویا: 123456\nمبلغ خرید: 100,000 تومان',
          dateMillis: 1000,
        ),
      );
      expect(candidate, isNull);
    });

    test('returns null for an advertising message', () {
      final candidate = candidateFromMessage(
        SmsRecord(
          sender: 'Blu',
          body: 'جشنواره فروش ویژه! تا ۵۰٪ تخفیف برای همه مشتریان',
          dateMillis: 1000,
        ),
      );
      expect(candidate, isNull);
    });

    test('returns null for a message with no bank', () {
      final candidate = candidateFromMessage(
        SmsRecord(
          sender: 'unknown',
          body: 'پرداخت 100,000 تومان انجام شد',
          dateMillis: 1000,
        ),
      );
      expect(candidate, isNull);
    });

    test('returns null for a message with no amount or balance', () {
      final candidate = candidateFromMessage(
        SmsRecord(
          sender: 'RighTel',
          body: 'بانک رفاه\nبه سامانه همراه بانک خوش آمدید',
          dateMillis: 1000,
        ),
      );
      expect(candidate, isNull);
    });

    test('groups messages by bank and clue into one candidate', () {
      final first = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratBody,
          dateMillis: 1000,
        ),
      );
      final second = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratLaterBody,
          dateMillis: 2000,
        ),
      );
      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(first!.key, second!.key);
      expect(first.bankName, 'Tejarat');
      expect(first.clue, '0000000009484');
    });
  });

  group('AccountDiscoveryStore merging', () {
    test('merges a second message into the same candidate', () async {
      final first = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratBody,
          dateMillis: 1000,
        ),
      )!;
      final second = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratLaterBody,
          dateMillis: 2000,
        ),
      )!;
      await discovery.upsert(first);
      await discovery.upsert(second);

      final stored = await discovery.load();
      expect(stored, hasLength(1));
      final candidate = stored.single;
      expect(candidate.messageCount, 2);
      // The balance follows the newest balance-stating message.
      expect(candidate.lastBalanceRial, 9000000);
      // Messages are stored oldest first.
      expect(candidate.messages.first.dateMillis, 1000);
      expect(candidate.messages.last.dateMillis, 2000);
    });

    test('re-upserting the same message never duplicates it', () async {
      final candidate = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratBody,
          dateMillis: 1000,
        ),
      )!;
      await discovery.upsert(candidate);
      await discovery.upsert(candidate);

      final stored = await discovery.load();
      expect(stored, hasLength(1));
      expect(stored.single.messageCount, 1);
    });

    test('a skipped candidate stays skipped after a new message', () async {
      final first = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratBody,
          dateMillis: 1000,
        ),
      )!;
      await discovery.upsert(first);
      await discovery.upsert(
        first.withStatus(DiscoveryStatus.skipped),
      );

      // A later message for the same account re-detects the
      // candidate but must not un-skip it.
      final second = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratLaterBody,
          dateMillis: 2000,
        ),
      )!;
      await discovery.upsert(second);

      final stored = await discovery.load();
      expect(stored, hasLength(1));
      expect(stored.single.status, DiscoveryStatus.skipped);
      expect(stored.single.messageCount, 2);
    });

    test('removeForAccounts keeps unbooked candidate for confirm-merge',
        () async {
      final refah = candidateFromMessage(
        SmsRecord(
          sender: 'RighTel',
          body: _refahBody,
          dateMillis: 1000,
        ),
      )!;
      final tejarat = candidateFromMessage(
        SmsRecord(
          sender: 'tejarat',
          body: _tejaratBody,
          dateMillis: 1000,
        ),
      )!;
      await discovery.upsert(refah);
      await discovery.upsert(tejarat);
      expect(await discovery.load(), hasLength(2));

      // The Tejarat account now exists (created elsewhere and
      // synced in, for example): its candidate still holds
      // unbooked messages, so it is kept and confirming it
      // books onto the existing account (audit F-18) instead
      // of silently dropping the messages.
      await ledger.createAccountFromSender(
        sender: 'tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        accountNumber: '0000000009484',
        openingBalance: 0,
        smsDateMillis: 500,
      );
      await discovery.removeForAccounts(await ledger.loadAccounts());

      final remaining = await discovery.load();
      expect(remaining, hasLength(2));
    });
  });

  group('applyOrDiscover', () {
    test('an unknown-account SMS is discovered, nothing is created', () async {
      final result = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: SmsRecord(
          sender: 'RighTel',
          body: _refahBody,
          dateMillis: 1000,
        ),
      );

      expect(result.outcome, SmsApplyOutcome.discovered);
      expect(result.account, isNull);
      // No account was created and no transaction was booked.
      expect(await ledger.loadAccounts(), isEmpty);
      expect(
        (await ledger.loadDocuments())
            .where((d) => d.kind == 'transaction')
            .toList(),
        isEmpty,
      );
      // The candidate is stored for the review page instead.
      final candidates = await discovery.load();
      expect(candidates, hasLength(1));
      expect(candidates.single.bankName, 'Refah');
    });

    test('a known-account SMS is applied', () async {
      final account = await ledger.createAccountFromSender(
        sender: 'tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        accountNumber: '0000000009484',
        openingBalance: 0,
        smsDateMillis: 500,
      );
      final result = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: SmsRecord(
          sender: 'tejarat',
          body: _tejaratBody,
          dateMillis: 1000,
        ),
      );

      expect(result.outcome, SmsApplyOutcome.applied);
      expect(result.account, isNotNull);
      expect(result.account!.id, account.id);
      final transactions = (await ledger.loadDocuments())
          .where((d) => d.kind == 'transaction')
          .toList();
      expect(transactions, hasLength(1));
      expect(transactions.single.amountRial, 10000000);
      // A routed message never becomes a candidate.
      expect(await discovery.load(), isEmpty);
    });

    test('an OTP message is ignored', () async {
      final result = await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: SmsRecord(
          sender: 'Blu',
          body: 'رمز پویا: 123456\nمبلغ خرید: 100,000 تومان',
          dateMillis: 1000,
        ),
      );

      expect(result.outcome, SmsApplyOutcome.ignored);
      expect(await ledger.loadAccounts(), isEmpty);
      expect(await discovery.load(), isEmpty);
    });

    test('existing accounts are untouched by discovery', () async {
      final account = await ledger.createAccountFromSender(
        sender: 'tejarat',
        bankName: 'Tejarat',
        clue: '0000000009484',
        accountNumber: '0000000009484',
        openingBalance: 5000000,
        smsDateMillis: 500,
      );
      // A Refah SMS for an unknown account is discovered; the
      // existing Tejarat account is not touched at all.
      await applyOrDiscover(
        ledger: ledger,
        discovery: discovery,
        message: SmsRecord(
          sender: 'RighTel',
          body: _refahBody,
          dateMillis: 1000,
        ),
      );

      final accounts = await ledger.loadAccounts();
      expect(accounts, hasLength(1));
      expect(accounts.single.id, account.id);
      expect(accounts.single.balanceRial, 5000000);
    });
  });
}
