// R-353: full bank identifiers sync and display unmasked.
//
// The owner superseded the last-4-only rule on 2026-12-14:
// complete card/account/Sheba numbers sync phone <-> Windows,
// show complete on the bank card and in account details, and
// are never masked in the app. A known full number must never
// be clobbered by an empty or last-4 value from an older or
// less-informed client, and the first sync after upgrade
// backfills existing accounts even when the R-352 watermark is
// already set.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/bank_identifiers.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_pull.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _card = '6219861034567890';
const _account = '0000012345';
const _sheba = 'IR123456789012345678901234';

BankAccount _bank({
  String cardNumber = _card,
  String accountNumber = _account,
  String iban = _sheba,
  int updatedAtMillis = 2000,
}) {
  return BankAccount(
    bankName: 'Tejarat',
    cardNumber: cardNumber,
    accountNumber: accountNumber,
    iban: iban,
    balanceRial: 5000000,
    id: 'acc-1',
    updatedAtMillis: updatedAtMillis,
  );
}

Map<String, dynamic> _serverRow(BankAccount account) =>
    bankAccountSyncPayload(account);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('display (R-353)', () {
    test('a known full number shows complete, grouped, Persian digits', () {
      expect(
        formatBankIdentifier(_card, 'fa'),
        '۶۲۱۹ ۸۶۱۰ ۳۴۵۶ ۷۸۹۰',
      );
      expect(
        formatBankIdentifier(_sheba, 'fa'),
        'IR۱۲ ۳۴۵۶ ۷۸۹۰ ۱۲۳۴ ۵۶۷۸ ۹۰۱۲ ۳۴',
      );
    });

    test('only a known tail shows as a tail, never invented digits', () {
      expect(formatBankIdentifier('7890', 'fa'), '•••• ۷۸۹۰');
      expect(formatBankIdentifier('', 'fa'), '');
    });
  });

  group('merge rule (R-353)', () {
    test('empty or last-4 remote never clobbers a local full number', () {
      for (final remote in ['', '7890']) {
        expect(
          mergeBankIdentifier(
            local: _card,
            remote: remote,
            localUpdatedMillis: 1000,
            remoteUpdatedMillis: 9000,
          ),
          _card,
        );
      }
    });

    test('a fuller remote backfills a local tail even when older', () {
      expect(
        mergeBankIdentifier(
          local: '7890',
          remote: _card,
          localUpdatedMillis: 9000,
          remoteUpdatedMillis: 1000,
        ),
        _card,
      );
    });

    test('newer clock corrects, older clock cannot resurrect', () {
      expect(
        mergeBankIdentifier(
          local: _card,
          remote: '6037991123456789',
          localUpdatedMillis: 1000,
          remoteUpdatedMillis: 2000,
        ),
        '6037991123456789',
      );
      expect(
        mergeBankIdentifier(
          local: '6037991123456789',
          remote: _card,
          localUpdatedMillis: 2000,
          remoteUpdatedMillis: 1000,
        ),
        '6037991123456789',
      );
    });
  });

  group('pull (R-353)', () {
    test('payload round-trip: a fresh device receives full numbers', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      final pull = SyncPullService(ledgerStore: ledger);
      await pull.applySnapshot({
        'bank_accounts': [_serverRow(_bank())],
      });
      final account = (await ledger.loadAccounts()).single;
      expect(account.cardNumber, _card);
      expect(account.accountNumber, _account);
      expect(account.iban, _sheba);
    });

    test('existing tail-only account is filled and the parked tail clears',
        () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      // Pre-R-353 pull parked the last-4 in accountNumber.
      await ledger.saveAccounts([
        _bank(cardNumber: '', accountNumber: '7890', iban: ''),
      ]);
      final pull = SyncPullService(ledgerStore: ledger);
      await pull.applySnapshot({
        'bank_accounts': [_serverRow(_bank())],
      });
      final account = (await ledger.loadAccounts()).single;
      expect(account.cardNumber, _card);
      expect(account.accountNumber, _account);
      expect(account.iban, _sheba);
    });

    test('server empty/last-4 never clobbers local full numbers', () async {
      final ledger = LedgerStore(backend: MemoryLedgerBackend());
      await ledger.saveAccounts([_bank()]);
      final pull = SyncPullService(ledgerStore: ledger);
      // An older client's row: no full identifier columns at all.
      await pull.applySnapshot({
        'bank_accounts': [
          {
            'id': syncUuidForLocalId('acc-1'),
            'bank_name': 'Tejarat',
            'account_number_last4': '7890',
            'balance_rial': 6000000,
            'holder_name': '',
          },
        ],
      });
      var account = (await ledger.loadAccounts()).single;
      expect(account.cardNumber, _card);
      expect(account.accountNumber, _account);
      expect(account.iban, _sheba);
      expect(account.balanceRial, 6000000);
      // A newer row carrying empty identifiers (a device that
      // does not know them yet) also keeps the full numbers.
      final emptyRow = _serverRow(
        _bank(cardNumber: '', accountNumber: '7890', iban: '')
            .copyWith(updatedAtMillis: 9000),
      )..remove('details_updated_at');
      await pull.applySnapshot({
        'bank_accounts': [emptyRow],
      });
      account = (await ledger.loadAccounts()).single;
      expect(account.cardNumber, _card);
      expect(account.accountNumber, _account);
      expect(account.iban, _sheba);
    });
  });

  test('backfill enqueues existing accounts once after upgrade', () async {
    // A device that already ran v1.9.9: the R-352 watermark is
    // set and the account has not changed since. The separate
    // identifier watermark must still backfill it once.
    SharedPreferences.setMockInitialValues({
      SyncCoordinator.parityWatermarkKey: 5000,
    });
    final ledger = LedgerStore(backend: JsonStore());
    await ledger.saveAccounts([_bank(updatedAtMillis: 1000)]);

    final outbox = SyncOutbox();
    final uploaded = <Map<String, dynamic>>[];
    final coordinator = SyncCoordinator(
      outbox: outbox,
      uploadOutbox: () async {
        for (final entry in List.of(outbox.entries)) {
          uploaded.add({
            'entity': entry.entity,
            'payload': jsonDecode(entry.payloadJson),
          });
          outbox.removeConfirmed(entry.id);
        }
        return uploaded.length;
      },
      pull: SyncPullService(
        invoke: (name, body) async => <String, dynamic>{},
      ),
    );
    await coordinator.syncNow();
    final bankEntries =
        uploaded.where((e) => e['entity'] == 'bank_account').toList();
    expect(bankEntries, hasLength(1));
    final payload = bankEntries.single['payload'] as Map<String, dynamic>;
    expect(payload['card_number'], _card);
    expect(payload['account_number'], _account);
    expect(payload['sheba'], _sheba);

    // Second run: watermark set, nothing changed, no re-enqueue.
    uploaded.clear();
    await coordinator.syncNow();
    expect(
      uploaded.where((e) => e['entity'] == 'bank_account'),
      isEmpty,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getInt(SyncCoordinator.bankIdentifierWatermarkKey),
      isNotNull,
    );
  });
}
