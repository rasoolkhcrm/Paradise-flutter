// Enqueue one applied bank SMS for sync (R-019, D-019).
//
// The ONE place that turns an applied SMS into outbox entries:
// the account (newest balance) and, when the SMS booked a
// transaction document, that document. Shared by the app-wide
// foreground listener, the bank accounts page and the
// background SMS engine, so every path that captures a
// transaction also queues it for upload — the background
// engine used to apply transactions without enqueueing them,
// so they only reached the server after the next foreground
// re-scan snapshot (audit Batch 1, item 11).
//
// Upsert keeps one entry per record, so a re-applied SMS never
// duplicates. Never throws: enqueueing must never break the
// apply that already landed — the snapshot after the next
// re-scan rebuilds anything missed here.
library;

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sync/sync_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';

/// Enqueues [account] and the transaction document [message]
/// booked (when one exists) into [outbox]. See the file header.
Future<void> enqueueSmsSync({
  required LedgerStore ledger,
  required SyncOutbox outbox,
  required BankAccount account,
  required SmsRecord message,
}) async {
  try {
    outbox.upsert(bankAccountOutboxEntry(account));
  } catch (_) {
    // A bad account payload is never queued; the transaction
    // below can still queue.
  }
  try {
    // Audit F-05: document identity is sender-free; the legacy
    // sender-based id is also checked so a document booked before
    // the upgrade (its id stays stable) is still found and queued.
    final docIds = {
      ledger.transactionDocId(
        message.dateMillis,
        message.body,
        bankName: account.bankName,
        clue: account.accountClue,
      ),
      ledger.legacyTransactionDocId(
        message.sender,
        message.dateMillis,
        message.body,
      ),
    };
    final docs = await ledger.loadDocuments();
    LedgerDocument? doc;
    for (final candidate in docs) {
      if (docIds.contains(candidate.id) && candidate.kind == 'transaction') {
        doc = candidate;
        break;
      }
    }
    // Same SMS booked under a sender form this device cannot
    // recompute: same account and SMS moment.
    if (doc == null) {
      for (final candidate in docs) {
        if (candidate.accountId == account.id &&
            candidate.kind == 'transaction' &&
            candidate.smsDateMillis == message.dateMillis) {
          doc = candidate;
          break;
        }
      }
    }
    if (doc != null) {
      outbox.upsert(transactionOutboxEntry(doc));
    }
    // Opening/adjustment documents for this SMS sync too
    // (audit F-17), so Windows history and ledger sum match.
    for (final candidate in docs) {
      if (candidate.accountId == account.id &&
          (candidate.kind == 'adjustment' || candidate.kind == 'opening') &&
          candidate.smsDateMillis == message.dateMillis) {
        try {
          outbox.upsert(transactionOutboxEntry(candidate));
        } catch (_) {}
      }
    }
  } catch (_) {
    // The account entry above is already queued; the snapshot
    // after the next re-scan picks up the transaction.
  }
}
