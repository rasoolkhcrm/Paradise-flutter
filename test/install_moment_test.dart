// Install-moment gating tests (R-248).
//
// Only transactions from SMS dated AFTER the app was installed
// count as "new" and ask for a reason. A historical SMS (dated
// before the install moment) still books its transaction and still
// moves the balance — only the reason banner is skipped.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';

/// A Tejarat deposit SMS body; the dates in the tests are passed
/// separately, so one body serves every case.
const String _tejaratBody =
    '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LedgerStore ledger;

  setUp(() {
    ledger = LedgerStore(backend: MemoryLedgerBackend());
  });

  /// One Tejarat account; [createdAtMillis] is explicit so the
  /// upgrade-fallback tests control the oldest creation time.
  Future<BankAccount> seedAccount({int createdAtMillis = 5000}) async {
    await ledger.saveAccounts([
      BankAccount(
        bankName: 'Tejarat',
        cardNumber: '5859831111222233',
        accountNumber: '0000000009484',
        iban: '',
        balanceRial: 0,
        id: 'acc-tejarat',
        sender: 'tejarat',
        accountClue: '0000000009484',
        createdAtMillis: createdAtMillis,
      ),
    ]);
    return (await ledger.loadAccounts()).single;
  }

  Future<List<LedgerDocument>> transactions() async {
    final docs = await ledger.loadDocuments();
    return docs.where((d) => d.kind == 'transaction').toList();
  }

  group('applyBankSms and the install moment', () {
    test('an SMS dated before the moment books but asks no reason', () async {
      await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
      final account = await seedAccount();

      await ledger.applyBankSms(
        account: account,
        sender: 'tejarat',
        body: _tejaratBody,
        smsDateMillis: 1000,
        parsedAmount: 10000000,
        statedBalance: 10154839,
      );

      // The transaction is booked and the balance moved...
      expect(await transactions(), hasLength(1));
      // ...but no pending reason was enqueued.
      expect(await ledger.loadPendingReasons(), isEmpty);
    });

    test('an SMS dated after the moment enqueues a pending reason', () async {
      await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
      final account = await seedAccount();

      await ledger.applyBankSms(
        account: account,
        sender: 'tejarat',
        body: _tejaratBody,
        smsDateMillis: 3000,
        parsedAmount: 10000000,
        statedBalance: 10154839,
      );

      expect(await transactions(), hasLength(1));
      final pending = await ledger.loadPendingReasons();
      expect(pending, hasLength(1));
      expect(pending.single, (await transactions()).single.id);
    });

    test('an SMS exactly at the moment counts as new', () async {
      await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
      final account = await seedAccount();

      await ledger.applyBankSms(
        account: account,
        sender: 'tejarat',
        body: _tejaratBody,
        smsDateMillis: 2000,
        parsedAmount: 10000000,
        statedBalance: 10154839,
      );

      expect(await ledger.loadPendingReasons(), hasLength(1));
    });

    test('with no moment recorded, it derives before judging (F-19)',
        () async {
      final account = await seedAccount();

      await ledger.applyBankSms(
        account: account,
        sender: 'tejarat',
        body: _tejaratBody,
        smsDateMillis: 1000,
        parsedAmount: 10000000,
        statedBalance: 10154839,
      );

      // The moment derives from the account creation (5000), so
      // the first historical scan stamps historical and asks no
      // reason — the old behaviour stamped it new forever.
      expect(await ledger.loadInstallMoment(), 5000);
      expect(await ledger.loadPendingReasons(), isEmpty);
      expect(await ledger.pendingReasonDocuments(), isEmpty);
      expect(await ledger.historicalUnreasonedDocuments(), hasLength(1));
    });
  });

  group('recordInstallMomentIfAbsent', () {
    test('never overwrites an existing moment', () async {
      expect(
        await ledger.recordInstallMomentIfAbsent(nowMillis: 5000),
        5000,
      );
      expect(
        await ledger.recordInstallMomentIfAbsent(nowMillis: 9000),
        5000,
      );
      expect(await ledger.loadInstallMoment(), 5000);
    });

    test('upgrade fallback: the oldest account creation time', () async {
      // The app was installed before this rule existed, so no
      // moment was ever recorded: the moment falls back to the
      // oldest existing account's creation time.
      await ledger.saveAccounts([
        BankAccount(
          bankName: 'Tejarat',
          cardNumber: '5859831111222233',
          accountNumber: '0000000009484',
          iban: '',
          balanceRial: 0,
          id: 'acc-tejarat',
          sender: 'tejarat',
          accountClue: '0000000009484',
          createdAtMillis: 3000,
        ),
        BankAccount(
          bankName: 'Refah',
          cardNumber: '',
          accountNumber: '000006789',
          iban: '',
          balanceRial: 0,
          id: 'acc-refah',
          sender: 'RighTel',
          accountClue: '000006789',
          createdAtMillis: 1000,
        ),
      ]);
      expect(await ledger.loadInstallMoment(), isNull);

      expect(
        await ledger.recordInstallMomentIfAbsent(nowMillis: 99999),
        1000,
      );
      expect(await ledger.loadInstallMoment(), 1000);
    });

    test('recording the moment touches nothing else', () async {
      final account = await seedAccount(createdAtMillis: 7000);
      await ledger.applyBankSms(
        account: account,
        sender: 'tejarat',
        body: _tejaratBody,
        smsDateMillis: 3000,
        parsedAmount: 10000000,
        statedBalance: 10154839,
      );
      final accountsBefore =
          (await ledger.loadAccounts()).map((a) => a.toJson()).toList();
      final docsBefore =
          (await ledger.loadDocuments()).map((d) => d.toJson()).toList();
      final pendingBefore = await ledger.loadPendingReasons();

      await ledger.recordInstallMomentIfAbsent(nowMillis: 8000);

      expect(
        (await ledger.loadAccounts()).map((a) => a.toJson()).toList(),
        accountsBefore,
      );
      expect(
        (await ledger.loadDocuments()).map((d) => d.toJson()).toList(),
        docsBefore,
      );
      expect(await ledger.loadPendingReasons(), pendingBefore);
    });
  });

  group('pruneHistoricalPendingReasons', () {
    test('drops pending ids whose SMS predates the moment', () async {
      // The account predates the moment, so the fallback does not
      // move it: the moment stays exactly 2000.
      await seedAccount(createdAtMillis: 5000);
      await ledger.saveDocuments([
        LedgerDocument(
          id: 'doc-old',
          accountId: 'acc-tejarat',
          kind: 'transaction',
          amountRial: 10000000,
          smsDateMillis: 1000,
          description: 'historical',
          createdAtMillis: 1000,
        ),
        LedgerDocument(
          id: 'doc-new',
          accountId: 'acc-tejarat',
          kind: 'transaction',
          amountRial: 10000000,
          smsDateMillis: 3000,
          description: 'new',
          createdAtMillis: 3000,
        ),
      ]);
      await ledger.enqueuePendingReason('doc-old');
      await ledger.enqueuePendingReason('doc-new');
      await ledger.enqueuePendingReason('missing-doc');
      await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);

      expect(await ledger.pruneHistoricalPendingReasons(), 1);
      // The new transaction and the unresolvable id stay; only
      // the historical one was dropped.
      expect(
        await ledger.loadPendingReasons(),
        ['doc-new', 'missing-doc'],
      );
    });

    test('returns 0 and changes nothing when no moment is recorded', () async {
      await seedAccount();
      await ledger.enqueuePendingReason('doc-old');

      expect(await ledger.pruneHistoricalPendingReasons(), 0);
      expect(await ledger.loadPendingReasons(), ['doc-old']);
    });
  });

  group('loadInstallMoment', () {
    test('returns null when nothing was ever recorded', () async {
      expect(await ledger.loadInstallMoment(), isNull);
    });
  });
}
