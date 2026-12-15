/// Confirm-first bank account discovery (R-246, D-046).
///
/// The owner tested v1.1.0 and reported that the app identified and
/// saved ALL his bank accounts by itself, which he did not want.
/// Accounts are no longer created automatically from SMS: the inbox
/// scan only DETECTS candidate accounts from message bodies, shows
/// them to the owner, and creates an account only when he confirms
/// it. Nothing in this file creates a ledger account on its own —
/// creation happens only in the confirm path (the discovery review
/// page), which calls [LedgerStore.createAccountFromSender] and then
/// applies the candidate's stored messages oldest first.
///
/// The detection rules are unchanged from automatic discovery
/// (R-029, D-016): the bank comes from the message BODY alone, the
/// sender is never a filter and never required, and OTP/advertising
/// messages are never transactions and never candidates.
///
/// Why candidates keep their messages: the inbox sweep advances the
/// durable checkpoint (R-123) even for messages that only became
/// candidates, so a later scan never re-delivers them. A candidate
/// therefore stores every message that belongs to it, so confirming
/// it later still books all of its transactions. A skipped candidate
/// keeps its messages too, so adding it later still works.
///
/// Existing accounts are untouched: a message that routes to an
/// account that already exists is applied exactly as before, and
/// the confirm path never touches another account.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/store_write_lock.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';

/// A bank account the inbox scan discovered but the owner has not
/// confirmed yet.
class DiscoveredAccount {
  DiscoveredAccount({
    required this.key,
    required this.bankName,
    required this.clue,
    required this.cardNumber,
    required this.accountNumber,
    required this.sender,
    required this.lastBalanceRial,
    required this.firstSmsDateMillis,
    required this.lastSmsDateMillis,
    required this.messageCount,
    required this.status,
    required this.messages,
  });

  /// Stable identity: bank + clue (bank alone when the message
  /// states no clue — the sender is never part of the identity,
  /// owner rule). Two messages for the same account always
  /// produce the same key.
  final String key;

  /// English bank name from the detector (e.g. 'Refah').
  final String bankName;

  /// Account clue from the message body (card or account digits),
  /// '' when the body states none.
  final String clue;

  /// 16-digit card number when the clue is a card, else ''.
  final String cardNumber;

  /// Account number when the clue is not a card, else ''.
  final String accountNumber;

  /// Sender of the newest message that fed this candidate; kept
  /// for the account creation call, never used as a filter.
  final String sender;

  /// Balance stated by the newest balance-stating message, null
  /// when no message stated one.
  final int? lastBalanceRial;

  /// Date of the oldest stored message.
  final int firstSmsDateMillis;

  /// Date of the newest stored message.
  final int lastSmsDateMillis;

  /// Stored messages for this candidate.
  final int messageCount;

  /// Pending until the owner adds it or skips it.
  final DiscoveryStatus status;

  /// Every message that belongs to this candidate, oldest first.
  /// Stored so confirming later still books all transactions.
  final List<SmsRecord> messages;

  factory DiscoveredAccount.fromJson(Map<String, dynamic> json) {
    final rawMessages = json['messages'];
    final messages = <SmsRecord>[];
    if (rawMessages is List) {
      for (final entry in rawMessages) {
        if (entry is Map<String, dynamic>) {
          messages.add(SmsRecord.fromJson(entry));
        } else if (entry is Map) {
          messages.add(SmsRecord.fromJson(Map<String, dynamic>.from(entry)));
        }
      }
    }
    // The key is recomputed from bank + clue, never trusted from
    // storage: candidates saved by older versions keyed clue-less
    // accounts by sender, and recomputing heals them into the
    // body-only identity instead of duplicating the candidate.
    return DiscoveredAccount(
      key: discoveryKey(
        bankName: json['bankName'] as String? ?? '',
        clue: json['clue'] as String? ?? '',
      ),
      bankName: json['bankName'] as String? ?? '',
      clue: json['clue'] as String? ?? '',
      cardNumber: json['cardNumber'] as String? ?? '',
      accountNumber: json['accountNumber'] as String? ?? '',
      sender: json['sender'] as String? ?? '',
      lastBalanceRial: (json['lastBalanceRial'] as num?)?.toInt(),
      firstSmsDateMillis: (json['firstSmsDateMillis'] as num?)?.toInt() ?? 0,
      lastSmsDateMillis: (json['lastSmsDateMillis'] as num?)?.toInt() ?? 0,
      messageCount: (json['messageCount'] as num?)?.toInt() ?? messages.length,
      status: DiscoveryStatus.values.firstWhere(
        (s) => s.name == (json['status'] as String? ?? ''),
        orElse: () => DiscoveryStatus.pending,
      ),
      messages: messages,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'key': key,
      'bankName': bankName,
      'clue': clue,
      'cardNumber': cardNumber,
      'accountNumber': accountNumber,
      'sender': sender,
      'lastBalanceRial': lastBalanceRial,
      'firstSmsDateMillis': firstSmsDateMillis,
      'lastSmsDateMillis': lastSmsDateMillis,
      'messageCount': messageCount,
      'status': status.name,
      'messages': messages.map((m) => m.toJson()).toList(),
    };
  }

  /// A copy with the status changed, everything else the same.
  DiscoveredAccount withStatus(DiscoveryStatus next) {
    return DiscoveredAccount(
      key: key,
      bankName: bankName,
      clue: clue,
      cardNumber: cardNumber,
      accountNumber: accountNumber,
      sender: sender,
      lastBalanceRial: lastBalanceRial,
      firstSmsDateMillis: firstSmsDateMillis,
      lastSmsDateMillis: lastSmsDateMillis,
      messageCount: messageCount,
      status: next,
      messages: messages,
    );
  }

  /// A copy with [message] merged in: the message is appended once
  /// (a re-scan of the same message never duplicates it), the
  /// balance follows the newest balance-stating message, and the
  /// date range and count follow the stored messages.
  DiscoveredAccount mergedWith(SmsRecord message) {
    final merged = List<SmsRecord>.from(messages);
    // Audit F-05: the same message under a different sender form
    // is the same message — identity is date + body, never sender.
    final duplicate = merged.any(
      (m) => m.dateMillis == message.dateMillis && m.body == message.body,
    );
    if (!duplicate) {
      merged.add(message);
    }
    merged.sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
    var balance = lastBalanceRial;
    for (final stored in merged.reversed) {
      final stated = parseBalance(stored.body);
      if (stated != null) {
        balance = stated;
        break;
      }
    }
    final newest = merged.isEmpty ? null : merged.last;
    // Learn any fuller number a later message states, so the
    // candidate converges on the real account identity.
    var learnedCard = cardNumber;
    var learnedAccount = accountNumber;
    for (final stored in merged) {
      for (final stated in extractAccountClues(stored.body)) {
        if (stated.length == 16 && learnedCard.isEmpty) {
          learnedCard = stated;
        } else if (stated.length != 16 && learnedAccount.isEmpty) {
          learnedAccount = stated;
        }
      }
    }
    return DiscoveredAccount(
      key: key,
      bankName: bankName,
      clue: clue,
      cardNumber: learnedCard,
      accountNumber: learnedAccount,
      // The newest message's sender is the one the confirm path
      // passes to account creation, matching the old auto-create
      // behaviour for that message.
      sender: newest?.sender ?? sender,
      lastBalanceRial: balance,
      firstSmsDateMillis:
          merged.isEmpty ? firstSmsDateMillis : merged.first.dateMillis,
      lastSmsDateMillis:
          merged.isEmpty ? lastSmsDateMillis : merged.last.dateMillis,
      messageCount: merged.length,
      status: status,
      messages: merged,
    );
  }
}

/// Pending until the owner decides; skipped stays remembered and
/// listed under "discovered, not added" until he adds it.
enum DiscoveryStatus { pending, skipped }

/// Stable candidate identity: bank + clue, or the bank alone when
/// the body states no clue. The sender is never part of the
/// identity (owner rule: bank and account come from the body
/// alone), so clue-less messages of one bank merge into a single
/// candidate whatever sender they arrived from.
String discoveryKey({
  required String bankName,
  String? clue,
}) {
  return '$bankName|${clue ?? ''}';
}

/// Builds the candidate for one message, or null when the message
/// is not a real bank transaction: an OTP/advertising message, a
/// message with no detectable bank, or one with neither an amount
/// nor a balance (a welcome message, for example). The bank comes
/// from the message BODY alone; the account clue comes from the
/// body too. Never invents a number: the clue is only what the
/// message really states.
DiscoveredAccount? candidateFromMessage(SmsRecord message) {
  if (isOtpOrAd(message.body)) {
    return null;
  }
  final bank = detectBank(message.sender, message.body);
  if (bank == null) {
    return null;
  }
  final transaction = parseTransaction(message.body);
  final balance = parseBalance(message.body);
  if (transaction == null && balance == null) {
    return null;
  }
  final clues = extractAccountClues(message.body);
  // Masked-only identity is held as a candidate with a '*dddd'
  // clue (audit F-18), never booked by guesswork.
  final clue =
      clues.isEmpty ? extractMaskedAccountClue(message.body) : clues.first;
  // Carry BOTH numbers when the message states both, so the
  // confirmed account routes future SMS in either form and a
  // second candidate in the other form is recognised as the
  // same real account (audit F-18).
  var cardNumber = '';
  var accountNumber = '';
  for (final stated in clues) {
    if (stated.length == 16 && cardNumber.isEmpty) {
      cardNumber = stated;
    } else if (stated.length != 16 && accountNumber.isEmpty) {
      accountNumber = stated;
    }
  }
  return DiscoveredAccount(
    key: discoveryKey(
      bankName: bank.englishName,
      clue: clue,
    ),
    bankName: bank.englishName,
    clue: clue ?? '',
    cardNumber: cardNumber,
    accountNumber: accountNumber,
    sender: message.sender,
    lastBalanceRial: balance,
    firstSmsDateMillis: message.dateMillis,
    lastSmsDateMillis: message.dateMillis,
    messageCount: 1,
    status: DiscoveryStatus.pending,
    messages: [message],
  );
}

/// Durable store for discovered candidates: one JSON string in
/// SharedPreferences, so candidates survive the app being killed.
/// A store that cannot be read reads as empty; a failed save is
/// dropped silently, so the next scan re-detects the candidate.
class AccountDiscoveryStore {
  AccountDiscoveryStore({SharedPreferences? prefs}) : _prefs = prefs;

  final SharedPreferences? _prefs;

  SharedPreferences? _cached;

  static const String storeKey = 'discovered_bank_accounts';

  Future<SharedPreferences> _store() async {
    return _cached ??= _prefs ?? await SharedPreferences.getInstance();
  }

  Future<List<DiscoveredAccount>> load() async {
    final store = await _store();
    // Cross-isolate freshness (audit F-15).
    await JsonStore.reloadCoalesced(store);
    final raw = store.getString(storeKey);
    if (raw == null) {
      return [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return [];
      }
      final candidates = <DiscoveredAccount>[];
      for (final entry in decoded) {
        try {
          if (entry is Map<String, dynamic>) {
            final candidate = DiscoveredAccount.fromJson(entry);
            if (candidate.key.isNotEmpty) {
              candidates.add(candidate);
            }
          } else if (entry is Map) {
            final candidate = DiscoveredAccount.fromJson(
              Map<String, dynamic>.from(entry),
            );
            if (candidate.key.isNotEmpty) {
              candidates.add(candidate);
            }
          }
        } catch (_) {
          // One malformed candidate never blocks the rest.
          continue;
        }
      }
      return candidates;
    } catch (_) {
      return [];
    }
  }

  Future<bool> save(
    List<DiscoveredAccount> candidates, {
    Set<String> removedKeys = const {},
    bool mergeConcurrent = false,
  }) async {
    final store = await _store();
    var toSave = candidates;
    if (mergeConcurrent) {
      // Preserve candidates the other isolate stored during
      // this pass (audit F-15); explicitly removed keys stay
      // removed.
      final fresh = await load();
      final incomingKeys = candidates.map((c) => c.key).toSet();
      toSave = [
        ...candidates.where((c) => !removedKeys.contains(c.key)),
        ...fresh.where(
          (c) => !incomingKeys.contains(c.key) && !removedKeys.contains(c.key),
        ),
      ];
    }
    try {
      return await store.setString(
        storeKey,
        jsonEncode(toSave.map((c) => c.toJson()).toList()),
      );
    } catch (_) {
      return false;
    }
  }

  /// Inserts or merges one candidate by key. Returns the stored
  /// candidate. Merging keeps the stored status, except an
  /// explicit skip wins: a re-detected message must never un-skip
  /// a skipped candidate, but the review page marks a skip by
  /// upserting the same candidate with [DiscoveryStatus.skipped],
  /// and that decision must stick.
  Future<DiscoveredAccount> upsert(DiscoveredAccount candidate) {
    return StoreWriteLock.run(() => _upsertLocked(candidate));
  }

  Future<DiscoveredAccount> _upsertLocked(DiscoveredAccount candidate) async {
    final stored = await load();
    final index = stored.indexWhere((c) => c.key == candidate.key);
    if (index < 0) {
      stored.add(candidate);
    } else {
      // Merge the incoming messages into the stored candidate so a
      // re-detected candidate never loses the messages it already
      // held, and a skipped candidate keeps its status.
      var merged = stored[index];
      for (final message in candidate.messages) {
        merged = merged.mergedWith(message);
      }
      if (candidate.status == DiscoveryStatus.skipped) {
        merged = merged.withStatus(DiscoveryStatus.skipped);
      }
      stored[index] = merged;
      await save(stored, mergeConcurrent: true);
      return merged;
    }
    await save(stored, mergeConcurrent: true);
    return candidate;
  }

  /// Removes one candidate by key (after it was confirmed).
  Future<void> remove(String key) {
    return StoreWriteLock.run(() => _removeLocked(key));
  }

  Future<void> _removeLocked(String key) async {
    final stored = await load();
    stored.removeWhere((c) => c.key == key);
    await save(stored, removedKeys: {key}, mergeConcurrent: true);
  }

  /// Drops candidates whose bank + clue now matches an existing
  /// account (created on another device and synced in, for
  /// example): their messages route to that account now, so the
  /// candidate must never be offered again.
  Future<void> removeForAccounts(List<BankAccount> accounts) {
    return StoreWriteLock.run(() => _removeForAccountsLocked(accounts));
  }

  Future<void> _removeForAccountsLocked(List<BankAccount> accounts) async {
    final stored = await load();
    final before = stored.length;
    stored.removeWhere((candidate) {
      // A candidate whose messages have not been booked yet is
      // NEVER silently dropped (audit F-18): when it names an
      // existing account through any stored number (card vs
      // account form), it stays listed and confirming it books
      // its messages onto that account instead of creating a
      // duplicate. Only a candidate with no stored messages
      // left to book is cleaned up here.
      if (candidate.messages.isNotEmpty) return false;
      for (final account in accounts) {
        if (account.bankName != candidate.bankName) continue;
        if (LedgerStore.accountMatchesClue(account, candidate.clue) ||
            (candidate.cardNumber.isNotEmpty &&
                LedgerStore.accountMatchesClue(
                    account, candidate.cardNumber)) ||
            (candidate.accountNumber.isNotEmpty &&
                LedgerStore.accountMatchesClue(
                    account, candidate.accountNumber))) {
          return true;
        }
      }
      return false;
    });
    if (stored.length != before) {
      await save(stored, mergeConcurrent: true);
    }
  }
}

/// What happened to one SMS in the shared apply path.
enum SmsApplyOutcome {
  /// The message belonged to an existing account and was applied.
  applied,

  /// The message belonged to no known account: it was recorded as
  /// (or merged into) a discovered candidate. No account was
  /// created and no transaction was booked.
  discovered,

  /// The message changed nothing: OTP/ad, no bank, no amount or
  /// balance, or a message for a known account with neither.
  ignored,
}

/// The result of one shared SMS application.
class SmsApplyResult {
  const SmsApplyResult({
    required this.outcome,
    this.account,
    this.balanceChanged = false,
  });

  final SmsApplyOutcome outcome;

  /// The account the message applied to, when [outcome] is applied.
  final BankAccount? account;

  /// Whether the apply moved the account balance.
  final bool balanceChanged;
}

/// Applies one SMS through the shared confirm-first path, used by
/// both the in-app re-scan and the background engine so both behave
/// the same (R-246):
///
/// - OTP/advertising messages are ignored.
/// - A message that routes to an existing account is applied
///   through the ledger exactly as before (including the balance
///   reconciliation and the pending-reason rules in applyBankSms).
/// - A message for an unknown account is recorded as a discovered
///   candidate instead of creating the account. No account is
///   created and no transaction is booked until the owner confirms
///   that candidate on the discovery review page.
///
/// Never throws for a single bad message: callers treat a throw as
/// "ignored" and continue with the rest of the inbox.
Future<SmsApplyResult> applyOrDiscover({
  required LedgerStore ledger,
  required AccountDiscoveryStore discovery,
  required SmsRecord message,
}) {
  // One serialised pass (StoreWriteLock): the foreground
  // listener, the bank-page re-scan and a sync pull can all be
  // in flight together, and the same SMS must never be applied
  // twice or clobber a concurrent write. The ledger's processed
  // hash / deterministic document id dedupe a re-delivered
  // message; the lock makes that check-and-apply atomic in
  // this isolate (audit Batch 1, items 3 and 4).
  return StoreWriteLock.run(
    () => _applyOrDiscoverLocked(
      ledger: ledger,
      discovery: discovery,
      message: message,
    ),
  );
}

Future<SmsApplyResult> _applyOrDiscoverLocked({
  required LedgerStore ledger,
  required AccountDiscoveryStore discovery,
  required SmsRecord message,
}) async {
  if (isOtpOrAd(message.body)) {
    return const SmsApplyResult(outcome: SmsApplyOutcome.ignored);
  }
  final account = await ledger.findAccountForSms(
    sender: message.sender,
    body: message.body,
  );
  if (account != null) {
    final transaction = parseTransaction(message.body);
    final balance = parseBalance(message.body);
    if (transaction == null && balance == null) {
      return const SmsApplyResult(outcome: SmsApplyOutcome.ignored);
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
    return SmsApplyResult(
      outcome: SmsApplyOutcome.applied,
      account: updated,
      balanceChanged: updated.balanceRial != before,
    );
  }
  final candidate = candidateFromMessage(message);
  if (candidate == null) {
    return const SmsApplyResult(outcome: SmsApplyOutcome.ignored);
  }
  // A storage failure (a missing plugin in the background engine,
  // a corrupt store) THROWS (audit F-03): the sweep's
  // checkpoint-after-apply then holds the checkpoint, so the
  // next scan re-delivers this message and re-detects the
  // candidate instead of the checkpoint skipping past a
  // candidate that was never stored. Callers already isolate
  // per-message failures so one bad message cannot abort a batch.
  await discovery.upsert(candidate);
  return const SmsApplyResult(outcome: SmsApplyOutcome.discovered);
}

/// Confirms one discovered candidate (R-246): creates the
/// account and applies its stored messages, oldest first, then
/// removes the candidate. The ONE confirm path — the discovery
/// review page and the Assets page's inline candidate section
/// both call this, so confirming behaves identically wherever
/// the owner taps it. Nothing here runs without that tap.
///
/// The account is created from the OLDEST stored message's
/// balance: the ledger skips any message older than the newest
/// already-applied SMS, so creating from the newest message
/// would silently drop every older transaction. Applied oldest
/// first, each message's stated balance corrects the running
/// balance through the ledger's bank-wins rule, and the newest
/// message's stated balance is the final one. Historical
/// messages (dated before the install moment, R-248) still book
/// their transactions — they only skip the reason banner, which
/// the ledger itself enforces.
Future<BankAccount> confirmDiscoveredAccount({
  required LedgerStore ledger,
  required AccountDiscoveryStore discovery,
  required DiscoveredAccount candidate,
}) {
  return StoreWriteLock.run(
    () => _confirmDiscoveredAccountLocked(
      ledger: ledger,
      discovery: discovery,
      candidate: candidate,
    ),
  );
}

Future<BankAccount> _confirmDiscoveredAccountLocked({
  required LedgerStore ledger,
  required AccountDiscoveryStore discovery,
  required DiscoveredAccount candidate,
}) async {
  final messages = List.of(candidate.messages)
    ..sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
  // Opening balance: the balance stated by the oldest
  // balance-stating message, else 0 — the apply pass then
  // corrects it from each later message.
  var openingBalance = 0;
  for (final message in messages) {
    final balance = parseBalance(message.body);
    if (balance != null) {
      openingBalance = balance;
      break;
    }
  }
  // Duplicate guard (audit F-18): if this candidate names an
  // existing account through any number form, book onto that
  // account; createAccountFromSender applies the same guard,
  // this pre-check also covers a masked clue and a candidate
  // whose clue form differs from the stored clue.
  BankAccount? existing;
  for (final number in [
    candidate.clue,
    candidate.cardNumber,
    candidate.accountNumber,
  ]) {
    if (number.isEmpty) continue;
    existing =
        await ledger.findAccountByBankAndClue(candidate.bankName, number);
    if (existing != null) break;
  }
  if (existing != null &&
      ((candidate.cardNumber.isNotEmpty && existing.cardNumber.isEmpty) ||
          (candidate.accountNumber.isNotEmpty &&
              existing.accountNumber.isEmpty))) {
    existing = existing.copyWith(
      cardNumber: existing.cardNumber.isEmpty
          ? candidate.cardNumber
          : existing.cardNumber,
      accountNumber: existing.accountNumber.isEmpty
          ? candidate.accountNumber
          : existing.accountNumber,
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    await ledger.updateAccount(existing);
  }
  final account = existing ??
      await ledger.createAccountFromSender(
        sender: candidate.sender,
        bankName: candidate.bankName,
        clue: candidate.clue.isEmpty ? null : candidate.clue,
        cardNumber: candidate.cardNumber.isEmpty ? null : candidate.cardNumber,
        accountNumber:
            candidate.accountNumber.isEmpty ? null : candidate.accountNumber,
        openingBalance: openingBalance,
        smsDateMillis: messages.isEmpty
            ? candidate.lastSmsDateMillis
            : messages.first.dateMillis,
      );
  for (final message in messages) {
    try {
      final transaction = parseTransaction(message.body);
      final balance = parseBalance(message.body);
      await ledger.applyBankSms(
        account: account,
        sender: message.sender,
        body: message.body,
        smsDateMillis: message.dateMillis,
        parsedAmount: transaction?.amount,
        statedBalance: balance,
      );
    } catch (_) {
      // One message that cannot be applied must not abort the
      // rest of this candidate's history.
      continue;
    }
  }
  // Records a sender whose messages detected a bank, so the
  // monitored-senders list reflects what the app discovered.
  // Best-effort: a failed write only loses the cache entry.
  if (candidate.sender.isNotEmpty) {
    try {
      final monitored = await ledger.loadMonitoredSenders();
      if (!monitored.contains(candidate.sender)) {
        await ledger.saveMonitoredSenders([...monitored, candidate.sender]);
      }
    } catch (_) {
      // The cache write failed; discovery already happened.
    }
  }
  await discovery.remove(candidate.key);
  return account;
}
