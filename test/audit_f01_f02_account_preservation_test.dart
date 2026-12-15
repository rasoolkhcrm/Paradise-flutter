// Audit F-01/F-02 regression tests (2026-12-15 deep audit).
//
// F-01 CRITICAL: the due-matched SMS path saved a ONE-account list
// through the whole-list saveAccounts, deleting every other account
// from local storage (unawaited, and dropping the holder name).
// F-02 HIGH: every SMS/manual/reconcile balance refresh rebuilt the
// account without holderName/expiry/lowBalanceThresholdRial, and
// the wipe then uploaded to the server.
//
// Every variant below runs with several accounts stored and checks
// that ALL of them — and every field of the refreshed one — survive.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';

const _holder = 'Holder Name';
const _expiry = '1407/01';
const _threshold = 5000000;

BankAccount _account(
  String id, {
  int balanceRial = 1000000,
  String holderName = _holder,
  int? lastSmsDateMillis = 1000,
}) {
  return BankAccount(
    id: id,
    bankName: 'Tejarat',
    cardNumber: '621986100000000$id',
    accountNumber: '000000000$id',
    iban: 'IR00000000000000000000000$id',
    balanceRial: balanceRial,
    holderName: holderName,
    expiry: _expiry,
    sender: 'sender-$id',
    accountClue: '000$id',
    ledgerAccountId: 'ledger-$id',
    createdAtMillis: 100,
    lastSmsDateMillis: lastSmsDateMillis,
    updatedAtMillis: 200,
    lowBalanceThresholdRial: _threshold,
  );
}

LedgerDocument _doc(
  String id,
  String accountId,
  int amountRial, {
  String kind = 'opening',
  String source = 'sms',
  String dueId = '',
  int createdAtMillis = 100,
}) {
  return LedgerDocument(
    id: id,
    accountId: accountId,
    kind: kind,
    amountRial: amountRial,
    description: 'test',
    createdAtMillis: createdAtMillis,
    source: source,
    dueId: dueId,
  );
}

/// Three stored accounts (1, 2, 3), each with an opening document
/// matching its cached balance unless overridden.
Future<LedgerStore> _storeWithThreeAccounts({
  MemoryLedgerBackend? backend,
  List<LedgerDocument>? documents,
  BankAccount? first,
}) async {
  final store = LedgerStore(backend: backend ?? MemoryLedgerBackend());
  await store.saveAccounts([
    first ?? _account('1'),
    _account('2', balanceRial: 2000000),
    _account('3', balanceRial: 3000000),
  ]);
  await store.saveDocuments(
    documents ??
        [
          _doc('doc-open-1', '1', 1000000),
          _doc('doc-open-2', '2', 2000000),
          _doc('doc-open-3', '3', 3000000),
        ],
  );
  return store;
}

void _expectAllAccountsIntact(
  List<BankAccount> accounts, {
  required int firstBalanceRial,
}) {
  expect(accounts.map((a) => a.id), ['1', '2', '3'],
      reason: 'no account may vanish');
  final first = accounts.first;
  expect(first.balanceRial, firstBalanceRial);
  expect(first.holderName, _holder, reason: 'holder name preserved');
  expect(first.expiry, _expiry, reason: 'expiry preserved');
  expect(first.lowBalanceThresholdRial, _threshold,
      reason: 'low-balance threshold preserved');
  expect(first.cardNumber, '6219861000000001');
  expect(first.updatedAtMillis, 200,
      reason: 'a balance refresh is not a details edit (R-026)');
  for (final other in accounts.skip(1)) {
    expect(other.holderName, _holder);
    expect(other.expiry, _expiry);
    expect(other.lowBalanceThresholdRial, _threshold);
  }
  expect(accounts[1].balanceRial, 2000000);
  expect(accounts[2].balanceRial, 3000000);
}

/// Backend whose processed-SMS mark always fails to persist, to
/// drive the applyBankSms failure path that also refreshes the
/// account cache.
class _ProcessedMarkFailingBackend extends MemoryLedgerBackend {
  @override
  Future<bool> saveStringList(String key, List<String> value) async {
    if (key == LedgerStore.processedSmsKey) {
      return false;
    }
    return super.saveStringList(key, value);
  }
}

void main() {
  group('audit F-01/F-02 account preservation', () {
    test('withCachedBalanceRial carries every field over', () {
      final refreshed = _account('1').withCachedBalanceRial(42);
      expect(refreshed.balanceRial, 42);
      expect(refreshed.holderName, _holder);
      expect(refreshed.expiry, _expiry);
      expect(refreshed.lowBalanceThresholdRial, _threshold);
      expect(refreshed.lastSmsDateMillis, 1000);
      expect(refreshed.updatedAtMillis, 200);
    });

    test(
        'F-01: due-matched SMS with a stale cached balance keeps '
        'every other account and every field', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      // The due document already moved the ledger sum to 500000,
      // but the cached balance still says 1000000: exactly the
      // branch that used to saveAccounts([updated]).
      final store = await _storeWithThreeAccounts(
        documents: [
          _doc('doc-open-1', '1', 1000000),
          _doc(
            'doc-due-1',
            '1',
            -500000,
            kind: 'transaction',
            source: 'due',
            dueId: 'due-1',
            createdAtMillis: now,
          ),
          _doc('doc-open-2', '2', 2000000),
          _doc('doc-open-3', '3', 3000000),
        ],
      );
      final account = (await store.loadAccounts()).first;
      final result = await store.applyBankSms(
        account: account,
        sender: 'sender-1',
        body: 'due confirmation',
        smsDateMillis: now,
        parsedAmount: -500000,
        statedBalance: 500000,
      );
      expect(result.balanceRial, 500000);
      expect(result.holderName, _holder);
      _expectAllAccountsIntact(
        await store.loadAccounts(),
        firstBalanceRial: 500000,
      );
    });

    test('F-02: a normal applied SMS refresh preserves the fields', () async {
      final store = await _storeWithThreeAccounts();
      final account = (await store.loadAccounts()).first;
      final result = await store.applyBankSms(
        account: account,
        sender: 'sender-1',
        body: 'deposit',
        smsDateMillis: 2000,
        parsedAmount: 250000,
        statedBalance: 1250000,
      );
      expect(result.balanceRial, 1250000);
      expect(result.lastSmsDateMillis, 2000);
      _expectAllAccountsIntact(
        await store.loadAccounts(),
        firstBalanceRial: 1250000,
      );
    });

    test(
        'F-02: processed-mark save failure still preserves '
        'accounts and fields', () async {
      final store = await _storeWithThreeAccounts(
        backend: _ProcessedMarkFailingBackend(),
      );
      final account = (await store.loadAccounts()).first;
      final result = await store.applyBankSms(
        account: account,
        sender: 'sender-1',
        body: 'deposit with failing dedup mark',
        smsDateMillis: 2000,
        parsedAmount: 250000,
        statedBalance: 1250000,
      );
      expect(result.balanceRial, 1250000);
      _expectAllAccountsIntact(
        await store.loadAccounts(),
        firstBalanceRial: 1250000,
      );
    });

    test('F-02: a manual transaction refresh preserves the fields', () async {
      final store = await _storeWithThreeAccounts();
      final account = (await store.loadAccounts()).first;
      final result = await store.addManualTransaction(
        account: account,
        amountRial: -100000,
        reason: 'test',
      );
      expect(result.balanceRial, 900000);
      _expectAllAccountsIntact(
        await store.loadAccounts(),
        firstBalanceRial: 900000,
      );
    });

    test('F-02: reconcile to a stated balance preserves the fields', () async {
      final store = await _storeWithThreeAccounts();
      final account = (await store.loadAccounts()).first;
      final result = await store.reconcileBalanceToStated(
        account: account,
        sender: 'sender-1',
        body: 'balance statement',
        smsDateMillis: 2000,
        statedBalance: 1100000,
      );
      expect(result.balanceRial, 1100000);
      _expectAllAccountsIntact(
        await store.loadAccounts(),
        firstBalanceRial: 1100000,
      );
    });

    test(
        'a refresh from a stale snapshot does not clobber a newer '
        'stored holder name', () async {
      final store = await _storeWithThreeAccounts();
      final stale = (await store.loadAccounts()).first;
      // The owner edits the holder name after the snapshot was
      // taken; the SMS refresh must build on the stored row.
      await store.updateAccount(
        stale.copyWith(holderName: 'New Holder', updatedAtMillis: 300),
      );
      await store.applyBankSms(
        account: stale,
        sender: 'sender-1',
        body: 'deposit after edit',
        smsDateMillis: 2000,
        parsedAmount: 250000,
        statedBalance: 1250000,
      );
      final accounts = await store.loadAccounts();
      expect(accounts.map((a) => a.id), ['1', '2', '3']);
      expect(accounts.first.holderName, 'New Holder');
      expect(accounts.first.expiry, _expiry);
      expect(accounts.first.lowBalanceThresholdRial, _threshold);
      expect(accounts.first.balanceRial, 1250000);
    });
  });
}
