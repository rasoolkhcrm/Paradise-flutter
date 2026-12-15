// Sync payloads — turns local ledger rows into the exact JSON the
// sync-ingest Edge Function accepts (R-019, D-012, D-019).
//
// The function validates every entry strictly before writing
// anything, so these builders must produce exactly its shape:
// - entity 'bank_account': payload {id, bank_name,
//   account_number_last4, balance_rial, holder_name, expiry,
//   low_balance_threshold_rial, card_number, account_number,
//   sheba, identifiers_updated_at}; entity_id is a uuid. The
//   full identifiers sync since R-353 (owner decision: complete
//   parity, unmasked in the app); last4 stays for older clients.
// - entity 'transaction': payload {id, bank_account_id, amount_rial,
//   balance_rial, direction, sms_hash, occurred_at}; entity_id is a
//   uuid; amount_rial is non-zero; direction is 'in'/'out'.
// Any extra or missing key rejects the whole request with 400.
//
// Local ids are NOT uuids (the ledger uses deterministic ids like
// 'acc-<sha256>' and 'doc-<sha256>'), so [syncUuidForLocalId] maps
// each local id to one stable uuid: the same local row always maps to
// the same uuid, so a re-sent account upserts instead of duplicating
// and a re-sent transaction is skipped by its sms_hash.
//
// Amounts are signed Rial, exactly as stored locally: positive is
// money in, negative is money out (see ParsedTransaction). The signed
// amount is sent as-is; the direction is derived from its sign.
// Display converts Rial to Toman elsewhere; nothing here divides.
//
// This file is pure Dart (no Flutter imports) so it can be
// unit-tested with `dart test`.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/bank_identifiers.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/sync/sync_outbox.dart';

/// The uuid format the Edge Function requires (copied from
/// supabase/functions/sync-ingest/index.ts, UUID_RE).
final RegExp syncUuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

/// Maps a local ledger id to one stable uuid, deterministically.
///
/// The uuid is the first 16 bytes of the SHA-256 of the local id,
/// with the version nibble set to 5 and the variant bits set, so the
/// result is a well-formed uuid. The same local id always maps to the
/// same uuid on every device and every launch, which is what makes
/// re-sends idempotent: the server upserts the account by id and
/// skips the transaction by sms_hash. A random uuid per enqueue would
/// create a new server row on every retry instead.
///
/// An id that is ALREADY a uuid is returned unchanged (D-029): a row
/// pulled from the server keeps the server uuid as its local id, so
/// re-enqueueing it after a local edit maps back to the same server
/// row instead of creating a duplicate.
String syncUuidForLocalId(String localId) {
  if (syncUuidPattern.hasMatch(localId)) {
    return localId;
  }
  final digest = sha256.convert(utf8.encode(localId)).bytes;
  final bytes = Uint8List.fromList(digest.sublist(0, 16));
  // Version 5 (name-based, SHA-1 family — here SHA-256 truncated,
  // the version nibble only marks the derivation scheme).
  bytes[6] = (bytes[6] & 0x0f) | 0x50;
  // Variant 10xx (RFC 4122).
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20, 32)}';
}

/// The last four digits of a card or account number, or null when
/// there are no four digits to show. The Edge Function accepts only
/// null or exactly four digits for account_number_last4.
String? last4Digits(String cardNumber, String accountNumber) {
  final digits = normalizeBankIdentifier(
    cardNumber.isNotEmpty ? cardNumber : accountNumber,
  ).replaceAll(RegExp(r'\D'), '');
  if (digits.length < 4) {
    return null;
  }
  return digits.substring(digits.length - 4);
}

/// The sync-ingest payload for one bank account. The balance is the
/// ledger sum in Rial; it is sent as-is and never converted to Toman.
///
/// Throws [ArgumentError] only when the account cannot be a
/// valid server row at all (empty bank name). A negative
/// balance is legitimate (overdraft / fees ahead of a deposit)
/// and syncs as-is (audit F-13): throwing it away here used to
/// skip the account — including its full-number backfill —
/// forever while the watermark advanced past it.
Map<String, dynamic> bankAccountSyncPayload(BankAccount account) {
  if (account.bankName.trim().isEmpty) {
    throw ArgumentError('Bank account has no bank name: ${account.id}');
  }
  return {
    'id': syncUuidForLocalId(account.id),
    'bank_name': account.bankName,
    'account_number_last4': last4Digits(
      account.cardNumber,
      account.accountNumber,
    ),
    'balance_rial': account.balanceRial,
    'holder_name': account.holderName,
    // Visible on the card/account screens, so they sync too
    // (R-352 parity).
    'expiry': account.expiry,
    'low_balance_threshold_rial': account.lowBalanceThresholdRial,
    // Full identifiers sync (R-353): the owner superseded the
    // last-4-only rule so Windows shows exactly what the phone
    // shows. Only a value more complete than a last-four tail
    // is sent as a full identifier (see bank_identifiers.dart);
    // identifiers_updated_at is the details-edit clock the
    // server merge compares, so an older or less-informed
    // client can never clobber a known full number.
    'card_number': syncableCardNumber(account.cardNumber),
    'account_number': syncableAccountNumber(account.accountNumber),
    'sheba': syncableSheba(account.iban),
    'identifiers_updated_at': account.updatedAtMillis > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            account.updatedAtMillis,
            isUtc: true,
          ).toIso8601String()
        : null,
    // Balance-as-of clock (audit F-10): the newest SMS date
    // applied to this account, which is what the cached
    // balance reflects for SMS-driven movement. The server
    // keeps a strictly older balance out when both sides carry
    // this clock; a manual entry does not move it, so its
    // balance upload carries an equal clock and still applies.
    // Null when no SMS has been applied yet (the balance then
    // applies clocklessly, exactly as before).
    'balance_updated_at': account.balanceClockMillis > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            account.balanceClockMillis,
            isUtc: true,
          ).toIso8601String()
        : null,
    // Details-edit clock + routing identity (audit F-17/F-18):
    // details_updated_at is what lets a DELIBERATE clear
    // (holder/expiry/threshold/identifier emptied in the edit
    // sheet) propagate — the server only honours an empty
    // value when this clock is present and winning, so a
    // v1.9.12 wipe-shaped upload (no such clock) still cannot
    // clear stored values. account_clue/sender/
    // ledger_account_id/last_sms_at sync so a reinstalled or
    // second device routes SMS exactly like this one (parity);
    // sender is stored for parity only and is never used to
    // detect the bank or route (owner text-only rule).
    'details_updated_at': account.updatedAtMillis > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            account.updatedAtMillis,
            isUtc: true,
          ).toIso8601String()
        : null,
    'account_clue': account.accountClue,
    'sender': account.sender,
    'ledger_account_id': account.ledgerAccountId,
    'last_sms_at':
        account.lastSmsDateMillis != null && account.lastSmsDateMillis! > 0
            ? DateTime.fromMillisecondsSinceEpoch(
                account.lastSmsDateMillis!,
                isUtc: true,
              ).toIso8601String()
            : null,
    'created_at': account.createdAtMillis > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            account.createdAtMillis,
            isUtc: true,
          ).toIso8601String()
        : null,
  };
}

/// The sync-ingest payload for one ledger document:
/// transactions, opening balances and bank-wins adjustments
/// all sync (audit F-17). Opening/adjustment documents are
/// part of the visible history and of the ledger sum: without
/// them Windows history was incomplete and any balance
/// recompute from documents there collapsed the opening
/// balance. They carry their kind so the other device books
/// them as opening/adjustment, never as income/spending, and
/// their deterministic document ids dedupe on sms_hash, so
/// re-sends never double-count.
///
/// [smsHash] is the dedup key the server uses: the document id
/// itself (`doc-<sha256 of sender|date|body>`), unique per SMS and
/// stable across retries, so a re-sent SMS is skipped, never
/// duplicated. The amount is signed Rial (positive in, negative out)
/// and the direction follows its sign.
///
/// Throws [ArgumentError] when the document cannot be a valid
/// server row (unknown kind, or a zero-amount transaction). A
/// zero opening/adjustment is legitimate (an account opened
/// at zero, a reconcile that moved nothing) and syncs as-is
/// (audit F-13).
Map<String, dynamic> transactionSyncPayload(
  LedgerDocument doc, {
  required String smsHash,
}) {
  if (!const {'transaction', 'opening', 'adjustment'}.contains(doc.kind)) {
    throw ArgumentError(
      'Document kind does not sync, got kind ${doc.kind}: ${doc.id}',
    );
  }
  if (doc.kind == 'transaction' && doc.amountRial == 0) {
    throw ArgumentError('Transaction amount is zero: ${doc.id}');
  }
  final occurredMillis = doc.smsDateMillis ?? doc.createdAtMillis;
  return {
    'id': syncUuidForLocalId(doc.id),
    'bank_account_id': syncUuidForLocalId(doc.accountId),
    'amount_rial': doc.amountRial,
    'balance_rial': doc.statedBalanceRial,
    'direction': doc.amountRial >= 0 ? 'in' : 'out',
    'kind': doc.kind,
    'sms_hash': smsHash,
    'occurred_at': DateTime.fromMillisecondsSinceEpoch(
      occurredMillis,
      isUtc: true,
    ).toIso8601String(),
    // Reason metadata (R-351/R-352): everything the owner sees
    // on the phone must be visible on Windows. Link ids are
    // mapped to the linked entity's server uuid ('' when
    // unlinked); the related transaction keeps its document id,
    // which is identical on every device. metadata_updated_at
    // is the last-write-wins clock sync-ingest compares before
    // updating an existing row's metadata.
    'reason': doc.reason,
    'reason_kind': doc.reasonKind,
    'reason_person_name': doc.reasonPersonName,
    'reason_person_id': doc.reasonPersonId,
    'reason_requested': doc.reasonRequested,
    'related_transaction_id': doc.relatedTransactionId,
    'property_id':
        doc.propertyId.isEmpty ? '' : syncUuidForLocalId(doc.propertyId),
    'deal_id': doc.dealId.isEmpty ? '' : syncUuidForLocalId(doc.dealId),
    'due_id': doc.dueId.isEmpty ? '' : syncUuidForLocalId(doc.dueId),
    'is_own_transfer': doc.isOwnTransfer,
    'rejected': doc.rejected,
    'source': doc.source,
    'description': doc.description,
    'metadata_updated_at': DateTime.fromMillisecondsSinceEpoch(
      doc.updatedAtMillis,
      isUtc: true,
    ).toIso8601String(),
  };
}

/// Builds the outbox entry that uploads one bank account. The entry
/// id is queue-local and deterministic ('sync-acc-`<local id>`'), so
/// re-enqueueing the same account replaces its payload instead of
/// queueing a second entry (see [SyncOutbox.upsert]). The entity_id
/// is the stable uuid the Edge Function requires.
OutboxEntry bankAccountOutboxEntry(BankAccount account) {
  final entityId = syncUuidForLocalId(account.id);
  return OutboxEntry(
    id: 'sync-acc-${account.id}',
    entity: 'bank_account',
    entityId: entityId,
    payloadJson: jsonEncode(bankAccountSyncPayload(account)),
    createdAtMillis: DateTime.now().millisecondsSinceEpoch,
  );
}

/// Builds the outbox entry that uploads one transaction document.
/// The sms_hash is the document id: it is unique per SMS and stable
/// across retries, so the server skips a re-sent SMS.
OutboxEntry transactionOutboxEntry(LedgerDocument doc) {
  final entityId = syncUuidForLocalId(doc.id);
  return OutboxEntry(
    id: 'sync-tx-${doc.id}',
    entity: 'transaction',
    entityId: entityId,
    payloadJson: jsonEncode(
      transactionSyncPayload(doc, smsHash: doc.id),
    ),
    createdAtMillis: DateTime.now().millisecondsSinceEpoch,
  );
}
