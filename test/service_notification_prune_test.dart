// Service notification count tests (R-256).
//
// Regression test for the bug the owner reported on v1.2.0
// (2026-12-10, screenshot 19:43): the notification still said
// "۸۱ تراکنش جدید" even though v1.2.0 was supposed to count
// only post-install transactions.
//
// The cause was verified in code: the prune that drops
// historical pending reasons existed (LedgerStore
// .pruneHistoricalPendingReasons) but it only ran from the
// standalone BankAccountsPage. The notification count was
// computed elsewhere — the Dashboard (the first screen at every
// launch) counted the raw pending list and re-pushed it to the
// notification on every launch, and the background SMS engine
// refreshed the count from the same unpruned list. So the 81
// historical entries from v1.1.0's auto-scan were re-counted
// forever.
//
// These tests prove: the refresher (and therefore the
// notification) never counts a transaction that arrived before
// the install moment, and does count one that arrived after it.

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';

/// A Tejarat deposit SMS body; the dates in the tests are passed
/// separately, so one body serves every case (same body as the
/// install-moment tests).
const String _tejaratBody =
    '*بانک تجارت*\nحساب: 0000000009484\nواریز: 10,000,000 ریال\nاز طریق: همراه بانک\nمانده: 10,154,839 ریال\n1405/07/07\n19:27';

Future<BankAccount> _seedAccount(
  LedgerStore ledger, {
  int createdAtMillis = 5000,
}) async {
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

Future<void> _applySms(
  LedgerStore ledger,
  BankAccount account, {
  required int smsDateMillis,
}) async {
  await ledger.applyBankSms(
    account: account,
    sender: 'tejarat',
    body: _tejaratBody,
    smsDateMillis: smsDateMillis,
    parsedAmount: 10000000,
    statedBalance: 10154839,
  );
}

void main() {
  test('historical transactions are never counted in the notification',
      () async {
    // The owner's v1.1.0 case: the SMS arrived (and was enqueued
    // as "needs reason") BEFORE the install moment was recorded
    // — the moment did not exist yet when the auto-scan ran.
    final ledger = LedgerStore(backend: MemoryLedgerBackend());
    final account = await _seedAccount(ledger);
    await _applySms(ledger, account, smsDateMillis: 1000);
    // Counting pending reasons records the install moment first
    // (audit Batch 1, item 13d; derived from the account's
    // creation time here), so the historical entry is never
    // counted even before any explicit prune runs.
    expect(
      (await ledger.pendingReasonDocuments()).length,
      0,
      reason: 'the historical entry is never counted',
    );

    String? pushedTitle;
    String? pushedBody;
    final refresher = ServiceNotificationRefresher(
      ledger: ledger,
      isConnected: () => false,
      update: (content) async {
        pushedTitle = content.title;
        pushedBody = content.body;
      },
      loadObligations: () async => const [],
      loadRatesHistory: () async => const [],
    );
    await refresher.refresh();

    // The prune ran inside the refresh: the historical entry is
    // gone from the pending set, so the count is zero and the
    // notification no longer claims a new transaction.
    expect((await ledger.pendingReasonDocuments()).isEmpty, isTrue);
    expect(pushedTitle, 'آفلاین');
    expect(pushedBody, 'آفلاین — به‌محض اتصال همگام می‌شود');
    expect(pushedTitle, isNot(contains('تراکنش جدید')));
  });

  test('post-install transactions without a reason ARE counted', () async {
    final ledger = LedgerStore(backend: MemoryLedgerBackend());
    final account = await _seedAccount(ledger, createdAtMillis: 2000);
    // A historical entry from before the install moment...
    await _applySms(ledger, account, smsDateMillis: 1000);
    // ...and the install moment is recorded...
    await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
    // ...and a genuinely new SMS arrives after it.
    await _applySms(ledger, account, smsDateMillis: 3000);

    String? pushedTitle;
    String? pushedBody;
    final refresher = ServiceNotificationRefresher(
      ledger: ledger,
      isConnected: () => false,
      update: (content) async {
        pushedTitle = content.title;
        pushedBody = content.body;
      },
      loadObligations: () async => const [],
      loadRatesHistory: () async => const [],
    );
    await refresher.refresh();

    // Exactly one new transaction: the historical one was pruned,
    // the post-install one is still pending a reason. The count
    // lives in the TITLE ("۱ تراکنش جدید"); the body is the
    // offline status line, not a second count.
    expect(pushedTitle, '۱ تراکنش جدید');
    expect(pushedBody, 'آفلاین — به‌محض اتصال همگام می‌شود');
    expect((await ledger.pendingReasonDocuments()).length, 1);
  });

  test('stale and non-SMS pending ids are never counted (R-283)', () async {
    // V3 audit: the Assets page used to read the RAW pending id
    // list (loadPendingReasons) for its "جدید" marks while the
    // notification count used the RESOLVED set
    // (pendingReasonDocuments). The raw list can hold ids that no
    // longer resolve to a document (a deleted transaction) or to
    // a document that is not an SMS transaction — those must never
    // count anywhere, or the marks would disagree with the
    // notification number. The fix makes every consumer read the
    // resolved set; this test proves the resolved set is the
    // single source of truth.
    final ledger = LedgerStore(backend: MemoryLedgerBackend());
    final account = await _seedAccount(ledger);
    await ledger.recordInstallMomentIfAbsent(nowMillis: 2000);
    await _applySms(ledger, account, smsDateMillis: 3000);
    // A manual (non-SMS) document whose id reached the pending
    // list, and a stale id with no document at all. (Appended to
    // the existing documents — saveDocuments replaces the list.)
    final docs = await ledger.loadDocuments();
    docs.add(
      LedgerDocument(
        id: 'doc-manual',
        accountId: account.id,
        kind: 'transaction',
        amountRial: 5000000,
        smsDateMillis: 3000,
        description: 'دستی',
        createdAtMillis: 3000,
        source: 'manual',
      ),
    );
    await ledger.saveDocuments(docs);
    await ledger.enqueuePendingReason('doc-manual');
    await ledger.enqueuePendingReason('doc-gone');

    // The raw list holds all three ids...
    expect((await ledger.loadPendingReasons()).length, 3);
    // ...but only the real post-install SMS transaction counts.
    expect((await ledger.pendingReasonDocuments()).length, 1);
    expect(
      (await ledger.pendingReasonDocuments()).single.id,
      isNot(anyOf('doc-manual', 'doc-gone')),
    );

    String? pushedTitle;
    final refresher = ServiceNotificationRefresher(
      ledger: ledger,
      isConnected: () => false,
      update: (content) async {
        pushedTitle = content.title;
      },
      loadObligations: () async => const [],
      loadRatesHistory: () async => const [],
    );
    await refresher.refresh();
    expect(pushedTitle, '۱ تراکنش جدید');
  });
}
