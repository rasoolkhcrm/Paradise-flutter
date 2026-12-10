// Background SMS application (old R-020, D-021).
//
// Entry point for the background Flutter engine the Android
// foreground service starts when a bank SMS arrives while the app
// process is dead. The engine runs `smsBackgroundMain` (see
// lib/main.dart), which calls [backgroundSmsMain] here: it reads
// the inbox through the native SMS channel and applies every
// message to the ledger, exactly like the in-app re-scan — so a
// message is never lost and never applied twice (the ledger
// dedupes by SMS hash). The foreground service destroys the
// engine when the work is done (see ParadiseForegroundService).
library;

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sms/sms_sweep.dart';

/// Applies the whole inbox to the ledger from a background engine.
/// Returns the number of messages that changed an account. Never
/// throws: a background entry point must not crash the engine.
Future<int> backgroundSmsMain({SmsService? smsService}) async {
  try {
    final sms = smsService ?? SmsService();
    if (!sms.supportsSms) {
      return 0;
    }
    if (!await sms.isPermissionGranted) {
      return 0;
    }
    // Checkpoint-driven sweep (R-123): pages the inbox until the
    // last scan's checkpoint instead of stopping after the newest
    // 500, so no message is missed; only fresh messages are
    // returned and applied.
    final sweep = SmsSweep(
      readPage: ({required int limit, int? beforeDateMillis}) =>
          sms.readInbox(limit: limit, beforeDateMillis: beforeDateMillis),
      store: SharedPreferencesSmsCheckpointStore(),
    );
    final inbox = await sweep.run();
    final changed = await applyInboxToLedger(inbox);
    if (changed > 0) {
      // New transactions landed while the app was closed (R-244):
      // the persistent notification must show the new count even
      // though no screen is open. The engine never initialises
      // Supabase, so the status honestly reads offline here.
      // Best-effort: the refresher never throws.
      await ServiceNotificationRefresher().refresh();
    }
    return changed;
  } catch (_) {
    return 0;
  }
}

/// Applies already-read inbox messages to the ledger (old R-029,
/// D-016): oldest first, body-only bank detection, OTP/ad ignored,
/// accounts created automatically from the first real bank SMS.
/// The same rules as the in-app re-scan in BankAccountsPage, so
/// both paths behave the same. Returns how many messages changed
/// an account.
Future<int> applyInboxToLedger(List<SmsRecord> inbox) async {
  final ledger = LedgerStore(backend: JsonStore());
  var changed = 0;
  final sorted = List<SmsRecord>.from(inbox)
    ..sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
  for (final message in sorted) {
    try {
      if (await applySmsToLedger(ledger, message)) {
        changed++;
      }
    } catch (_) {
      continue;
    }
  }
  return changed;
}

/// Applies one SMS to its account through the ledger. Returns true
/// when the account balance may have changed. OTP and advertising
/// messages are ignored; a message for an unknown account creates
/// the account from the message body alone (automatic discovery,
/// old R-029, D-016); a message that is neither a transaction nor
/// a balance statement changes nothing.
Future<bool> applySmsToLedger(
  LedgerStore ledger,
  SmsRecord message,
) async {
  if (isOtpOrAd(message.body)) {
    return false;
  }
  var account = await ledger.findAccountForSms(
    sender: message.sender,
    body: message.body,
  );
  if (account == null) {
    account = await _maybeCreateAccount(ledger, message);
  }
  if (account == null) {
    return false;
  }
  final transaction = parseTransaction(message.body);
  final balance = parseBalance(message.body);
  if (transaction == null && balance == null) {
    return false;
  }
  final before = account.balanceRial;
  final updated = await ledger.applyBankSms(
    account: account,
    sender: message.sender,
    body: message.body,
    smsDateMillis: message.dateMillis,
    parsedAmount: transaction?.amount,
    statedBalance: balance,
  );
  return updated.balanceRial != before;
}

Future<BankAccount?> _maybeCreateAccount(
  LedgerStore ledger,
  SmsRecord message,
) async {
  final bank = detectBank(message.sender, message.body);
  if (bank == null) {
    return null;
  }
  final transaction = parseTransaction(message.body);
  final balance = parseBalance(message.body);
  if (transaction == null && balance == null) {
    return null;
  }
  final clue = extractAccountClue(message.body);
  final isCard = clue != null && clue.length == 16;
  return ledger.createAccountFromSender(
    sender: message.sender,
    bankName: bank.englishName,
    clue: clue,
    cardNumber: isCard ? clue : null,
    accountNumber: isCard ? null : clue,
    openingBalance: balance ?? 0,
    smsDateMillis: message.dateMillis,
  );
}
