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
    final docId = ledger.transactionDocId(
      message.sender,
      message.dateMillis,
      message.body,
    );
    final docs = await ledger.loadDocuments();
    LedgerDocument? doc;
    for (final candidate in docs) {
      if (candidate.id == docId && candidate.kind == 'transaction') {
        doc = candidate;
        break;
      }
    }
    if (doc != null) {
      outbox.upsert(transactionOutboxEntry(doc));
    }
  } catch (_) {
    // The account entry above is already queued; the snapshot
    // after the next re-scan picks up the transaction.
  }
}
