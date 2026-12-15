// Sync payload tests (R-019, D-019).
//
// The sync-ingest Edge Function validates every entry strictly
// before writing anything: any extra or missing key, a non-uuid id,
// a zero amount or a wrong direction rejects the whole request with
// 400. These tests prove the Dart builders produce exactly the shape
// the function accepts — the same rules as
// supabase/functions/sync-ingest/index.ts, mirrored here so a
// payload regression is caught without a live call.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/sync/sync_payloads.dart';

void main() {
  group('syncUuidForLocalId', () {
    test('produces a well-formed uuid', () {
      final uuid = syncUuidForLocalId('acc-0123456789abcdef');
      expect(syncUuidPattern.hasMatch(uuid), isTrue);
    });

    test('is deterministic: the same local id always maps to one uuid', () {
      expect(
        syncUuidForLocalId('doc-abc'),
        syncUuidForLocalId('doc-abc'),
      );
    });

    test('different local ids map to different uuids', () {
      expect(
        syncUuidForLocalId('doc-abc'),
        isNot(syncUuidForLocalId('doc-abd')),
      );
    });

    test('marks version 5 and the RFC 4122 variant', () {
      final uuid = syncUuidForLocalId('acc-0123456789abcdef');
      final parts = uuid.split('-');
      expect(parts[2][0], '5');
      expect('89ab'.contains(parts[3][0]), isTrue);
    });
  });

  group('bankAccountSyncPayload', () {
    test('carries uuid, bank, full identifiers, last4 and Rial balance', () {
      final account = BankAccount(
        id: 'acc-0123456789abcdef',
        bankName: 'Tejarat',
        cardNumber: '6219 8610 3456 7890',
        accountNumber: '۰۰۰۰۰۱۲۳۴۵',
        iban: 'ir12 3456 7890 1234 5678 9012 34',
        balanceRial: 21775398,
        updatedAtMillis: 1765234567000,
      );
      final payload = bankAccountSyncPayload(account);
      expect(payload['id'], syncUuidForLocalId(account.id));
      expect(payload['bank_name'], 'Tejarat');
      expect(payload['account_number_last4'], '7890');
      // Full identifiers sync canonicalised (R-353): Latin
      // digits, no separators, Sheba upper-cased.
      expect(payload['card_number'], '6219861034567890');
      expect(payload['account_number'], '0000012345');
      expect(payload['sheba'], 'IR123456789012345678901234');
      expect(payload['identifiers_updated_at'], isNotNull);
      // Rial is sent as-is: 21,775,398 Rial keeps its remainder.
      expect(payload['balance_rial'], 21775398);
      // Exactly the keys the function allows — no more, no fewer.
      // holder_name rides along (old R-072); the server's
      // sync-ingest v5 accepts it.
      expect(
        payload.keys.toSet(),
        {
          'id',
          'bank_name',
          'account_number_last4',
          'balance_rial',
          'holder_name',
          'expiry',
          'low_balance_threshold_rial',
          'card_number',
          'account_number',
          'sheba',
          'identifiers_updated_at',
          'balance_updated_at',
          'details_updated_at',
          'account_clue',
          'sender',
          'ledger_account_id',
          'last_sms_at',
          'created_at',
        },
      );
      // No SMS applied yet: the balance clock is null and the
      // server applies the balance clocklessly (audit F-10).
      expect(payload['balance_updated_at'], isNull);
    });

    test('balance_updated_at carries the newest applied SMS date', () {
      final account = BankAccount(
        id: 'acc-0123456789abcdef',
        bankName: 'Tejarat',
        cardNumber: '',
        accountNumber: '',
        iban: '',
        balanceRial: 1000,
        lastSmsDateMillis: 1765234567000,
      );
      final payload = bankAccountSyncPayload(account);
      expect(
        payload['balance_updated_at'],
        DateTime.fromMillisecondsSinceEpoch(
          1765234567000,
          isUtc: true,
        ).toIso8601String(),
      );
    });

    test('a last-four tail never syncs as a full identifier', () {
      // A device that only knows the tail (pulled before R-353)
      // sends empty full-identifier fields, so it can never
      // overwrite the real number another device uploaded.
      final account = BankAccount(
        id: 'acc-0123456789abcdef',
        bankName: 'Blu',
        cardNumber: '',
        accountNumber: '7890',
        iban: 'IR1234',
        balanceRial: 0,
      );
      final payload = bankAccountSyncPayload(account);
      expect(payload['card_number'], '');
      expect(payload['account_number'], '');
      expect(payload['sheba'], '');
      expect(payload['account_number_last4'], '7890');
    });

    test('falls back to the account number last4 when there is no card', () {
      final account = BankAccount(
        id: 'acc-0123456789abcdef',
        bankName: 'Blu',
        cardNumber: '',
        accountNumber: '123456789',
        iban: '',
        balanceRial: 0,
      );
      expect(
        bankAccountSyncPayload(account)['account_number_last4'],
        '6789',
      );
    });

    test('last4 is null when no number has four digits', () {
      final account = BankAccount(
        id: 'acc-0123456789abcdef',
        bankName: 'Blu',
        cardNumber: '',
        accountNumber: '12',
        iban: '',
        balanceRial: 0,
      );
      expect(
        bankAccountSyncPayload(account)['account_number_last4'],
        isNull,
      );
    });

    test('rejects an empty bank name; negative balance syncs (F-13)', () {
      final noBank = BankAccount(
        id: 'acc-1',
        bankName: '  ',
        cardNumber: '',
        accountNumber: '',
        iban: '',
        balanceRial: 0,
      );
      expect(() => bankAccountSyncPayload(noBank), throwsArgumentError);
      final negative = BankAccount(
        id: 'acc-1',
        bankName: 'Tejarat',
        cardNumber: '',
        accountNumber: '',
        iban: '',
        balanceRial: -1,
      );
      expect(bankAccountSyncPayload(negative)['balance_rial'], -1);
    });
  });

  group('transactionSyncPayload', () {
    LedgerDocument doc({required int amount, int? balance}) {
      return LedgerDocument(
        id: 'doc-0123456789abcdef',
        accountId: 'acc-0123456789abcdef',
        kind: 'transaction',
        amountRial: amount,
        statedBalanceRial: balance,
        smsDateMillis: 1765234567000,
        description: 'Bank SMS',
        createdAtMillis: 1765234567000,
      );
    }

    test('positive amount is money in, negative is money out', () {
      final deposit = transactionSyncPayload(
        doc(amount: 5000000, balance: 21775398),
        smsHash: 'doc-0123456789abcdef',
      );
      expect(deposit['direction'], 'in');
      expect(deposit['amount_rial'], 5000000);
      final withdrawal = transactionSyncPayload(
        doc(amount: -3000000, balance: 18775398),
        smsHash: 'doc-0123456789abcdef',
      );
      expect(withdrawal['direction'], 'out');
      expect(withdrawal['amount_rial'], -3000000);
    });

    test('carries the uuids, sms hash and ISO timestamp', () {
      final payload = transactionSyncPayload(
        doc(amount: 5000000),
        smsHash: 'doc-0123456789abcdef',
      );
      expect(payload['id'], syncUuidForLocalId('doc-0123456789abcdef'));
      expect(
        payload['bank_account_id'],
        syncUuidForLocalId('acc-0123456789abcdef'),
      );
      expect(payload['sms_hash'], 'doc-0123456789abcdef');
      expect(payload['balance_rial'], isNull);
      expect(
        DateTime.tryParse(payload['occurred_at'] as String),
        isNotNull,
      );
      // Exactly the keys the function allows — no more, no fewer.
      expect(
        payload.keys.toSet(),
        {
          'id',
          'bank_account_id',
          'amount_rial',
          'balance_rial',
          'direction',
          'sms_hash',
          'occurred_at',
          'reason',
          'reason_kind',
          'reason_person_name',
          'related_transaction_id',
          'property_id',
          'deal_id',
          'due_id',
          'is_own_transfer',
          'rejected',
          'source',
          'description',
          'metadata_updated_at',
          'kind',
          'reason_person_id',
          'reason_requested',
        },
      );
    });

    test('rejects a zero transaction; opening syncs (F-17)', () {
      expect(
        () => transactionSyncPayload(
          doc(amount: 0),
          smsHash: 'doc-0123456789abcdef',
        ),
        throwsArgumentError,
      );
      final opening = LedgerDocument(
        id: 'doc-open-acc-1',
        accountId: 'acc-1',
        kind: 'opening',
        amountRial: 100,
        description: 'Opening balance',
        createdAtMillis: 1,
      );
      expect(
        transactionSyncPayload(opening, smsHash: opening.id)['kind'],
        'opening',
      );
    });
  });

  group('outbox entries', () {
    test('account entry: uuid entity id matching the payload id', () {
      final account = BankAccount(
        id: 'acc-0123456789abcdef',
        bankName: 'Tejarat',
        cardNumber: '6219861034567890',
        accountNumber: '',
        iban: '',
        balanceRial: 100,
      );
      final entry = bankAccountOutboxEntry(account);
      expect(entry.entity, 'bank_account');
      expect(syncUuidPattern.hasMatch(entry.entityId), isTrue);
      final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
      expect(payload['id'], entry.entityId);
    });

    test('transaction entry: uuid entity id matching the payload id', () {
      final doc = LedgerDocument(
        id: 'doc-0123456789abcdef',
        accountId: 'acc-0123456789abcdef',
        kind: 'transaction',
        amountRial: 5000000,
        smsDateMillis: 1765234567000,
        description: 'Bank SMS',
        createdAtMillis: 1765234567000,
      );
      final entry = transactionOutboxEntry(doc);
      expect(entry.entity, 'transaction');
      expect(syncUuidPattern.hasMatch(entry.entityId), isTrue);
      final payload = jsonDecode(entry.payloadJson) as Map<String, dynamic>;
      expect(payload['id'], entry.entityId);
      expect(payload['sms_hash'], doc.id);
    });
  });
}
