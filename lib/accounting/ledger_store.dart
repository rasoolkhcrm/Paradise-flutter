/// Ledger storage: one document per transaction, adjustment or opening
/// balance, per bank account.
///
/// SOURCE: Locket SMS Engine v0.15.0, `dart/accounting/ledger_store.dart`
/// (2026-12-09). Logic below is preserved verbatim from Locket EXCEPT
/// for the changes listed under PARADISE CHANGES.
///
/// KEPT VERBATIM: `applyBankSms` (OTP/ad skip, duplicate-hash guard,
/// stale-message guard, R-126 due-match with the 24h window, R-116
/// suspicious-balance hold, bank-wins adjustment, documents-saved-
/// before-processed-mark ordering, R-088 pending-reason enqueue),
/// `reconcileBalanceToStated` (R-144 re-scan correction, deterministic
/// adjustment id replacing a stale adjustment instead of doubling it),
/// `acceptPendingBalanceCheck` / `ignorePendingBalanceCheck`,
/// `addManualTransaction` (R-089), `setDocumentReason` (R-088, R-118
/// own-transfer flag), `createAccountFromSender` (R-036/R-037, opening
/// backfill), deterministic ids, the serialised apply queue, and the
/// `LedgerDocument` / `PendingBalanceCheck` shapes.
///
/// PARADISE CHANGES (binding, see the Rial note in
/// `lib/sms/sms_parser.dart`):
/// - Money is stored as integer RIAL everywhere (1 Toman = 10 Rial).
///   Locket stored Toman. Renamed: `amountToman` -> `amountRial`,
///   `statedBalanceToman` -> `statedBalanceRial`,
///   `previousBalanceToman` -> `previousBalanceRial`,
///   `suspiciousBalanceMaxToman` -> `suspiciousBalanceMaxRial`,
///   `suspiciousBalancePreviousMinToman` ->
///   `suspiciousBalancePreviousMinRial`. Thresholds in Rial:
///   suspicious-balance max 1,000 Toman -> 10,000 Rial;
///   previous-balance minimum 1,000,000 Toman -> 10,000,000 Rial.
///   There is NO division anywhere in this file: a Rial value that is
///   not a whole number of Tomans keeps its exact remainder. The one
///   `~/ 100` in [LedgerStore.isSuspiciousBalance] is a 1% ratio
///   comparison on a Rial balance, not a unit conversion — Locket's
///   own comment there says the same.
/// - `toJson` writes Rial keys only. `fromJson` still accepts the
///   legacy Locket `*Toman` keys and multiplies them by 10 — a
///   one-time migration for documents written by Locket, clearly
///   marked below.
/// - Storage abstraction: Locket's `core/storage/local_store.dart`
///   (`LedgerBackend`, `JsonStore`, `CorruptStoreException`) is not in
///   the source bundle, so the abstraction is defined in
///   `storage.dart` from how this file uses it. The backend is now a
///   REQUIRED constructor parameter: Locket defaulted to `JsonStore()`,
///   but that default would pull the SharedPreferences plugin into
///   this file and break pure-Dart testability. Production passes the
///   SharedPreferences-backed `JsonStore` from
///   `shared_preferences_store.dart`; tests pass a
///   `MemoryLedgerBackend`.
/// - The ledger itself is pure Dart: no flutter/material imports, so
///   it stays unit-testable with the Dart SDK alone.
/// - No money DISPLAY code lives here: display in Toman (truncating
///   toward zero) lives in `lib/ui/paradise_format.dart`. This file is
///   storage only.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'package:paradise/sms/bank_detector.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/bank_identifiers.dart';
import 'package:paradise/accounting/storage.dart';
import 'package:paradise/accounting/store_write_lock.dart';

/// One ledger document for a bank account. The balance shown on a card
/// is always the sum of its account's documents (R-032, R-039); there
/// is no other source of history and no way to set a balance directly.
class LedgerDocument {
  LedgerDocument({
    required this.id,
    required this.accountId,
    required this.kind,
    required this.amountRial,
    this.statedBalanceRial,
    this.smsDateMillis,
    required this.description,
    required this.createdAtMillis,
    int? updatedAtMillis,
    this.reason = '',
    this.source = 'sms',
    this.isOwnTransfer = false,
    this.dueId = '',
    this.dealId = '',
    this.rejected = false,
    this.reasonKind = '',
    this.reasonPersonName = '',
    this.reasonPersonId = '',
    this.relatedTransactionId = '',
    this.propertyId = '',
    this.reasonRequested,
  }) : updatedAtMillis = updatedAtMillis ?? createdAtMillis;

  final String id;
  final String accountId;
  final String kind;
  final int amountRial;
  final int? statedBalanceRial;
  final int? smsDateMillis;
  final String description;
  final int createdAtMillis;

  /// Last local modification, the ordering key for last-write-wins
  /// synchronization merges (C-S01): creation time is not a
  /// last-modified time, so a reason set later never won against a
  /// copy of the same SMS created later on another device. A reason
  /// edit bumps this, and a re-applied SMS keeps it, so the reasoned
  /// copy is the newer one. Defaults to [createdAtMillis] for
  /// documents written before this field existed.
  final int updatedAtMillis;

  /// Optional free-text reason for the transaction (R-088), '' when
  /// none was given. Stored exactly as typed, never localized.
  final String reason;

  /// Where the document came from (R-088): 'sms' for a transaction
  /// detected from a bank SMS, 'manual' for a hand-entered one
  /// (R-089). Only SMS transactions ever raise a reason banner.
  final String source;

  /// True when this transaction only moved money between the
  /// owner's own accounts (R-118): own transfers are excluded from
  /// the in/out totals and listed separately in the report, because
  /// the money never left the owner's pocket — counting it would
  /// book the same move as spending in one account and income in
  /// the other. Defaults to false for every legacy document.
  final bool isOwnTransfer;

  /// The due this document was posted for (R-126), '' when the
  /// document is an ordinary transaction (see the field's full
  /// documentation above the constructor).
  final String dueId;

  /// The deal this transaction is linked to as a commission receipt
  /// (old R-102, R-128, R-154), '' when unlinked. Set from the
  /// reason sheet's link action; the deal itself carries the
  /// SMS-sourced receipt.
  final String dealId;

  /// True when the owner rejected this SMS transaction in review
  /// (old R-179): it stays visible under "rejected" and never
  /// raises the reason banner again. Rejection is a review state
  /// only — the ledger entry itself is unchanged.
  final bool rejected;

  /// Machine-readable smart-reason scenario (R-351), e.g. 'fee',
  /// 'debtPaid', 'commissionReceived'. Empty for legacy/free-text
  /// reasons. The human-readable [reason] remains the display text.
  final String reasonKind;

  /// The counterparty named by a smart reason (R-351): who was
  /// paid, who paid the owner, tenant, borrower, and so on.
  final String reasonPersonName;

  /// Stable counterparty identity (audit F-28): minted once for a
  /// person and kept across renames, so renaming a person never
  /// splits their history. '' for legacy documents that only carry
  /// the free-text [reasonPersonName]; identity then falls back to
  /// the normalized name (see reason_system.dart).
  final String reasonPersonId;

  /// For a bank fee, the larger transaction it belongs to (R-351).
  final String relatedTransactionId;

  /// Property file linked by rent/deposit/property-proceeds
  /// scenarios (R-351), '' when none.
  final String propertyId;

  /// Whether this SMS transaction was judged new (at/after the
  /// phone's install moment) when it was applied, and therefore
  /// asks for a reason (audit F-19). Stamped at apply time and
  /// synced, so Windows — whose own install moment is later than
  /// the phone SMS — shows the same pending count as the phone,
  /// and a restored/synced pending can never be hidden by the
  /// old device-local pending list. Null on legacy documents:
  /// the install-moment comparison decides, and the first
  /// pending derivation stamps the value for sync.
  final bool? reasonRequested;

  /// A copy with the given fields replaced. [reason] and [source]
  /// are covered so the reason flow (R-088) and manual entry
  /// (R-089) never need to rebuild a document by hand.
  /// [updatedAtMillis] is covered so a reason edit can bump the
  /// last-modified time without rebuilding the document.
  LedgerDocument copyWith({
    String? id,
    String? accountId,
    String? kind,
    int? amountRial,
    int? statedBalanceRial,
    int? smsDateMillis,
    String? description,
    int? createdAtMillis,
    int? updatedAtMillis,
    String? reason,
    String? source,
    bool? isOwnTransfer,
    String? dueId,
    String? dealId,
    bool? rejected,
    String? reasonKind,
    String? reasonPersonName,
    String? reasonPersonId,
    String? relatedTransactionId,
    String? propertyId,
    bool? reasonRequested,
  }) {
    return LedgerDocument(
      id: id ?? this.id,
      accountId: accountId ?? this.accountId,
      kind: kind ?? this.kind,
      amountRial: amountRial ?? this.amountRial,
      statedBalanceRial: statedBalanceRial ?? this.statedBalanceRial,
      smsDateMillis: smsDateMillis ?? this.smsDateMillis,
      description: description ?? this.description,
      createdAtMillis: createdAtMillis ?? this.createdAtMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
      reason: reason ?? this.reason,
      source: source ?? this.source,
      isOwnTransfer: isOwnTransfer ?? this.isOwnTransfer,
      dueId: dueId ?? this.dueId,
      dealId: dealId ?? this.dealId,
      rejected: rejected ?? this.rejected,
      reasonKind: reasonKind ?? this.reasonKind,
      reasonPersonName: reasonPersonName ?? this.reasonPersonName,
      reasonPersonId: reasonPersonId ?? this.reasonPersonId,
      relatedTransactionId: relatedTransactionId ?? this.relatedTransactionId,
      propertyId: propertyId ?? this.propertyId,
      reasonRequested: reasonRequested ?? this.reasonRequested,
    );
  }

  factory LedgerDocument.fromJson(Map<String, dynamic> json) {
    return LedgerDocument(
      id: json['id'] as String? ?? '',
      accountId: json['accountId'] as String? ?? '',
      kind: json['kind'] as String? ?? '',
      // LEGACY MIGRATION (one-time): documents written by Locket carry
      // `amountToman` / `statedBalanceToman`. A Toman value is
      // multiplied by 10 to become Rial; the Rial key wins when both
      // are present. New documents write Rial keys only (see toJson).
      amountRial: _rialFromJson(json, 'amountRial', 'amountToman'),
      statedBalanceRial: _rialFromJsonNullable(
        json,
        'statedBalanceRial',
        'statedBalanceToman',
      ),
      smsDateMillis: (json['smsDateMillis'] as num?)?.toInt(),
      description: json['description'] as String? ?? '',
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      // Absent in documents written before the field existed: the
      // constructor falls back to createdAtMillis.
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt(),
      reason: json['reason'] as String? ?? '',
      source: json['source'] as String? ?? 'sms',
      // Absent in documents written before R-118: false, so legacy
      // transactions keep counting in the totals.
      isOwnTransfer: json['isOwnTransfer'] as bool? ?? false,
      dueId: json['dueId'] as String? ?? '',
      dealId: json['dealId'] as String? ?? '',
      rejected: json['rejected'] as bool? ?? false,
      reasonKind: json['reasonKind'] as String? ?? '',
      reasonPersonName: json['reasonPersonName'] as String? ?? '',
      reasonPersonId: json['reasonPersonId'] as String? ?? '',
      relatedTransactionId: json['relatedTransactionId'] as String? ?? '',
      propertyId: json['propertyId'] as String? ?? '',
      reasonRequested: json['reasonRequested'] as bool?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'accountId': accountId,
      'kind': kind,
      'amountRial': amountRial,
      'statedBalanceRial': statedBalanceRial,
      'smsDateMillis': smsDateMillis,
      'description': description,
      'createdAtMillis': createdAtMillis,
      // The last-modified time serializes only when it differs from
      // the creation time, so documents with default values serialize
      // exactly as before and legacy documents read back unchanged.
      if (updatedAtMillis != createdAtMillis)
        'updatedAtMillis': updatedAtMillis,
      // Reason and source serialize only when they differ from the
      // defaults, so documents with default values serialize exactly
      // as before and legacy documents read back as '' / 'sms'.
      if (reason.isNotEmpty) 'reason': reason,
      if (source != 'sms') 'source': source,
      if (isOwnTransfer) 'isOwnTransfer': true,
      if (dueId.isNotEmpty) 'dueId': dueId,
      if (dealId.isNotEmpty) 'dealId': dealId,
      if (rejected) 'rejected': true,
      if (reasonKind.isNotEmpty) 'reasonKind': reasonKind,
      if (reasonPersonName.isNotEmpty) 'reasonPersonName': reasonPersonName,
      if (reasonPersonId.isNotEmpty) 'reasonPersonId': reasonPersonId,
      if (relatedTransactionId.isNotEmpty)
        'relatedTransactionId': relatedTransactionId,
      if (propertyId.isNotEmpty) 'propertyId': propertyId,
      if (reasonRequested != null) 'reasonRequested': reasonRequested,
    };
  }
}

/// Reads an integer Rial amount from [json]: the Rial key when present,
/// otherwise the legacy Locket Toman key multiplied by 10 (one-time
/// migration), otherwise [fallback]. The multiplication is the ONLY
/// arithmetic in this migration — there is no division anywhere, so a
/// legacy Toman value converts exactly.
int _rialFromJson(
  Map<String, dynamic> json,
  String rialKey,
  String legacyTomanKey, [
  int fallback = 0,
]) {
  final rial = (json[rialKey] as num?)?.toInt();
  if (rial != null) {
    return rial;
  }
  final toman = (json[legacyTomanKey] as num?)?.toInt();
  if (toman != null) {
    return toman * 10;
  }
  return fallback;
}

/// Nullable variant of [_rialFromJson]: null when neither key is present.
int? _rialFromJsonNullable(
  Map<String, dynamic> json,
  String rialKey,
  String legacyTomanKey,
) {
  final rial = (json[rialKey] as num?)?.toInt();
  if (rial != null) {
    return rial;
  }
  final toman = (json[legacyTomanKey] as num?)?.toInt();
  if (toman != null) {
    return toman * 10;
  }
  return null;
}

/// How far from a due-posted document a matching bank SMS may arrive
/// and still be linked into it instead of booking the money twice
/// (R-126): 24 hours in either direction covers an SMS that lands
/// just before or just after the owner taps mark-as-paid.
const Duration dueSmsMatchWindow = Duration(hours: 24);

/// Normalizes a free-text reason for grouping (R-118): trimmed, all
/// digits converted to Latin, internal whitespace collapsed — so
/// 'خرید', 'خرید ' and a Persian-digit variant of the same reason
/// form ONE report group, not three. The stored reason keeps the
/// text exactly as typed; this is a grouping key only.
String normalizeReason(String reason) {
  final trimmed = reason.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final latin = toLatinDigits(trimmed);
  return latin.replaceAll(RegExp(r'\s+'), ' ');
}

/// THE shared definition of countable money (audit F-09). Every
/// aggregation — cash flow, monthly in/out, day sums, latest
/// deposit/withdrawal, summaries, donuts, Excel — counts a
/// document as income/expense only through this predicate, so a
/// rejected (not-mine/false) transaction and an own-transfer leg
/// can never inflate one surface while another excludes them.
/// Own transfers still move each account's balance per leg (see
/// [LedgerStore.balanceOf]); they are only excluded here, where
/// counting both legs would book one move as income AND expense.
bool countsAsIncomeExpense(LedgerDocument doc) =>
    doc.kind == 'transaction' && !doc.rejected && !doc.isOwnTransfer;

/// A bank-stated balance held for the owner's decision (R-116,
/// D-137). The SMS parsed a balance that looks wrong (see
/// [LedgerStore.isSuspiciousBalance]); the ledger did NOT apply it —
/// no adjustment document was written — and this record waits on the
/// Dashboard banner until the owner accepts (writes the adjustment)
/// or ignores (drops it). The id is the deterministic adjustment
/// document id for the SMS, so a retried application can never
/// enqueue the same check twice.
class PendingBalanceCheck {
  const PendingBalanceCheck({
    required this.id,
    required this.accountId,
    required this.statedBalanceRial,
    required this.previousBalanceRial,
    required this.smsDateMillis,
  });

  final String id;
  final String accountId;
  final int statedBalanceRial;
  final int previousBalanceRial;
  final int smsDateMillis;

  factory PendingBalanceCheck.fromJson(Map<String, dynamic> json) {
    return PendingBalanceCheck(
      id: json['id'] as String? ?? '',
      accountId: json['accountId'] as String? ?? '',
      // LEGACY MIGRATION (one-time): Locket wrote `statedBalanceToman`
      // / `previousBalanceToman`; multiply by 10 to become Rial.
      statedBalanceRial: _rialFromJson(
        json,
        'statedBalanceRial',
        'statedBalanceToman',
      ),
      previousBalanceRial: _rialFromJson(
        json,
        'previousBalanceRial',
        'previousBalanceToman',
      ),
      smsDateMillis: (json['smsDateMillis'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'accountId': accountId,
      'statedBalanceRial': statedBalanceRial,
      'previousBalanceRial': previousBalanceRial,
      'smsDateMillis': smsDateMillis,
    };
  }
}

/// Ledger storage on top of the JSON store.
/// The store backend is injectable so tests can use an in-memory fake.
///
/// Balance rule (R-032, R-037): the balance of an account is the sum of
/// its ledger documents. It is never written directly. The only writes
/// are: an 'opening' document when an account is created, a
/// Unlinked accepted commission transactions (old R-102, reverse
/// flow): incoming SMS transactions the owner can pick in the deal
/// form instead of always creating a new draft from an SMS.
/// "Accepted" means the owner kept it — not rejected and not an own
/// transfer; "unlinked" means no deal points at it yet ([dealId]
/// empty). Outgoing, manual, adjustment and already-linked
/// documents never qualify. Newest first.
List<LedgerDocument> unlinkedCommissionTransactions(
  List<LedgerDocument> documents,
) {
  final picked = documents.where((d) {
    return d.kind == 'transaction' &&
        d.source == 'sms' &&
        d.amountRial > 0 &&
        !d.rejected &&
        !d.isOwnTransfer &&
        d.dealId.isEmpty;
  }).toList();
  int when(LedgerDocument d) => d.smsDateMillis ?? d.createdAtMillis;
  picked.sort((a, b) => when(b).compareTo(when(a)));
  return picked;
}

/// 'transaction' document per bank SMS, a 'transaction' document per
/// manual entry (R-089), and an 'adjustment' document when the stated
/// bank balance differs from the ledger sum — the bank balance wins.
/// The account's balanceRial field is only a cached copy
/// of that sum, refreshed by these functions for display.
class LedgerStore {
  /// [backend] is required: Locket defaulted to `JsonStore()`, but
  /// that default would pull the SharedPreferences plugin into this
  /// pure-Dart file. Production passes the SharedPreferences-backed
  /// `JsonStore` from `shared_preferences_store.dart`; tests pass a
  /// `MemoryLedgerBackend` (see `storage.dart`).
  LedgerStore({required LedgerBackend backend}) : _backend = backend;

  final LedgerBackend _backend;

  /// Fired after a document metadata edit lands (reason, link,
  /// rejection, link clearing) so the edit uploads promptly
  /// instead of waiting for the next connectivity event: the
  /// parity enqueue in the sync coordinator picks the bumped
  /// document up, but only a trigger starts that run. Wired in
  /// main() to the upload scheduler's notifyLocalChange; null in
  /// tests and the background isolate (the next foreground sync
  /// run's parity enqueue still carries the edit). A static hook
  /// keeps this file pure Dart — no scheduler/plugin import.
  static void Function()? onMetadataChanged;

  static void _notifyMetadataChanged() {
    try {
      onMetadataChanged?.call();
    } catch (_) {
      // A sync trigger failure must never fail the local edit.
    }
  }

  static const String accountsKey = 'bank_accounts';
  static const String documentsKey = 'ledger_documents';
  static const String processedSmsKey = 'processed_sms';
  static const String monitoredSendersKey = 'monitored_sms_senders';
  static const String ignoredSendersKey = 'ignored_sms_senders';

  /// Device-local list of newly detected SMS transaction document
  /// ids still waiting for a reason (R-088, D-086). A plain list of
  /// doc ids, resolved against the ledger at display time; it is
  /// never synced (SyncRepository.collectLocal never reads this
  /// key). Manual entries never appear here.
  static const String pendingReasonsKey = 'pending_transaction_reasons';

  /// Most pending-reason ids kept in the legacy device-local
  /// list. The list no longer gates any surface (audit F-19:
  /// pending is derived from the transactions); it is kept only
  /// as a migration record for the install-moment fallback, so
  /// this bound can drop ids without hiding any pending.
  static const int maxPendingReasons = 100;

  /// First-install moment of this app on this device (R-248):
  /// milliseconds since epoch, stored as a single-element string
  /// list under this key (the backend has no single-int slot).
  /// Recorded once, at the first launch after the permission gate
  /// and the PIN, so it is the real install moment for this owner.
  /// An SMS dated before this moment is historical — it was already
  /// in the inbox when the app was installed — and its transaction
  /// never asks for a reason; an SMS dated at or after it is new
  /// and does. The opening balance is unaffected: the latest
  /// balance-stating SMS still sets the starting balance, even a
  /// historical one.
  static const String installMomentKey = 'install_moment_millis';

  /// Device-local list of held balance checks (R-116, D-137). Never
  /// synced: the check is a device-local decision about one SMS; the
  /// adjustment document an accepted check writes syncs like any
  /// other document.
  static const String pendingBalanceChecksKey = 'pending_balance_checks';

  /// Most pending balance checks kept. A check only appears when a
  /// parsed balance looks wrong, so the list is normally empty; the
  /// bound is a safety net and the oldest unhandled checks are
  /// dropped first.
  static const int maxPendingBalanceChecks = 100;

  /// A parsed balance is suspicious — and is held instead of applied
  /// — when it is below [suspiciousBalanceMaxRial], or under 1% of
  /// the previous balance when that was above
  /// [suspiciousBalancePreviousMinRial] (R-116, D-137). Thresholds
  /// are a starting point; the owner confirms them (D-136,
  /// question 3). The 1% comparison divides the previous balance
  /// by 100 (`~/ 100` below) — that is a ratio comparison on a Rial
  /// balance, NOT a Toman conversion: no multiplication can overflow
  /// on a very large balance, and no money is converted here.
  static const int suspiciousBalanceMaxRial = 10000;
  static const int suspiciousBalancePreviousMinRial = 10000000;

  static bool isSuspiciousBalance({
    required int statedBalance,
    required int previousBalance,
  }) {
    if (statedBalance < suspiciousBalanceMaxRial) {
      return true;
    }
    if (previousBalance > suspiciousBalancePreviousMinRial) {
      // Too low: under 1% of the previous balance.
      if (statedBalance < previousBalance ~/ 100) {
        return true;
      }
      // Too high (audit F-08): more than 10x the previous
      // balance is held for the owner's decision exactly like a
      // too-low balance. The classic cause is a unit mis-parse
      // (a Rial balance read as Toman, 10x too high); a genuine
      // deposit that large is confirmed once on the banner
      // instead of silently bank-wins inflating the ledger.
      // previousBalance ~/ 10 keeps the ratio comparison free
      // of overflow on very large balances, like the 1% arm.
      if (statedBalance ~/ 10 >= previousBalance) {
        return true;
      }
    }
    return false;
  }

  /// Most processed-SMS hashes kept (C-N05). The dedup list grows by
  /// one 64-character hash per applied or skipped SMS and is
  /// re-saved whole each time, so it is capped: the oldest hashes
  /// are dropped first. Dropping an old hash is safe — re-applying
  /// that SMS is a no-op (deterministic document ids, and the stale
  /// guard skips anything older than the newest applied SMS).
  static const int maxProcessedSms = 2000;

  /// Short stable hash used to build deterministic identifiers for
  /// entities derived from an SMS. Deterministic ids make ledger writes
  /// idempotent across devices and retries: the same SMS always
  /// produces the same id, so syncing or re-applying can never create
  /// a second copy of the same row.
  static String _stableHash(String input) {
    return sha256.convert(utf8.encode(input)).toString().substring(0, 16);
  }

  /// Deterministic account id for a bank + account clue (audit
  /// F-05). Identity comes from the message BODY alone (owner
  /// rule): the old id hashed the SENDER, so the same account
  /// discovered under two sender forms (short code vs +98 form, a
  /// gateway change) became two accounts that synced as distinct
  /// rows. One bank can have several accounts when the clue
  /// differs (R-036), so the clue is part of the identity; a
  /// clue-less bank (Blu) keys on the bank alone, matching the
  /// discovery identity.
  ///
  /// Transition: accounts created before this change keep their
  /// existing (sender-based) ids forever — creation first looks
  /// the account up by bank + clue ([findAccountByBankAndClue])
  /// and returns the existing row, so this id is only ever minted
  /// for a genuinely new account. Two devices confirming the same
  /// new account now mint the same id whatever sender each saw.
  static String accountIdForBank(String bankName, String? clue) {
    return 'acc-${_stableHash('v2|$bankName|${clue ?? ''}')}';
  }

  /// Deterministic id for the opening document of an account.
  static String openingDocIdFor(String accountIdSuffix) {
    return 'doc-open-$accountIdSuffix';
  }

  /// Sender-free identity hash of one SMS (audit F-05): date +
  /// body + the bank/clue it booked to. The old hash included the
  /// sender, so the same SMS re-delivered under a different sender
  /// string was a different processed-mark and a different
  /// document — a double booking. Bank + clue are included so two
  /// accounts receiving byte-identical bodies at the same moment
  /// (own-transfer sides) still get distinct documents.
  String _smsHash(
    int smsDateMillis,
    String body, {
    required String bankName,
    required String clue,
  }) {
    final bytes = utf8.encode('v2|$bankName|$clue|$smsDateMillis|$body');
    return sha256.convert(bytes).toString();
  }

  /// The pre-F-05 identity hash, which included the sender. Kept
  /// ONLY for the upgrade transition: processed-marks and
  /// documents written by older versions carry this form, and the
  /// apply path checks both forms (and reuses an existing legacy
  /// document id) so an SMS booked before the upgrade can never
  /// book a second time after it. Never mint new identity from
  /// this.
  String _legacySmsHash(String sender, int smsDateMillis, String body) {
    final bytes = utf8.encode('$sender|$smsDateMillis|$body');
    return sha256.convert(bytes).toString();
  }

  /// Deterministic id for the transaction document of one SMS.
  String transactionDocId(
    int smsDateMillis,
    String body, {
    required String bankName,
    required String clue,
  }) {
    return 'doc-${_smsHash(smsDateMillis, body, bankName: bankName, clue: clue)}';
  }

  /// Legacy (sender-based) transaction document id, for the
  /// upgrade transition only — see [_legacySmsHash].
  String legacyTransactionDocId(String sender, int smsDateMillis, String body) {
    return 'doc-${_legacySmsHash(sender, smsDateMillis, body)}';
  }

  /// Deterministic id for the bank-wins adjustment document of one SMS.
  String adjustmentDocId(
    int smsDateMillis,
    String body, {
    required String bankName,
    required String clue,
  }) {
    return 'doc-adj-${_smsHash(smsDateMillis, body, bankName: bankName, clue: clue)}';
  }

  /// Legacy (sender-based) adjustment document id, for the
  /// upgrade transition only — see [_legacySmsHash].
  String legacyAdjustmentDocId(String sender, int smsDateMillis, String body) {
    return 'doc-adj-${_legacySmsHash(sender, smsDateMillis, body)}';
  }

  /// Resolves which document id one SMS books under (audit F-05
  /// transition). Preference: an existing document under the new
  /// sender-free id; then an existing document under the legacy
  /// sender-based id (written before the upgrade — its id stays
  /// stable on the phone and the server, so sync never sees a
  /// second row); then an existing document that is plainly the
  /// same SMS booked under a sender form this device cannot
  /// recompute (same account, same SMS moment, same kind, and —
  /// when known — same amount and stated balance). Only when none
  /// exists is the new sender-free id minted.
  String _resolveSmsDocId(
    List<LedgerDocument> documents, {
    required String newId,
    required String legacyId,
    required String accountId,
    required String kind,
    required int smsDateMillis,
    int? amountRial,
    int? statedBalanceRial,
  }) {
    if (documents.any((d) => d.id == newId)) {
      return newId;
    }
    if (documents.any((d) => d.id == legacyId)) {
      return legacyId;
    }
    for (final doc in documents) {
      if (doc.accountId == accountId &&
          doc.kind == kind &&
          doc.smsDateMillis == smsDateMillis &&
          (amountRial == null || doc.amountRial == amountRial) &&
          doc.statedBalanceRial == statedBalanceRial) {
        return doc.id;
      }
    }
    return newId;
  }

  /// The id a held balance check for one SMS should carry: an
  /// existing check under the legacy sender-based adjustment id
  /// keeps that id (audit F-05 transition), so the upgrade never
  /// enqueues a second check for the same SMS.
  Future<String> _resolvePendingCheckId(
    String resolvedId,
    String legacyId,
  ) async {
    if (resolvedId == legacyId) {
      return resolvedId;
    }
    final checks = await loadPendingBalanceChecks();
    return checks.any((c) => c.id == legacyId) ? legacyId : resolvedId;
  }

  Future<List<BankAccount>> loadAccounts() async {
    final list = await _backend.loadList(accountsKey);
    // F-43: a bad row (incl. empty id, C-S05) is quarantined
    // and preserved on save, never fatal to the whole list.
    return parseRowsQuarantining(accountsKey, list, (row) {
      final account = BankAccount.fromJson(row);
      if (account.id.isEmpty) throw const FormatException('empty id');
      return account;
    });
  }

  /// Persists the accounts and reports whether the write really reached
  /// storage, so callers that must not lose data (the SMS pipeline,
  /// account creation) can check it.
  /// Saves the accounts list. With [mergeConcurrent] (every
  /// internal read-modify-write pass), the freshly stored list
  /// is re-read and union-merged first (audit F-15): an account
  /// the background isolate added or balance-refreshed during
  /// this pass survives instead of being overwritten by this
  /// pass's older whole-list snapshot. Accounts are never
  /// deleted locally, so union merge cannot resurrect one.
  /// The plain form remains for seeding/tests that replace the
  /// list wholesale.
  Future<bool> saveAccounts(
    List<BankAccount> accounts, {
    bool mergeConcurrent = false,
  }) async {
    var toSave = accounts;
    if (mergeConcurrent) {
      try {
        toSave = mergeConcurrentList<BankAccount>(
          incoming: accounts,
          fresh: await loadAccounts(),
          idOf: (a) => a.id,
          updatedOf: (a) => a.updatedAtMillis > a.balanceClockMillis
              ? a.updatedAtMillis
              : a.balanceClockMillis,
        );
      } on CorruptStoreException {
        return false;
      }
    }
    return _backend.saveList(
      accountsKey,
      toSave.map((a) => a.toJson()).toList(),
    );
  }

  /// Persists ONE account-details edit (R-102 stale-list guard). The
  /// edit replaces the stored row BY ID in a freshly read list, queued
  /// behind the same serialiser the SMS path uses — both are
  /// read-modify-write passes over the whole accounts list, and an
  /// unsynchronised pair could lose the other's change.
  ///
  /// This is the safe replacement for a page saving its own whole
  /// in-memory list: a row that synchronization (or a live SMS) added
  /// or changed after the page loaded survives the save instead of
  /// being wiped by the page's older copy — the wipe used to become a
  /// tombstone on the next sync and delete the row everywhere. A row
  /// that only exists in the incoming edit (an id the store does not
  /// know yet) is added, so the edit can never vanish.
  Future<bool> updateAccount(BankAccount updated) {
    return StoreWriteLock.run(() => _updateAccountLocked(updated));
  }

  Future<bool> _updateAccountLocked(BankAccount updated) async {
    final accounts = await loadAccounts();
    final index = accounts.indexWhere((a) => a.id == updated.id);
    var toSave = updated;
    if (index >= 0) {
      // Editing the full numbers updates the routing clue
      // (audit F-18): otherwise SMS stating the new number
      // would not route to this account and discovery would
      // offer it as a second, duplicate account.
      final stored = accounts[index];
      String? clue;
      if (updated.accountNumber != stored.accountNumber &&
          bankIdentifierDigits(updated.accountNumber).length >= 8) {
        clue = bankIdentifierDigits(updated.accountNumber);
      } else if (updated.cardNumber != stored.cardNumber &&
          bankIdentifierDigits(updated.cardNumber).length >= 8) {
        clue = bankIdentifierDigits(updated.cardNumber);
      } else if (updated.accountClue == stored.accountClue &&
          updated.accountClue.isNotEmpty &&
          !bankClueMatchesIdentifier(updated.accountClue, updated.cardNumber) &&
          !bankClueMatchesIdentifier(
              updated.accountClue, updated.accountNumber) &&
          !bankClueMatchesIdentifier(updated.accountClue, updated.iban)) {
        // The old clue names none of the edited numbers (both
        // were cleared or replaced): re-derive from what
        // remains, or clear it so clue-less routing applies.
        // An EXPLICITLY changed clue is respected as-is (the
        // R-366 balance-chain heal sets the clue to the number
        // the bank states even when a stored full number
        // differs from it).
        final accountDigits = bankIdentifierDigits(updated.accountNumber);
        final cardDigits = bankIdentifierDigits(updated.cardNumber);
        clue = accountDigits.length >= 8
            ? accountDigits
            : (cardDigits.length >= 8 ? cardDigits : '');
      }
      if (clue != null) {
        toSave = updated.copyWith(accountClue: clue);
      }
      accounts[index] = toSave;
    } else {
      accounts.add(toSave);
    }
    return saveAccounts(accounts, mergeConcurrent: true);
  }

  Future<List<LedgerDocument>> loadDocuments() async {
    final list = await _backend.loadList(documentsKey);
    return parseRowsQuarantining(documentsKey, list, (row) {
      final document = LedgerDocument.fromJson(row);
      if (document.id.isEmpty) throw const FormatException('empty id');
      return document;
    });
  }

  /// Persists the documents and reports whether the write really
  /// reached storage; the SMS pipeline refuses to mark a message
  /// processed when this returns false.
  /// Saves the documents list; [mergeConcurrent] union-merges
  /// with the freshly stored list first (audit F-15), exactly
  /// like [saveAccounts]. Documents are never deleted locally,
  /// so union merge cannot resurrect one; a reason edit the
  /// other isolate just saved (newer updatedAtMillis) wins
  /// over this pass's older copy of the same document.
  Future<bool> saveDocuments(
    List<LedgerDocument> documents, {
    bool mergeConcurrent = false,
  }) async {
    var toSave = documents;
    if (mergeConcurrent) {
      try {
        toSave = mergeConcurrentList<LedgerDocument>(
          incoming: documents,
          fresh: await loadDocuments(),
          idOf: (d) => d.id,
          updatedOf: (d) => d.updatedAtMillis,
        );
      } on CorruptStoreException {
        return false;
      }
    }
    return _backend.saveList(
      documentsKey,
      toSave.map((d) => d.toJson()).toList(),
    );
  }

  /// The account balance: the sum of its documents, with
  /// rejected money excluded (audit F-09). Rejecting a false SMS
  /// must fix the balance at once, not at the next stated-balance
  /// SMS. Two subtleties keep the bank-stated anchor honest:
  ///
  /// - The adjustment written for the same SMS as a rejected
  ///   transaction is excluded with it: that adjustment only
  ///   exists to drag the ledger to the false SMS's stated
  ///   balance, so keeping it would leave the balance at
  ///   (false stated - transaction) instead of the pre-SMS sum.
  /// - Once a LATER bank-stated anchor exists (an adjustment or
  ///   opening stating a balance after the rejected SMS), the
  ///   bank's own statement has already absorbed/corrected the
  ///   false entry, so the rejected documents stay in the sum:
  ///   excluding them then would subtract the correction twice
  ///   and drag a correct balance backwards.
  ///
  /// Own-transfer legs count here in full, per account: the
  /// money really left one account and entered the other. They
  /// are excluded only from income/expense aggregations
  /// ([countsAsIncomeExpense]).
  static int balanceOf(List<LedgerDocument> documents, String accountId) {
    final own = documents.where((d) => d.accountId == accountId).toList();
    var sum = 0;
    for (final doc in own) {
      sum += doc.amountRial;
    }
    if (!own.any((d) => d.rejected)) {
      return sum;
    }
    int when(LedgerDocument d) => d.smsDateMillis ?? d.createdAtMillis;
    // Newest bank-stated anchor that actually landed: a document
    // whose stated balance equals the running ledger sum at its
    // point in time. An adjustment/opening qualifies by
    // construction; a transaction qualifies when its stated
    // balance matched the sum so no adjustment was written. A
    // HELD suspicious balance does not qualify — its stated
    // value never landed, so it absorbed nothing.
    final ordered = [...own]..sort((a, b) {
        final byWhen = when(a).compareTo(when(b));
        return byWhen != 0
            ? byWhen
            : a.createdAtMillis.compareTo(b.createdAtMillis);
      });
    var anchorMillis = -1;
    var running = 0;
    for (final doc in ordered) {
      running += doc.amountRial;
      if (!doc.rejected &&
          doc.statedBalanceRial != null &&
          doc.smsDateMillis != null &&
          running == doc.statedBalanceRial &&
          doc.smsDateMillis! > anchorMillis) {
        anchorMillis = doc.smsDateMillis!;
      }
    }
    final excludedAdjustmentDates = <int>{};
    for (final doc in own) {
      if (!doc.rejected) continue;
      // A later stated anchor already corrected this entry.
      if (anchorMillis > when(doc)) continue;
      sum -= doc.amountRial;
      if (doc.kind == 'transaction' && doc.smsDateMillis != null) {
        excludedAdjustmentDates.add(doc.smsDateMillis!);
      }
    }
    for (final doc in own) {
      if (doc.rejected || doc.kind != 'adjustment') continue;
      final date = doc.smsDateMillis;
      if (date == null || !excludedAdjustmentDates.contains(date)) {
        continue;
      }
      // The same-SMS adjustment of a rejected transaction, with
      // no later anchor absorbing it (an anchor at this very
      // date IS this adjustment, so only a strictly later
      // anchor counts as absorption, handled above).
      if (anchorMillis > date) continue;
      sum -= doc.amountRial;
    }
    return sum;
  }

  /// The newest SMS date already reflected in [account]'s
  /// ledger: the account marker and the documents themselves,
  /// whichever is later. A pulled/restored account may carry no
  /// marker while its documents prove a newer SMS landed, and a
  /// stale account snapshot may carry an old marker — the
  /// documents are the floor neither can go below (audit F-08).
  static int newestAppliedSmsMillis(
    BankAccount account,
    List<LedgerDocument> documents,
  ) {
    var newest = account.lastSmsDateMillis ?? 0;
    for (final doc in documents) {
      if (doc.accountId != account.id) continue;
      final date = doc.smsDateMillis;
      if (date != null && date > newest) newest = date;
    }
    return newest;
  }

  /// The balance a surface should show/total for [account]
  /// (audit F-09): derived from the documents (rejected money
  /// excluded) whenever the account's opening document is
  /// present, so cache drift can never move total assets. An
  /// account with no opening document locally (a legacy pulled
  /// row whose opening never synced) keeps its cached balance:
  /// summing its transactions alone would collapse the opening
  /// balance the cache still carries.
  static int effectiveBalanceRial(
    BankAccount account,
    List<LedgerDocument> documents,
  ) {
    final hasOpening =
        documents.any((d) => d.accountId == account.id && d.kind == 'opening');
    return hasOpening ? balanceOf(documents, account.id) : account.balanceRial;
  }

  /// Refreshes every account's cached balance from its
  /// documents and returns the accounts. Surfaces that show
  /// balances/totals call this on load so a rejection, a pull,
  /// or any cache drift is reflected everywhere at once.
  Future<List<BankAccount>> reconcileCachedBalances() {
    return StoreWriteLock.run(() async {
      final accounts = await loadAccounts();
      final documents = await loadDocuments();
      final refreshed = <BankAccount>[];
      for (final account in accounts) {
        final effective = effectiveBalanceRial(account, documents);
        refreshed.add(effective == account.balanceRial
            ? account
            : await _refreshAccountCache(account, effective));
      }
      return refreshed;
    });
  }

  Future<int> accountBalance(String accountId) async {
    return balanceOf(await loadDocuments(), accountId);
  }

  Future<List<LedgerDocument>> documentsForAccount(String accountId) async {
    final docs = await loadDocuments();
    final own = docs.where((d) => d.accountId == accountId).toList();
    own.sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
    return own;
  }

  /// Unlinked accepted commission transactions (old R-102, reverse
  /// flow): incoming SMS transactions the owner can pick in the deal
  /// form instead of always creating a new draft from an SMS.
  /// "Accepted" means the owner kept it — not rejected and not an
  /// own transfer; "unlinked" means no deal points at it yet.
  /// Newest first.
  Future<List<LedgerDocument>> loadUnlinkedCommissionTransactions() async {
    return unlinkedCommissionTransactions(await loadDocuments());
  }

  /// True when [clue] names [account] through ANY of its
  /// stored identifiers (audit F-18): the routing clue, the
  /// full card number, the full account number or the Sheba.
  /// A bank that states the card number in one SMS and the
  /// account number in another therefore routes both to the
  /// one real account instead of discovering a duplicate.
  static bool accountMatchesClue(BankAccount account, String clue) {
    if (clue.isEmpty) return account.accountClue.isEmpty;
    return bankClueMatchesIdentifier(clue, account.accountClue) ||
        bankClueMatchesIdentifier(clue, account.cardNumber) ||
        bankClueMatchesIdentifier(clue, account.accountNumber) ||
        bankClueMatchesIdentifier(clue, account.iban);
  }

  Future<BankAccount?> findAccountByBankAndClue(
    String bankName,
    String? clue,
  ) async {
    final accounts = await loadAccounts();
    final matches = accounts
        .where(
            (a) => a.bankName == bankName && accountMatchesClue(a, clue ?? ''))
        .toList();
    // Ambiguous (duplicate accounts, or a masked clue matching
    // several): never guess — the caller holds the message as
    // a candidate instead of booking it onto the wrong account
    // (audit F-18).
    return matches.length == 1 ? matches.first : null;
  }

  /// Every same-bank account [clue] could name (duplicate
  /// detection for discovery/confirm, audit F-18).
  Future<List<BankAccount>> findAccountsByBankAndClue(
    String bankName,
    String? clue,
  ) async {
    final accounts = await loadAccounts();
    return accounts
        .where(
            (a) => a.bankName == bankName && accountMatchesClue(a, clue ?? ''))
        .toList();
  }

  /// Routes one SMS to its account from the message BODY alone
  /// (owner rule: the sender is never consulted — SMS sender
  /// identity is unauthenticated, so a spoofed sender must not
  /// book a transaction onto a real account). [sender] is accepted
  /// only so existing call sites keep compiling; it is never read.
  ///
  /// The bank is detected from the body ([detectBank]) and the
  /// account clue is extracted from the body too (R-036): bank +
  /// clue must match a known account exactly, so one bank with two
  /// accounts never routes every SMS to the first. A clue that
  /// matches no known account routes nowhere: the message belongs
  /// to an account that has not been confirmed yet, and guessing
  /// would corrupt another account's balance.
  ///
  /// Clue-less fallback (R-090, R-147): some banks never state an
  /// account or card number (Blu), so when the body carries no
  /// clue the message still routes when exactly ONE account exists
  /// for the bank detected from the body. With several accounts of
  /// that bank there is no safe guess: null is returned and the
  /// caller creates or asks, as before.
  Future<BankAccount?> findAccountForSms({
    required String sender,
    required String body,
  }) async {
    final bank = detectBank('', body);
    if (bank == null) {
      return null;
    }
    final clues = extractAccountClues(body);
    if (clues.isNotEmpty) {
      // Any stated number (card or account) may name the
      // account (audit F-18); all clues must agree on ONE
      // account, otherwise the message is held as a candidate.
      BankAccount? found;
      for (final clue in clues) {
        final match = await findAccountByBankAndClue(bank.englishName, clue);
        if (match == null) {
          return _balanceChainAccount(bank.englishName, clues, body);
        }
        if (found != null && found.id != match.id) return null;
        found = match;
      }
      return found;
    }
    final masked = extractMaskedAccountClue(body);
    if (masked != null) {
      // A masked number must never fall through to the
      // clue-less single-account guess (audit F-18): it routes
      // only to a unique same-bank account ending in those
      // digits, otherwise it is held as a candidate.
      return findAccountByBankAndClue(bank.englishName, masked);
    }
    final accounts = await loadAccounts();
    final sameBank =
        accounts.where((a) => a.bankName == bank.englishName).toList();
    return sameBank.length == 1 ? sameBank.first : null;
  }

  /// Balance-chain identity heal (R-366). The stated number
  /// matched no stored identifier — e.g. the stored account
  /// number carries one digit more than the number the bank
  /// states in its SMS (a re-typed number after the details
  /// wipe), so strict clue matching stranded every new SMS as
  /// an unconfirmed candidate while the account stopped
  /// updating. Guessing is still forbidden: this routes ONLY
  /// when exactly one account exists for the bank AND the
  /// message's own arithmetic proves it is that account —
  /// stated balance == current ledger balance + signed amount,
  /// to the Rial. A different real account of the same bank
  /// cannot satisfy that chain by accident, and with several
  /// same-bank accounts nothing here fires.
  ///
  /// On a proven match the routing clue is repaired to the
  /// number the bank actually states, so later SMS route by
  /// identity again (and discovery never offers a duplicate).
  /// The owner's stored full numbers are left untouched.
  Future<BankAccount?> _balanceChainAccount(
    String bankName,
    List<String> clues,
    String body,
  ) async {
    final transaction = parseTransaction(body);
    final statedBalance = parseBalance(body);
    if (transaction == null || statedBalance == null) {
      return null;
    }
    final accounts = await loadAccounts();
    final sameBank = accounts.where((a) => a.bankName == bankName).toList();
    if (sameBank.length != 1) {
      return null;
    }
    final account = sameBank.first;
    final ledgerBalance = balanceOf(await loadDocuments(), account.id);
    if (ledgerBalance + transaction.amount != statedBalance) {
      return null;
    }
    final healed = account.copyWith(
      accountClue: clues.first,
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    await updateAccount(healed);
    return healed;
  }

  Future<List<String>> loadMonitoredSenders() async {
    return _backend.loadStringList(monitoredSendersKey);
  }

  Future<void> saveMonitoredSenders(List<String> senders) async {
    await _backend.saveStringList(monitoredSendersKey, senders);
  }

  Future<List<String>> loadIgnoredSenders() async {
    return _backend.loadStringList(ignoredSendersKey);
  }

  Future<void> saveIgnoredSenders(List<String> senders) async {
    await _backend.saveStringList(ignoredSendersKey, senders);
  }

  /// Sets the free-text reason of one ledger document (R-088).
  /// The reason is stored exactly as typed (Persian or English,
  /// trimmed, never localized) and capped at 200 characters.
  /// Setting a reason bumps the document's last-modified time, so
  /// the reasoned copy wins the sync merge over a copy of the same
  /// SMS created later on another device (C-S01). Returns whether
  /// the save succeeded; false when no document with [docId] exists
  /// or the save failed.
  /// Sets the reason of one document and, optionally, its
  /// own-transfer flag (R-118): the reason sheet's "Own transfer"
  /// chip marks the transaction as money that moved between the
  /// owner's own accounts. The flag itself excludes the document
  /// from the in/out totals where it is honoured — the bank SMS
  /// per-day sums and the dashboard's latest deposit/withdrawal —
  /// and the transaction row shows it separately. The journal
  /// cash-flow report excludes transfers by journal-entry kind
  /// ('transfer'), not by this flag, so this comment must not
  /// claim the report reads it. The flag rides the same
  /// single-document save as the reason, so one edit stamps one
  /// updatedAtMillis.
  Future<bool> setDocumentReason(
    String docId,
    String reason, {
    bool isOwnTransfer = false,
    String? reasonKind,
    String? reasonPersonName,
    String? reasonPersonId,
    String? relatedTransactionId,
    String? propertyId,
    String? dealId,
    String? dueId,
  }) {
    // Serialised process-wide (StoreWriteLock): a reason edit
    // racing a sync pull must survive the pull's save, whichever
    // of the two runs first (audit Batch 1, item 4).
    return StoreWriteLock.run(
      () => _setDocumentReasonLocked(
        docId,
        reason,
        isOwnTransfer: isOwnTransfer,
        reasonKind: reasonKind,
        reasonPersonName: reasonPersonName,
        reasonPersonId: reasonPersonId,
        relatedTransactionId: relatedTransactionId,
        propertyId: propertyId,
        dealId: dealId,
        dueId: dueId,
      ),
    );
  }

  Future<bool> _setDocumentReasonLocked(
    String docId,
    String reason, {
    bool isOwnTransfer = false,
    String? reasonKind,
    String? reasonPersonName,
    String? reasonPersonId,
    String? relatedTransactionId,
    String? propertyId,
    String? dealId,
    String? dueId,
  }) async {
    final trimmed = reason.trim();
    final capped = String.fromCharCodes(trimmed.runes.take(200));
    final documents = await loadDocuments();
    final index = documents.indexWhere((d) => d.id == docId);
    if (index < 0) {
      return false;
    }
    documents[index] = documents[index].copyWith(
      reason: capped,
      isOwnTransfer: isOwnTransfer,
      reasonKind: reasonKind,
      reasonPersonName: reasonPersonName,
      reasonPersonId: reasonPersonId,
      relatedTransactionId: relatedTransactionId,
      propertyId: propertyId,
      dealId: dealId,
      dueId: dueId,
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final saved = await saveDocuments(documents, mergeConcurrent: true);
    if (saved) _notifyMetadataChanged();
    return saved;
  }

  /// Links one transaction document to a deal (commission, old
  /// R-102/R-128/R-154) and/or an obligation (cheque/installment/
  /// debt, old R-128/R-154). Pass null to leave a side unchanged,
  /// '' to clear it. Bumps updatedAtMillis so the linked copy wins
  /// the sync merge, like a reason edit.
  Future<bool> setDocumentLink(String docId, {String? dealId, String? dueId}) {
    return StoreWriteLock.run(
      () => _setDocumentLinkLocked(docId, dealId: dealId, dueId: dueId),
    );
  }

  Future<bool> _setDocumentLinkLocked(
    String docId, {
    String? dealId,
    String? dueId,
  }) async {
    final documents = await loadDocuments();
    final index = documents.indexWhere((d) => d.id == docId);
    if (index < 0) {
      return false;
    }
    final current = documents[index];
    documents[index] = current.copyWith(
      dealId: dealId ?? current.dealId,
      dueId: dueId ?? current.dueId,
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final saved = await saveDocuments(documents, mergeConcurrent: true);
    if (saved) _notifyMetadataChanged();
    return saved;
  }

  /// Clears every transaction link pointing at a deleted entity
  /// (property file, deal, or obligation): documents whose
  /// [propertyId]/[dealId]/[dueId] matches get that field emptied
  /// and their updatedAtMillis bumped, so the cleared copy wins
  /// the sync merge and no dangling foreign key rides a sync
  /// payload. Settlement/remaining derivations read the links, so
  /// a cleared document no longer counts toward the deleted
  /// entity (or resurrects its settlement if the entity is
  /// restored on another device). Returns how many documents
  /// changed; a save failure returns -1.
  Future<int> clearDocumentLinks({
    String propertyId = '',
    String dealId = '',
    String dueId = '',
  }) async {
    if (propertyId.isEmpty && dealId.isEmpty && dueId.isEmpty) {
      return 0;
    }
    final documents = await loadDocuments();
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = 0;
    for (var i = 0; i < documents.length; i++) {
      final doc = documents[i];
      final clearProperty =
          propertyId.isNotEmpty && doc.propertyId == propertyId;
      final clearDeal = dealId.isNotEmpty && doc.dealId == dealId;
      final clearDue = dueId.isNotEmpty && doc.dueId == dueId;
      if (!clearProperty && !clearDeal && !clearDue) {
        continue;
      }
      // A cleared primary link also clears the classification
      // that pointed at it (audit F-28): a transaction whose
      // obligation was deleted must not keep an installment/
      // cheque/debt reasonKind naming a record that no longer
      // exists, and likewise for a deleted deal/property. The
      // owner's reason TEXT, person and own-transfer flag are
      // never touched by a link clear — flipping isOwnTransfer
      // here used to resurrect an own transfer as income/expense.
      const obligationKinds = {
        'installmentPaid',
        'installmentReceived',
        'chequePaid',
        'chequeReceived',
        'debtPaid',
        'debtRepaymentReceived',
        'loanReceived',
        'loanRepaid',
      };
      const dealKinds = {
        'commissionReceived',
        'commissionPaid',
        'propertyProceeds',
        'propertyPayment',
      };
      const propertyKinds = {
        'rentReceived',
        'rentPaid',
        'depositReceived',
        'depositReturned',
        'propertyProceeds',
        'propertyPayment',
      };
      final clearKind =
          (clearDue && obligationKinds.contains(doc.reasonKind)) ||
              (clearDeal && dealKinds.contains(doc.reasonKind)) ||
              (clearProperty && propertyKinds.contains(doc.reasonKind));
      documents[i] = doc.copyWith(
        propertyId: clearProperty ? '' : doc.propertyId,
        dealId: clearDeal ? '' : doc.dealId,
        dueId: clearDue ? '' : doc.dueId,
        reasonKind: clearKind ? '' : doc.reasonKind,
        updatedAtMillis: now,
      );
      changed++;
    }
    if (changed == 0) {
      return 0;
    }
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      return -1;
    }
    _notifyMetadataChanged();
    return changed;
  }

  /// Marks a transaction rejected (or un-rejects it) in SMS review
  /// (old R-179). A rejected document leaves the pending-reason
  /// list so it never raises the banner again.
  Future<bool> setDocumentRejected(String docId, bool rejected) {
    return StoreWriteLock.run(
      () => _setDocumentRejectedLocked(docId, rejected),
    );
  }

  Future<bool> _setDocumentRejectedLocked(String docId, bool rejected) async {
    final documents = await loadDocuments();
    final index = documents.indexWhere((d) => d.id == docId);
    if (index < 0) {
      return false;
    }
    documents[index] = documents[index].copyWith(
      rejected: rejected,
      updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
    );
    final saved = await saveDocuments(documents, mergeConcurrent: true);
    if (saved && rejected) {
      await removePendingReason(docId);
    }
    if (saved) {
      // Rejection moves the balance at once (audit F-09):
      // balanceOf excludes the rejected money, so the cached
      // balance total assets reads must move with it, not wait
      // for the next bank SMS.
      final accounts = await loadAccounts();
      final accountIndex =
          accounts.indexWhere((a) => a.id == documents[index].accountId);
      if (accountIndex >= 0) {
        await _refreshAccountCache(
          accounts[accountIndex],
          balanceOf(documents, documents[index].accountId),
        );
      }
      _notifyMetadataChanged();
    }
    return saved;
  }

  /// The most-used normalized reasons across the ledger, biggest
  /// first (R-118): the pending-reason sheet offers the top five as
  /// chips. Computed from the documents themselves, so it needs no
  /// extra storage and never disagrees with the report's grouping.
  Future<List<String>> mostUsedReasons({int limit = 5}) async {
    final documents = await loadDocuments();
    final counts = <String, int>{};
    for (final doc in documents) {
      final key = normalizeReason(doc.reason);
      if (key.isEmpty) {
        continue;
      }
      counts[key] = (counts[key] ?? 0) + 1;
    }
    final entries = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) {
          return byCount;
        }
        return a.key.compareTo(b.key);
      });
    return entries.take(limit).map((e) => e.key).toList();
  }

  /// Pending reason document ids, in enqueue order.
  Future<List<String>> loadPendingReasons() async {
    return _backend.loadStringList(pendingReasonsKey);
  }

  /// Enqueues a document id for the reason banner (R-088). An id
  /// already pending is never added twice, so a retried SMS
  /// application cannot raise the banner again.
  Future<bool> enqueuePendingReason(String docId) {
    return StoreWriteLock.run(() => _enqueuePendingReasonLocked(docId));
  }

  Future<bool> _enqueuePendingReasonLocked(String docId) async {
    final pending = await loadPendingReasons();
    if (pending.contains(docId)) {
      return true;
    }
    pending.add(docId);
    final trimmed = pending.length > maxPendingReasons
        ? pending.sublist(pending.length - maxPendingReasons)
        : pending;
    return _backend.saveStringList(pendingReasonsKey, trimmed);
  }

  /// Removes a document id from the pending list: the transaction
  /// has been handled (a reason was saved, or the owner chose no
  /// reason), so its banner must never reappear.
  Future<bool> removePendingReason(String docId) {
    return StoreWriteLock.run(() => _removePendingReasonLocked(docId));
  }

  Future<bool> _removePendingReasonLocked(String docId) async {
    final pending = await loadPendingReasons();
    if (!pending.remove(docId)) {
      return true;
    }
    return _backend.saveStringList(pendingReasonsKey, pending);
  }

  /// Whether [doc] still needs a reason (R-355): an SMS
  /// transaction with no reason or classification recorded
  /// (reason text/kind, own-transfer, deal or obligation link —
  /// the same criteria the review page's «ثبت‌شده» view uses),
  /// not rejected, and not historical (its SMS predates the
  /// install moment, R-248). This is the ONE definition every
  /// surface counts by — dashboard banner, persistent
  /// notification, review list — so they can never disagree
  /// (owner report 2026-12-14: banner said 1 pending while the
  /// review list was empty).
  static bool needsReason(LedgerDocument doc, {int? installMomentMillis}) {
    if (doc.kind != 'transaction' || doc.source != 'sms') return false;
    if (doc.rejected || doc.isOwnTransfer) return false;
    if (doc.reason.trim().isNotEmpty || doc.reasonKind.isNotEmpty) {
      return false;
    }
    if (doc.dealId.isNotEmpty || doc.dueId.isNotEmpty) return false;
    // The stamped judgement wins (audit F-19): the phone that
    // applied the SMS recorded whether it was new, and that
    // stamp syncs, so Windows/restored devices count exactly
    // the phone's pendings even though their own install
    // moment is later than the SMS.
    if (doc.reasonRequested != null) return doc.reasonRequested!;
    // Legacy documents carry no stamp: fail closed when the
    // install moment is unknown (never recorded, or storage
    // corrupt): without it a pre-install historical SMS cannot
    // be told apart from a new one, and historical transactions
    // must never ask for a reason (R-248). Callers that count
    // pending reasons record the moment first (see
    // [pendingReasonDocuments]), so this only suppresses the
    // count until the moment exists.
    if (installMomentMillis == null) return false;
    if ((doc.smsDateMillis ?? 0) < installMomentMillis) {
      return false;
    }
    return true;
  }

  /// Pending SMS transactions, derived from the transactions
  /// themselves (audit F-19): every document that still
  /// [needsReason], oldest first. The old device-local pending
  /// id list (cap 100, oldest dropped) gated every surface, so
  /// a synced/restored pending, a cap-evicted pending, and every
  /// phone pending viewed on Windows were invisible. Derivation
  /// has no cap and no device locality: the same documents give
  /// the same count on phone and Windows (the reasonRequested
  /// stamp carries the phone's new/historical judgement).
  ///
  /// Legacy documents without the stamp are stamped here, once,
  /// from this device's install moment, and the stamp syncs —
  /// so a legacy pending judged on the phone stays pending on
  /// Windows instead of turning historical there. A stamp
  /// failure never blocks the count.
  Future<List<LedgerDocument>> pendingReasonDocuments() {
    return StoreWriteLock.run(_pendingReasonDocumentsLocked);
  }

  Future<List<LedgerDocument>> _pendingReasonDocumentsLocked() async {
    final documents = await loadDocuments();
    // Record the install moment before counting: on a first run
    // (or after storage corruption) it may not exist yet, and
    // [needsReason] fails closed without it for legacy
    // documents, which would hide genuinely new transactions
    // instead of only historical ones.
    final installMoment = await recordInstallMomentIfAbsent();
    var stampedAny = false;
    for (var i = 0; i < documents.length; i++) {
      final doc = documents[i];
      if (doc.kind == 'transaction' &&
          doc.source == 'sms' &&
          doc.reasonRequested == null) {
        documents[i] = doc.copyWith(
          reasonRequested: (doc.smsDateMillis ?? 0) >= installMoment,
        );
        stampedAny = true;
      }
    }
    if (stampedAny) {
      try {
        if (await saveDocuments(documents, mergeConcurrent: true)) {
          _notifyMetadataChanged();
        }
      } catch (_) {
        // The derived count below is still correct locally.
      }
    }
    final pending = documents
        .where((d) => needsReason(d, installMomentMillis: installMoment))
        .toList()
      ..sort((a, b) => (a.smsDateMillis ?? a.createdAtMillis)
          .compareTo(b.smsDateMillis ?? b.createdAtMillis));
    return pending;
  }

  /// Historical SMS transactions with no reason recorded
  /// (pre-install, R-248): they never ask for a reason, but they
  /// must be visible somewhere honest instead of vanishing from
  /// every review tab while the subtitle claims all reviewed
  /// (audit F-19). Newest first.
  Future<List<LedgerDocument>> historicalUnreasonedDocuments() async {
    final documents = await loadDocuments();
    final installMoment = await recordInstallMomentIfAbsent();
    final historical = documents.where((d) {
      if (d.kind != 'transaction' || d.source != 'sms') return false;
      if (d.rejected || d.isOwnTransfer) return false;
      if (d.reason.trim().isNotEmpty || d.reasonKind.isNotEmpty) {
        return false;
      }
      if (d.dealId.isNotEmpty || d.dueId.isNotEmpty) return false;
      final requested =
          d.reasonRequested ?? ((d.smsDateMillis ?? 0) >= installMoment);
      return !requested;
    }).toList()
      ..sort((a, b) => (b.smsDateMillis ?? b.createdAtMillis)
          .compareTo(a.smsDateMillis ?? a.createdAtMillis));
    return historical;
  }

  /// The recorded first-install moment (R-248), or null when the
  /// app has never recorded one. A corrupt value reads as null:
  /// the caller records it again instead of failing.
  Future<int?> loadInstallMoment() async {
    try {
      final raw = await _backend.loadStringList(installMomentKey);
      if (raw.isEmpty) {
        return null;
      }
      return int.tryParse(raw.first);
    } catch (_) {
      return null;
    }
  }

  /// Records the first-install moment once (R-248) and returns it.
  /// When accounts already exist but no moment was ever recorded —
  /// the app was installed before this rule existed (the owner's
  /// v1.1.0 phone) — the moment is the oldest account's creation
  /// time: accounts are only created by the first scan after
  /// install, so that is the closest surviving record of the
  /// install moment, and every SMS dated before it is historical.
  /// Otherwise the moment is now. A recorded moment is never
  /// overwritten, so this is safe to call on every launch.
  Future<int> recordInstallMomentIfAbsent({int? nowMillis}) {
    return StoreWriteLock.run(
      () => _recordInstallMomentIfAbsentLocked(nowMillis: nowMillis),
    );
  }

  Future<int> _recordInstallMomentIfAbsentLocked({int? nowMillis}) async {
    final existing = await loadInstallMoment();
    if (existing != null) {
      return existing;
    }
    final now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    var moment = now;
    try {
      final accounts = await loadAccounts();
      var accountMomentKnown = false;
      if (accounts.isNotEmpty) {
        var oldest = accounts.first.createdAtMillis;
        for (final account in accounts) {
          if (account.createdAtMillis < oldest) {
            oldest = account.createdAtMillis;
          }
        }
        if (oldest > 0) {
          accountMomentKnown = true;
          if (oldest < moment) {
            moment = oldest;
          }
        }
      }
      if (!accountMomentKnown && moment == now) {
        // No usable account creation time (legacy accounts carry
        // none): fall back to the oldest already-queued pending
        // transaction. It entered the pending list because it was
        // judged new when its SMS arrived, so the install moment
        // is no later than that SMS — recording "now" instead
        // would retroactively reclassify every queued pending
        // transaction as historical and silently drop its reason
        // request.
        final pending = await loadPendingReasons();
        if (pending.isNotEmpty) {
          final byId = {
            for (final doc in await loadDocuments()) doc.id: doc,
          };
          for (final id in pending) {
            final smsDate = byId[id]?.smsDateMillis;
            if (smsDate != null && smsDate > 0 && smsDate < moment) {
              moment = smsDate;
            }
          }
        }
      }
    } catch (_) {
      // Unreadable accounts never block recording the moment.
    }
    await _backend.saveStringList(installMomentKey, ['$moment']);
    return moment;
  }

  /// Drops pending-reason entries whose transaction SMS predates
  /// the install moment (R-248): historical transactions must
  /// never appear in the needs-review list. Returns how many were
  /// dropped. Entries that no longer resolve to a document are
  /// left alone — the display path already skips them, and dropping
  /// them here would hide a different problem. Nothing else is
  /// touched: accounts, transactions and reasons the owner already
  /// gave all stay exactly as they are.
  Future<int> pruneHistoricalPendingReasons() {
    return StoreWriteLock.run(_pruneHistoricalPendingReasonsLocked);
  }

  Future<int> _pruneHistoricalPendingReasonsLocked() async {
    final moment = await loadInstallMoment();
    if (moment == null) {
      return 0;
    }
    final pending = await loadPendingReasons();
    if (pending.isEmpty) {
      return 0;
    }
    final documents = await loadDocuments();
    final byId = {for (final doc in documents) doc.id: doc};
    final kept = <String>[];
    var dropped = 0;
    for (final id in pending) {
      final doc = byId[id];
      if (doc != null && (doc.smsDateMillis ?? 0) < moment) {
        dropped++;
        continue;
      }
      kept.add(id);
    }
    if (dropped > 0) {
      await _backend.saveStringList(pendingReasonsKey, kept);
    }
    return dropped;
  }

  /// Pending balance checks, stored as one JSON object per list
  /// entry. A malformed entry is skipped, never fatal: a corrupt
  /// check must not block the Dashboard from loading the rest.
  Future<List<PendingBalanceCheck>> loadPendingBalanceChecks() async {
    final raw = await _backend.loadStringList(pendingBalanceChecksKey);
    final checks = <PendingBalanceCheck>[];
    for (final entry in raw) {
      try {
        final decoded = jsonDecode(entry);
        if (decoded is Map<String, dynamic>) {
          final check = PendingBalanceCheck.fromJson(decoded);
          if (check.id.isNotEmpty && check.accountId.isNotEmpty) {
            checks.add(check);
          }
        }
      } catch (_) {
        // Skip one bad entry; the rest still load.
      }
    }
    return checks;
  }

  Future<bool> _savePendingBalanceChecks(
    List<PendingBalanceCheck> checks,
  ) async {
    final trimmed = checks.length > maxPendingBalanceChecks
        ? checks.sublist(checks.length - maxPendingBalanceChecks)
        : checks;
    return _backend.saveStringList(
      pendingBalanceChecksKey,
      trimmed.map((c) => jsonEncode(c.toJson())).toList(),
    );
  }

  /// Enqueues a held balance check (R-116). A check with the same id
  /// is never added twice, so a retried SMS application cannot raise
  /// the banner again.
  Future<bool> enqueuePendingBalanceCheck(PendingBalanceCheck check) {
    return StoreWriteLock.run(() => _enqueuePendingBalanceCheckLocked(check));
  }

  Future<bool> _enqueuePendingBalanceCheckLocked(
    PendingBalanceCheck check,
  ) async {
    final checks = await loadPendingBalanceChecks();
    if (checks.any((c) => c.id == check.id)) {
      return true;
    }
    checks.add(check);
    return _savePendingBalanceChecks(checks);
  }

  /// Removes a held balance check: the owner ignored it, so the
  /// stated balance is dropped and must never reappear.
  Future<bool> removePendingBalanceCheck(String checkId) {
    return StoreWriteLock.run(() => _removePendingBalanceCheckLocked(checkId));
  }

  Future<bool> _removePendingBalanceCheckLocked(String checkId) async {
    final checks = await loadPendingBalanceChecks();
    final before = checks.length;
    checks.removeWhere((c) => c.id == checkId);
    if (checks.length == before) {
      return true;
    }
    return _savePendingBalanceChecks(checks);
  }

  /// Pending balance checks, resolved against the accounts at
  /// display time (R-116): only checks whose account still exists,
  /// in enqueue order. A check for a deleted account is skipped,
  /// never shown.
  Future<List<PendingBalanceCheck>> pendingBalanceChecks() async {
    final checks = await loadPendingBalanceChecks();
    if (checks.isEmpty) {
      return [];
    }
    final accounts = await loadAccounts();
    final byId = {for (final a in accounts) a.id: a};
    final documents = await loadDocuments();
    // A check a newer SMS has overtaken is stale (audit F-08):
    // it is never shown, because accepting it would drag the
    // balance back to an old stated value. It stays stored
    // until accept/ignore drops it, but no surface offers it.
    return checks.where((c) {
      final account = byId[c.accountId];
      if (account == null) return false;
      return c.smsDateMillis >= newestAppliedSmsMillis(account, documents);
    }).toList();
  }

  /// Accepts a held balance check (R-116): writes the adjustment
  /// document the SMS would have written, refreshes the account's
  /// cached balance to the stated balance, and removes the check.
  /// When a later SMS already adjusted the ledger to this balance,
  /// the check is moot and is just dropped. Runs through the same
  /// serialising queue as the SMS path, so an accepted check racing
  /// a live SMS application cannot lose the other's write.
  Future<bool> acceptPendingBalanceCheck(String checkId) {
    return StoreWriteLock.run(() => _acceptPendingBalanceCheckLocked(checkId));
  }

  Future<bool> _acceptPendingBalanceCheckLocked(String checkId) async {
    final checks = await loadPendingBalanceChecks();
    final index = checks.indexWhere((c) => c.id == checkId);
    if (index < 0) {
      return false;
    }
    final check = checks[index];
    final accounts = await loadAccounts();
    if (!accounts.any((a) => a.id == check.accountId)) {
      // The account is gone: the check is moot. Drop it without
      // writing an adjustment for an account that no longer exists.
      checks.removeAt(index);
      await _savePendingBalanceChecks(checks);
      return true;
    }
    final documents = await loadDocuments();
    final account = accounts.firstWhere((a) => a.id == check.accountId);
    // Stale held balance (audit F-08): a newer SMS has moved
    // the ledger since this balance was stated. Applying the
    // held value now would adjustment-erase that newer
    // transaction, so the check is dropped unapplied — the
    // newer bank statement already superseded it.
    if (check.smsDateMillis < newestAppliedSmsMillis(account, documents)) {
      checks.removeAt(index);
      await _savePendingBalanceChecks(checks);
      return true;
    }
    final sum = balanceOf(documents, check.accountId);
    if (sum == check.statedBalanceRial) {
      checks.removeAt(index);
      return _savePendingBalanceChecks(checks);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _upsertDocById(
      documents,
      LedgerDocument(
        id: check.id,
        accountId: check.accountId,
        kind: 'adjustment',
        amountRial: check.statedBalanceRial - sum,
        statedBalanceRial: check.statedBalanceRial,
        smsDateMillis: check.smsDateMillis,
        description: 'Adjustment to stated bank balance',
        createdAtMillis: now,
      ),
    );
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      return false;
    }
    checks.removeAt(index);
    if (!await _savePendingBalanceChecks(checks)) {
      // The adjustment landed but the check removal did not: the
      // banner would reappear once, and accepting it again is a
      // no-op (the sum already equals the stated balance), so this
      // is not a data-loss path.
      return true;
    }
    final accountIndex = accounts.indexWhere((a) => a.id == check.accountId);
    if (accountIndex >= 0) {
      await _refreshAccountCache(
        accounts[accountIndex],
        check.statedBalanceRial,
      );
    }
    return true;
  }

  /// Ignores a held balance check (R-116): the stated balance is
  /// dropped and no adjustment is written. The SMS is already marked
  /// processed, so the check never reappears.
  Future<bool> ignorePendingBalanceCheck(String checkId) {
    return removePendingBalanceCheck(checkId);
  }

  Future<List<String>> _loadProcessedSms() async {
    return _backend.loadStringList(processedSmsKey);
  }

  /// Persists the processed-SMS dedup list, keeping only the newest
  /// [maxProcessedSms] hashes (C-N05).
  Future<bool> _saveProcessedSms(List<String> processed) async {
    final trimmed = processed.length > maxProcessedSms
        ? processed.sublist(processed.length - maxProcessedSms)
        : processed;
    return _backend.saveStringList(processedSmsKey, trimmed);
  }

  /// Creates the account for a confirmed bank sender, or returns the
  /// existing account when the same bank and account clue already exist
  /// (R-036: no duplicates; one bank can have several accounts when the
  /// clue differs). A matching ledger account entry is created at the
  /// same time (R-035) and the opening balance is recorded as an
  /// 'opening' document from the newest stated balance (R-037). Older
  /// transactions are never recorded.
  Future<BankAccount> createAccountFromSender({
    required String sender,
    required String bankName,
    String? clue,
    String? cardNumber,
    String? accountNumber,
    required int openingBalance,
    required int smsDateMillis,
  }) {
    return StoreWriteLock.run(
      () => _createAccountFromSenderLocked(
        sender: sender,
        bankName: bankName,
        clue: clue,
        cardNumber: cardNumber,
        accountNumber: accountNumber,
        openingBalance: openingBalance,
        smsDateMillis: smsDateMillis,
      ),
    );
  }

  Future<BankAccount> _createAccountFromSenderLocked({
    required String sender,
    required String bankName,
    String? clue,
    String? cardNumber,
    String? accountNumber,
    required int openingBalance,
    required int smsDateMillis,
  }) async {
    var existing = await findAccountByBankAndClue(bankName, clue);
    // Cross-number duplicate guard (audit F-18): a candidate
    // stating the account number of an account known by its
    // card number (or vice versa) is the SAME real account —
    // confirming it must never create a second account that
    // double-counts the balance in total assets.
    if (existing == null) {
      for (final number in [cardNumber, accountNumber]) {
        if (number == null || number.isEmpty) continue;
        existing = await findAccountByBankAndClue(bankName, number);
        if (existing != null) break;
      }
    }
    if (existing == null && (clue == null || clue.isEmpty)) {
      // Clue-less candidate (a bank that states no number):
      // when exactly one account of this bank exists it is
      // that account — creating a second would double-count.
      final sameBank =
          (await loadAccounts()).where((a) => a.bankName == bankName).toList();
      if (sameBank.length == 1) existing = sameBank.single;
    }
    if (existing != null) {
      // Learn the newly stated number onto the existing
      // account so future SMS in either form route directly.
      var learned = existing;
      if ((cardNumber ?? '').isNotEmpty && learned.cardNumber.isEmpty) {
        learned = learned.copyWith(cardNumber: cardNumber);
      }
      if ((accountNumber ?? '').isNotEmpty && learned.accountNumber.isEmpty) {
        learned = learned.copyWith(accountNumber: accountNumber);
      }
      if (!identical(learned, existing)) {
        await _updateAccountLocked(learned.copyWith(
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
        ));
        existing = learned;
      }
      // The account already exists — but a previous creation may have
      // saved the account and then failed to save its opening
      // document, leaving a balance of 0 forever. Backfill the
      // missing opening document now (its deterministic id makes the
      // retry safe); a retry of the same confirmation heals the
      // half-created account instead of returning it broken.
      await _ensureOpeningDocument(existing, smsDateMillis: smsDateMillis);
      return existing;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = accountIdForBank(bankName, clue);
    final account = BankAccount(
      id: id,
      bankName: bankName,
      cardNumber: cardNumber ?? '',
      accountNumber: accountNumber ?? '',
      iban: '',
      balanceRial: openingBalance,
      sender: sender,
      accountClue: clue ?? '',
      ledgerAccountId: 'ledger-$id',
      createdAtMillis: now,
      lastSmsDateMillis: smsDateMillis,
      updatedAtMillis: now,
      balanceUpdatedAtMillis: smsDateMillis,
    );
    final opening = LedgerDocument(
      id: openingDocIdFor(id),
      accountId: id,
      kind: 'opening',
      amountRial: openingBalance,
      statedBalanceRial: openingBalance,
      smsDateMillis: smsDateMillis,
      description: 'Opening balance from SMS',
      createdAtMillis: now,
    );
    final accounts = await loadAccounts();
    // The id already exists when the account was created on another
    // device and synced, or by a retried confirmation; linking to the
    // same account (R-036) then means returning it unchanged — after
    // backfilling a missing opening document, as above.
    if (accounts.any((a) => a.id == id)) {
      final linked = accounts.firstWhere((a) => a.id == id);
      await _ensureOpeningDocument(linked, smsDateMillis: smsDateMillis);
      return linked;
    }
    accounts.add(account);
    if (!await saveAccounts(accounts, mergeConcurrent: true)) {
      throw StateError('bank account could not be persisted');
    }
    final documents = await loadDocuments();
    _upsertDocById(documents, opening);
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      throw StateError('opening document could not be persisted');
    }
    return account;
  }

  /// Adds the opening document of [account] when it is missing.
  /// The amount restores the account's cached balance: the opening
  /// document is the difference between that balance and whatever
  /// documents already exist, so an account with no documents gets
  /// its full opening balance back, and an account whose later
  /// documents already sum to the cached balance gets a zero opening
  /// document that changes nothing. The deterministic id makes the
  /// backfill idempotent. Throws when the document cannot be
  /// persisted, so the caller can report the failure and retry.
  Future<void> _ensureOpeningDocument(
    BankAccount account, {
    required int smsDateMillis,
  }) async {
    final documents = await loadDocuments();
    final openingId = openingDocIdFor(account.id);
    if (documents.any((d) => d.id == openingId)) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _upsertDocById(
      documents,
      LedgerDocument(
        id: openingId,
        accountId: account.id,
        kind: 'opening',
        amountRial: account.balanceRial - balanceOf(documents, account.id),
        statedBalanceRial: account.balanceRial,
        smsDateMillis: account.lastSmsDateMillis ?? smsDateMillis,
        description: 'Opening balance from SMS',
        createdAtMillis: now,
      ),
    );
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      throw StateError('opening document could not be persisted');
    }
  }

  /// Finds the due-posted document an incoming bank SMS confirms
  /// (R-126): source 'due', same account, same signed amount, and
  /// the SMS arrived within [dueSmsMatchWindow] of the posting.
  /// Null when nothing matches — the SMS books normally.
  static LedgerDocument? _findDuePostedDocument(
    List<LedgerDocument> documents, {
    required String accountId,
    required int amountRial,
    required int smsDateMillis,
  }) {
    LedgerDocument? best;
    for (final doc in documents) {
      if (doc.source != 'due' ||
          doc.dueId.isEmpty ||
          doc.accountId != accountId ||
          doc.amountRial != amountRial) {
        continue;
      }
      final distance = (smsDateMillis - doc.createdAtMillis).abs();
      if (distance <= dueSmsMatchWindow.inMilliseconds &&
          (best == null ||
              distance < (smsDateMillis - best.createdAtMillis).abs())) {
        best = doc;
      }
    }
    return best;
  }

  /// Refreshes an account's cached balance from the documents (the
  /// ledger sum) after a merge that added no new document. In the
  /// normal merge case the sum already equals the cached balance
  /// (mark-as-paid moved it when it posted), so the account returns
  /// unchanged. When the sum moved without the cached copy knowing
  /// (the posted document landed between the cached read and this
  /// SMS), the corrected cache is persisted through
  /// [_refreshAccountCache] — the same load-replace-save-whole-list
  /// path as every other refresh. Audit F-01: this used to call
  /// `saveAccounts([updated])` unawaited, and because saveAccounts
  /// replaces the WHOLE stored list, one due-matched SMS deleted
  /// every other account from local storage (and dropped this
  /// account's holder name). Never save a partial account list.
  Future<BankAccount> _withRefreshedBalance(
    List<LedgerDocument> documents,
    BankAccount account,
  ) {
    return _refreshAccountCache(account, balanceOf(documents, account.id));
  }

  /// Applies one bank SMS to an account. Reliability contract:
  ///
  /// - OTP and advertising messages are ignored and never create a
  ///   transaction or an account.
  /// - A message already processed (same date and body, whatever
  ///   sender form delivered it — audit F-05) is
  ///   skipped, so a re-scan never records a transaction twice.
  /// - A message strictly older than the newest SMS already applied to
  ///   this account ([BankAccount.lastSmsDateMillis]) is skipped: a
  ///   late-arriving historical message must never create a stale
  ///   transaction or drag the bank-wins adjustment back to an old
  ///   balance.
  /// - The ledger documents are saved FIRST and the processed mark is
  ///   written only after the documents were persisted successfully:
  ///   a failed storage operation never marks an SMS as successfully
  ///   processed, so the message is applied again on the next scan
  ///   instead of being lost. Document ids are deterministic, so a
  ///   retried application can never create a duplicate document.
  ///
  /// A transaction document carries the signed amount; when the stated
  /// bank balance differs from the new ledger sum, an 'adjustment'
  /// document corrects the difference so the ledger sum equals the bank
  /// balance (the bank wins, R-037). Returns the account with its
  /// cached balance refreshed to the new ledger sum.
  /// Serialises SMS applications: at most one [applyBankSms] runs at
  /// a time. The application is a read-modify-write over the whole
  /// documents list and the processed-SMS list, so two concurrent
  /// applies (live incoming SMS racing a re-scan, or two live SMS
  /// arriving together) could each read the same documents and one
  /// of them would overwrite — and lose — the other's transaction.
  /// Calls are queued in arrival order; a failed application never
  /// blocks the queue. The queue is the process-wide
  /// [StoreWriteLock], not a per-instance one: the sync pull, the
  /// reason sheet and the SMS listener each hold their own
  /// [LedgerStore] over the same backend, and a per-instance
  /// queue let a pull save its stale lists over a concurrent
  /// reason edit or live SMS (audit Batch 1, item 4).

  Future<BankAccount> applyBankSms({
    required BankAccount account,
    required String sender,
    required String body,
    required int smsDateMillis,
    int? parsedAmount,
    int? statedBalance,
  }) {
    return StoreWriteLock.run(
      () => _applyBankSmsLocked(
        account: account,
        sender: sender,
        body: body,
        smsDateMillis: smsDateMillis,
        parsedAmount: parsedAmount,
        statedBalance: statedBalance,
      ),
    );
  }

  Future<BankAccount> _applyBankSmsLocked({
    required BankAccount account,
    required String sender,
    required String body,
    required int smsDateMillis,
    int? parsedAmount,
    int? statedBalance,
  }) async {
    final processed = await _loadProcessedSms();
    // Audit F-05: identity is sender-free (bank + clue + date +
    // body). The legacy sender-based mark is also honoured, so an
    // SMS processed before the upgrade is never booked twice; the
    // new mark is added alongside it, migrating the list forward.
    // [sender] is used ONLY to recompute that legacy mark/id for
    // the transition — never to decide the bank or the account.
    final hash = _smsHash(
      smsDateMillis,
      body,
      bankName: account.bankName,
      clue: account.accountClue,
    );
    final legacyHash = _legacySmsHash(sender, smsDateMillis, body);
    if (processed.contains(hash) || processed.contains(legacyHash)) {
      if (!processed.contains(hash)) {
        processed.add(hash);
        await _saveProcessedSms(processed);
      }
      return account;
    }
    // Stale-message guard: never apply anything older than the newest
    // SMS already reflected in this account's ledger. The mark below
    // keeps the skip cheap on later scans. The guard reads the
    // STORED account and the documents, not only the caller's
    // snapshot (audit F-08): a delayed older balance SMS in a
    // fresh batch, applied with a snapshot taken before a newer
    // no-balance transaction landed, used to pass this guard and
    // adjustment-erase that transaction.
    final storedAccounts = await loadAccounts();
    final storedAccount =
        storedAccounts.where((a) => a.id == account.id).firstOrNull;
    final effectiveAccount = storedAccount ?? account;
    final existingDocuments = await loadDocuments();
    final lastApplied =
        newestAppliedSmsMillis(effectiveAccount, existingDocuments);
    if (lastApplied > 0 && smsDateMillis < lastApplied) {
      processed.add(hash);
      await _saveProcessedSms(processed);
      return account;
    }
    if (isOtpOrAd(body)) {
      processed.add(hash);
      await _saveProcessedSms(processed);
      return account;
    }
    if (parsedAmount == null && statedBalance == null) {
      processed.add(hash);
      await _saveProcessedSms(processed);
      return account;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final documents = existingDocuments;
    // R-126 double-count protection: a bank SMS that matches a
    // transaction the mark-as-paid flow already posted (source 'due'
    // with a dueId, same account, same signed amount, arrived within
    // 24 hours of the posting) is LINKED into that document instead
    // of booking the money a second time. The posted document
    // already moved the balance; the SMS then only confirms it. The
    // stated balance below still applies through the normal
    // bank-wins path, and it now agrees with the ledger sum, so no
    // adjustment is written.
    if (parsedAmount != null && parsedAmount != 0) {
      final matchedDueDoc = _findDuePostedDocument(
        documents,
        accountId: account.id,
        amountRial: parsedAmount,
        smsDateMillis: smsDateMillis,
      );
      if (matchedDueDoc != null) {
        documents[documents.indexWhere(
          (d) => d.id == matchedDueDoc.id,
        )] = matchedDueDoc.copyWith(
          smsDateMillis: smsDateMillis,
          updatedAtMillis: now,
        );
        // The balance already includes the posted document; refresh
        // the cached copy and mark the SMS processed. No new
        // transaction, no second balance move.
        if (statedBalance == null ||
            statedBalance == balanceOf(documents, account.id)) {
          if (await saveDocuments(documents, mergeConcurrent: true)) {
            processed.add(hash);
            await _saveProcessedSms(processed);
            return _withRefreshedBalance(documents, account);
          }
          throw StateError('due-matched document could not be persisted');
        }
        // A stated balance also came with the SMS: fall through so
        // the normal bank-wins adjustment applies on top of the
        // linked document.
        parsedAmount = null;
      }
    }
    // R-088: a transaction document is new only when no document
    // with its deterministic id exists yet. A retried application
    // overwrites the same document and must not enqueue it again,
    // or the banner would reappear for an already-handled
    // transaction.
    final transactionId = _resolveSmsDocId(
      documents,
      newId: transactionDocId(
        smsDateMillis,
        body,
        bankName: account.bankName,
        clue: account.accountClue,
      ),
      legacyId: legacyTransactionDocId(sender, smsDateMillis, body),
      accountId: account.id,
      kind: 'transaction',
      smsDateMillis: smsDateMillis,
      amountRial: parsedAmount,
      statedBalanceRial: statedBalance,
    );
    final isNewTransaction = parsedAmount != null &&
        parsedAmount != 0 &&
        !documents.any((d) => d.id == transactionId);
    // Stamp the new/historical judgement on the document itself
    // (audit F-19) so it syncs: Windows counts the phone's
    // pendings from the stamp, not from its own install moment.
    // Record the moment first if absent (derived from the
    // oldest account, R-248): an SMS applied by the first
    // historical scan must stamp historical, never new.
    final installMoment = await _recordInstallMomentIfAbsentLocked();
    final reasonRequested = smsDateMillis >= installMoment;
    if (parsedAmount != null && parsedAmount != 0) {
      // C-S01: a re-application rebuilds the document from scratch,
      // so the reason the owner already typed would be wiped with
      // it. Carry the existing reason — and its last-modified time,
      // so the reasoned copy keeps winning the sync merge — into the
      // rebuilt document.
      final existing = documents.where((d) => d.id == transactionId).toList();
      _upsertDocById(
        documents,
        LedgerDocument(
          id: transactionId,
          accountId: account.id,
          kind: 'transaction',
          amountRial: parsedAmount,
          statedBalanceRial: statedBalance,
          smsDateMillis: smsDateMillis,
          description: 'Bank SMS',
          createdAtMillis: now,
          updatedAtMillis:
              existing.isEmpty ? now : existing.first.updatedAtMillis,
          reason: existing.isEmpty ? '' : existing.first.reason,
          source: existing.isEmpty ? 'sms' : existing.first.source,
          isOwnTransfer: existing.isNotEmpty && existing.first.isOwnTransfer,
          dueId: existing.isEmpty ? '' : existing.first.dueId,
          dealId: existing.isEmpty ? '' : existing.first.dealId,
          rejected: existing.isNotEmpty && existing.first.rejected,
          reasonKind: existing.isEmpty ? '' : existing.first.reasonKind,
          reasonPersonName:
              existing.isEmpty ? '' : existing.first.reasonPersonName,
          reasonPersonId: existing.isEmpty ? '' : existing.first.reasonPersonId,
          relatedTransactionId:
              existing.isEmpty ? '' : existing.first.relatedTransactionId,
          propertyId: existing.isEmpty ? '' : existing.first.propertyId,
          reasonRequested: existing.isEmpty
              ? reasonRequested
              : (existing.first.reasonRequested ?? reasonRequested),
        ),
      );
    }
    var sum = balanceOf(documents, account.id);
    final adjustmentId = _resolveSmsDocId(
      documents,
      newId: adjustmentDocId(
        smsDateMillis,
        body,
        bankName: account.bankName,
        clue: account.accountClue,
      ),
      legacyId: legacyAdjustmentDocId(sender, smsDateMillis, body),
      accountId: account.id,
      kind: 'adjustment',
      smsDateMillis: smsDateMillis,
      statedBalanceRial: statedBalance,
    );
    if (statedBalance != null && statedBalance != sum) {
      // R-116: a balance that looks wrong is held for the owner
      // instead of applied. The transaction above still lands; only
      // the adjustment waits on the Dashboard banner, where Accept
      // writes it and Ignore drops it. The check id is the
      // deterministic adjustment id, so a retried application never
      // enqueues the same check twice. The previous balance is the
      // cached balance before this SMS, not the sum after the
      // transaction above: the rule compares the stated balance
      // with what the owner saw before this message arrived.
      if (isSuspiciousBalance(
        statedBalance: statedBalance,
        previousBalance: effectiveAccount.balanceRial,
      )) {
        await enqueuePendingBalanceCheck(
          PendingBalanceCheck(
            id: await _resolvePendingCheckId(
              adjustmentId,
              legacyAdjustmentDocId(sender, smsDateMillis, body),
            ),
            accountId: account.id,
            statedBalanceRial: statedBalance,
            previousBalanceRial: effectiveAccount.balanceRial,
            smsDateMillis: smsDateMillis,
          ),
        );
      } else {
        _upsertDocById(
          documents,
          LedgerDocument(
            id: adjustmentId,
            accountId: account.id,
            kind: 'adjustment',
            amountRial: statedBalance - sum,
            statedBalanceRial: statedBalance,
            smsDateMillis: smsDateMillis,
            description: 'Adjustment to stated bank balance',
            createdAtMillis: now + 1,
          ),
        );
        sum = statedBalance;
      }
    }
    // Persist the documents before anything is marked processed: a
    // failed save leaves the SMS unmarked, so the next scan retries it
    // and the deterministic ids keep the retry a no-op when the data
    // did land despite the reported failure.
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      return account;
    }
    // R-088: enqueue the new SMS transaction for the reason banner.
    // Best-effort on purpose: the documents are already persisted
    // and the SMS must still be marked processed below, so a failed
    // enqueue only loses this banner, never the transaction. The
    // enqueue happens after the documents land, so the banner can
    // always resolve the id against the ledger; and it happens here
    // — inside applyBankSms — so every path that applies an SMS (the
    // inbox re-scan and the live listener) enqueues exactly once,
    // including SMS detected while the app was closed.
    //
    // R-248: only a transaction whose SMS arrived AFTER the app
    // was installed asks for a reason. A historical SMS (dated
    // before the install moment) still books its transaction and
    // still moves the balance — only the reason banner is skipped.
    // No install moment recorded yet means the old behaviour:
    // enqueue, so a caller that applies SMS before the first
    // launch (tests, mainly) is unaffected.
    if (isNewTransaction && reasonRequested) {
      await enqueuePendingReason(transactionId);
    }
    processed.add(hash);
    if (!await _saveProcessedSms(processed)) {
      // The documents are stored but the dedup mark failed: retrying
      // the same SMS is safe because document ids are deterministic
      // (the retried application overwrites the same rows), so this is
      // not a data-loss path.
      return _refreshAccountCache(account, sum);
    }
    return _refreshAccountCache(
      account,
      sum,
      newestAppliedSmsDate: smsDateMillis,
    );
  }

  /// Reconciles one account's stored balance to the stated balance of
  /// its newest balance-stating SMS (R-144).
  ///
  /// Stored balances can hold stale 10x values: before the R-133
  /// parser fix a Rial balance was stored undivided as Toman, and the
  /// balance only self-corrects when a new balance SMS arrives — so an
  /// account with no new SMS keeps the wrong balance. A re-scan
  /// (Check SMS) calls this for each account's newest balance SMS,
  /// re-parsed with the current parser, so the bank's latest statement
  /// wins and the stored balance is corrected.
  ///
  /// Only the balance is reconciled: no transaction is (re-)booked,
  /// the SMS is not marked processed (it already is), and no reason
  /// banner is enqueued. The adjustment document reuses the
  /// deterministic id of the SMS it comes from
  /// ([adjustmentDocId]), so re-running the reconciliation overwrites
  /// the same document instead of adding another one — and a stale
  /// 10x adjustment written by the old parser is replaced, not
  /// doubled. A suspicious balance is held as a pending check
  /// (R-116) instead of applied, exactly like the SMS path. Returns
  /// the account with its cached balance refreshed, or the unchanged
  /// account when there is nothing to correct. Runs through the same
  /// serialising queue as the SMS path.
  Future<BankAccount> reconcileBalanceToStated({
    required BankAccount account,
    required String sender,
    required String body,
    required int smsDateMillis,
    required int statedBalance,
  }) {
    return StoreWriteLock.run(
      () => _reconcileBalanceToStatedLocked(
        account: account,
        sender: sender,
        body: body,
        smsDateMillis: smsDateMillis,
        statedBalance: statedBalance,
      ),
    );
  }

  Future<BankAccount> _reconcileBalanceToStatedLocked({
    required BankAccount account,
    required String sender,
    required String body,
    required int smsDateMillis,
    required int statedBalance,
  }) async {
    final documents = await loadDocuments();
    final storedAccounts = await loadAccounts();
    final storedAccount =
        storedAccounts.where((a) => a.id == account.id).firstOrNull ?? account;
    // Date guard (audit F-08): a stated balance older than the
    // newest SMS already reflected in the ledger must never
    // drag the balance backwards over newer transactions. The
    // newest balance SMS itself (equal date) still reconciles —
    // that is the R-144 stale-10x correction this exists for.
    if (smsDateMillis < newestAppliedSmsMillis(storedAccount, documents)) {
      return storedAccount;
    }
    final sum = balanceOf(documents, account.id);
    if (statedBalance == sum) {
      return account;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (isSuspiciousBalance(
      statedBalance: statedBalance,
      previousBalance: storedAccount.balanceRial,
    )) {
      await enqueuePendingBalanceCheck(
        PendingBalanceCheck(
          id: _resolveSmsDocId(
            documents,
            newId: adjustmentDocId(
              smsDateMillis,
              body,
              bankName: account.bankName,
              clue: account.accountClue,
            ),
            legacyId: legacyAdjustmentDocId(sender, smsDateMillis, body),
            accountId: account.id,
            kind: 'adjustment',
            smsDateMillis: smsDateMillis,
            statedBalanceRial: statedBalance,
          ),
          accountId: account.id,
          statedBalanceRial: statedBalance,
          previousBalanceRial: storedAccount.balanceRial,
          smsDateMillis: smsDateMillis,
        ),
      );
      return storedAccount;
    }
    // The adjustment reuses the deterministic id of the SMS it comes
    // from, so it replaces any stale adjustment written for the same
    // SMS — for example a 10x value from the pre-R-133 parser. The
    // new amount is therefore computed against the sum of the other
    // documents, not the total: the replaced adjustment's amount must
    // not be subtracted twice.
    final id = _resolveSmsDocId(
      documents,
      newId: adjustmentDocId(
        smsDateMillis,
        body,
        bankName: account.bankName,
        clue: account.accountClue,
      ),
      legacyId: legacyAdjustmentDocId(sender, smsDateMillis, body),
      accountId: account.id,
      kind: 'adjustment',
      smsDateMillis: smsDateMillis,
      statedBalanceRial: statedBalance,
    );
    var base = sum;
    for (final doc in documents) {
      if (doc.id == id &&
          doc.accountId == account.id &&
          doc.kind == 'adjustment') {
        base -= doc.amountRial;
      }
    }
    _upsertDocById(
      documents,
      LedgerDocument(
        id: id,
        accountId: account.id,
        kind: 'adjustment',
        amountRial: statedBalance - base,
        statedBalanceRial: statedBalance,
        smsDateMillis: smsDateMillis,
        description: 'Adjustment to stated bank balance',
        createdAtMillis: now + 1,
      ),
    );
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      return account;
    }
    return _refreshAccountCache(
      account,
      statedBalance,
      newestAppliedSmsDate: smsDateMillis,
    );
  }

  /// Records a transaction the owner entered by hand (R-089).
  ///
  /// [amountRial] is signed: positive is money in, negative is money
  /// out. [reason] is the free-text reason (R-088), '' when none was
  /// given. The entry is a plain 'transaction' document with source
  /// 'manual', so it shows in history and in the monthly report like
  /// any SMS transaction — and it moves the ledger sum, and therefore
  /// the displayed balance, immediately (D-087). There is no
  /// adjustment document: a manual entry carries no bank-stated
  /// balance, so there is nothing to reconcile against. When a later
  /// SMS states a different bank balance, the SMS path still wins via
  /// its adjustment document; the manual entry stays visible in
  /// history and in the report.
  ///
  /// The write runs through the same serialising queue as the SMS
  /// path, so a manual entry racing a live SMS application cannot
  /// lose the other one's transaction. A zero amount is rejected: a
  /// zero document would be a history row that changes nothing.
  ///
  /// Kept deliberately (R-357): no UI calls this today, but it is
  /// the documented manual-entry capability (R-089) with its own
  /// doc-id form the server validates (doc-manual-...). Removing
  /// a documented capability is an owner product decision, not
  /// dead-code cleanup.
  Future<BankAccount> addManualTransaction({
    required BankAccount account,
    required int amountRial,
    required String reason,
    bool isOwnTransfer = false,
  }) {
    return StoreWriteLock.run(
      () => _addManualTransactionLocked(
        account: account,
        amountRial: amountRial,
        reason: reason,
        isOwnTransfer: isOwnTransfer,
      ),
    );
  }

  Future<BankAccount> _addManualTransactionLocked({
    required BankAccount account,
    required int amountRial,
    required String reason,
    bool isOwnTransfer = false,
  }) async {
    if (amountRial == 0) {
      throw ArgumentError('amountRial must not be zero');
    }
    // C-N04: the manual-entry reason carries the same 200-character
    // cap as the SMS reason path (setDocumentReason).
    final cappedReason = String.fromCharCodes(reason.trim().runes.take(200));
    final now = DateTime.now().millisecondsSinceEpoch;
    // C-S02: the id hashes the account, the creation millisecond, the
    // amount, the reason AND a random component, so two identical
    // manual entries in the same millisecond — or the same entry
    // with a different reason — can never collide and silently
    // overwrite each other. The format stays doc-manual-<16 hex>.
    final randomPart = math.Random.secure().nextInt(1 << 32).toRadixString(16);
    final document = LedgerDocument(
      id: 'doc-manual-${_stableHash('${account.id}|$now|$amountRial|$cappedReason|$randomPart')}',
      accountId: account.id,
      kind: 'transaction',
      amountRial: amountRial,
      statedBalanceRial: null,
      smsDateMillis: null,
      description: 'Manual transaction',
      createdAtMillis: now,
      reason: cappedReason,
      source: 'manual',
      isOwnTransfer: isOwnTransfer,
    );
    final documents = await loadDocuments();
    _upsertDocById(documents, document);
    if (!await saveDocuments(documents, mergeConcurrent: true)) {
      throw StateError('manual transaction could not be persisted');
    }
    return _refreshAccountCache(account, balanceOf(documents, account.id));
  }

  /// Replaces the document with the same id, or appends when the id is
  /// new. Deterministic ids make a retried SMS application overwrite
  /// the same document instead of adding a second copy, so retries and
  /// multi-device sync can never double-count a transaction.
  static void _upsertDocById(
    List<LedgerDocument> documents,
    LedgerDocument document,
  ) {
    final index = documents.indexWhere((d) => d.id == document.id);
    if (index >= 0) {
      documents[index] = document;
    } else {
      documents.add(document);
    }
  }

  /// Updates the account's cached ledger sum and, when an SMS was
  /// actually applied, its newest-applied-SMS marker.
  ///
  /// The refreshed row is built from the STORED account, freshly
  /// read, never from the caller's possibly stale snapshot, and
  /// only the balance (and SMS marker) change: holder name, expiry,
  /// low-balance threshold and every other field survive exactly
  /// as stored. Audit F-02: the old hand rebuild omitted those
  /// three fields, so every SMS/manual/reconcile refresh reset
  /// them locally and the next upload wiped them on the server.
  /// The whole freshly read list is saved back awaited, so no
  /// other account can be dropped (audit F-01) and the write
  /// cannot land after a later legitimate save. Callers already
  /// hold the StoreWriteLock; this must not take it again.
  Future<BankAccount> _refreshAccountCache(
    BankAccount account,
    int sum, {
    int? newestAppliedSmsDate,
  }) async {
    final accounts = await loadAccounts();
    final index = accounts.indexWhere((a) => a.id == account.id);
    // The stored row is the truth for every field except the two
    // this refresh owns. An account the store does not know (a
    // snapshot of a since-deleted row) is refreshed in memory only:
    // saving it would resurrect a deleted account.
    final stored = index >= 0 ? accounts[index] : account;
    final currentLast = stored.lastSmsDateMillis ?? 0;
    final nextLast =
        newestAppliedSmsDate != null && newestAppliedSmsDate > currentLast
            ? newestAppliedSmsDate
            : currentLast;
    if (sum == stored.balanceRial && nextLast == currentLast) {
      return stored;
    }
    // Balance-as-of clock (audit F-17): an SMS-driven move is
    // as of the SMS date; any other move (manual, opening,
    // adjustment, reconcile) is as of now. The clock only ever
    // advances, so a stale refresh cannot make a newer balance
    // look old to the sync merge.
    final balanceClock = newestAppliedSmsDate != null &&
            newestAppliedSmsDate > stored.balanceClockMillis
        ? newestAppliedSmsDate
        : (sum != stored.balanceRial
            ? DateTime.now().millisecondsSinceEpoch
            : stored.balanceClockMillis);
    // A balance refresh is not a details edit: the sync timestamp
    // stays untouched so caches never look like changes (R-026) —
    // withCachedBalanceRial carries it, and everything else, over.
    final updated = stored.withCachedBalanceRial(
      sum,
      lastSmsDateMillis: nextLast > 0 ? nextLast : stored.lastSmsDateMillis,
      balanceUpdatedAtMillis: balanceClock > stored.balanceClockMillis
          ? balanceClock
          : stored.balanceUpdatedAtMillis,
    );
    if (index >= 0) {
      accounts[index] = updated;
      // Awaited on purpose. A failed write only leaves the cached
      // balance stale — the documents are already persisted and
      // the next refresh recomputes the cache from them — so it
      // is not thrown into the SMS path.
      await saveAccounts(accounts, mergeConcurrent: true);
    }
    return updated;
  }
}
