/// Data models of the Accounting feature.
///
/// SOURCE: Locket SMS Engine v0.15.0, `dart/accounting/accounting_models.dart`
/// (2026-12-09). Logic below is preserved verbatim from Locket EXCEPT for
/// the changes listed under PARADISE CHANGES.
///
/// PARADISE CHANGES (binding, see the Rial note in
/// `lib/sms/sms_parser.dart`):
/// - Money is stored as integer RIAL everywhere (1 Toman = 10 Rial).
///   Locket stored Toman. Renamed: `balanceToman` -> `balanceRial`,
///   `lowBalanceThresholdToman` -> `lowBalanceThresholdRial`,
///   `purchasePriceToman` -> `purchasePriceRial`,
///   `defaultLowBalanceThresholdToman` ->
///   `defaultLowBalanceThresholdRial` (1,000,000 Toman -> 10,000,000 Rial).
///   There is NO division anywhere in this file: a Rial value that is
///   not a whole number of Tomans keeps its exact remainder.
/// - `toJson` writes Rial keys only. `fromJson` still accepts the legacy
///   Locket `*Toman` keys and multiplies them by 10 — a one-time
///   migration for rows written by Locket, clearly marked below.
/// - No money DISPLAY code lives here: display in Toman (truncating
///   toward zero) lives in `lib/ui/paradise_format.dart`. This file is
///   storage only.
/// - The bank avatar-initial helper is gone (R-254): no letter badge
///   exists anywhere any more; the bank name in text is the identifier.
library;

/// A bank account stored locally. Accounts are created only through SMS
/// detection, never by hand (R-033). [balanceRial] is a cached copy of
/// the ledger sum for display only: it is never written directly and is
/// updated only by the ledger functions in ledger_store.dart (R-032).
/// [expiry] is the card expiry date in MM/YY form and lives with the
/// account details. The CVV2 is deliberately NOT a field here: it is a
/// secret and lives only in the secure vault through [CvvStore] (R-063),
/// never in this JSON.
class BankAccount {
  BankAccount({
    required this.bankName,
    required this.cardNumber,
    required this.accountNumber,
    required this.iban,
    required this.balanceRial,
    this.holderName = '',
    this.expiry = '',
    this.id = '',
    this.sender = '',
    this.accountClue = '',
    this.ledgerAccountId = '',
    this.createdAtMillis = 0,
    this.lastSmsDateMillis,
    this.updatedAtMillis = 0,
    this.lowBalanceThresholdRial,
    this.balanceUpdatedAtMillis = 0,
  });

  final String bankName;
  final String cardNumber;
  final String accountNumber;
  final String iban;
  final int balanceRial;

  /// Account holder name (old R-072): the label is "account holder
  /// name", not "account name". Empty when never entered; editable
  /// from the account detail page (old R-068) and synced to the
  /// server as holder_name (migration 20261210000006).
  final String holderName;

  /// Card expiry date as MM/YY, empty when not entered. Stored in
  /// Latin digits; displayed localized like every other number (R-064).
  final String expiry;
  final String id;
  final String sender;
  final String accountClue;
  final String ledgerAccountId;
  final int createdAtMillis;

  /// Last local modification of the account details, the ordering key
  /// for last-write-wins synchronization merges (R-026). The balance
  /// is not part of this: it is the ledger sum and only the ledger
  /// moves it, per account, never as an edited field.
  final int updatedAtMillis;

  /// The newest SMS date that has actually been applied to this
  /// account's ledger. Messages strictly older than this are skipped
  /// (a late-arriving historical message must never create a stale
  /// transaction or drag the bank-wins adjustment back to an old
  /// balance). Null when no SMS has been applied yet.
  final int? lastSmsDateMillis;

  /// Per-card low-balance threshold in Rial (R-111/R-128, D-143):
  /// the low-balance notification (Phase 3) fires once when the
  /// balance drops under it and re-arms only after the balance goes
  /// back above. Null means the default threshold applies
  /// (defaultLowBalanceThresholdRial). Editable in the card details.
  final int? lowBalanceThresholdRial;

  /// When the cached balance last moved (audit F-17): the
  /// balance-as-of clock sync compares, distinct from the
  /// details-edit clock [updatedAtMillis] and from
  /// [lastSmsDateMillis] (a manual entry, opening or adjustment
  /// moves the balance without any SMS). 0 in rows written
  /// before this field existed; [balanceClockMillis] then
  /// falls back to the newest applied SMS date.
  final int balanceUpdatedAtMillis;

  /// Effective balance-as-of clock for sync merges.
  int get balanceClockMillis => balanceUpdatedAtMillis > 0
      ? balanceUpdatedAtMillis
      : (lastSmsDateMillis ?? 0);

  factory BankAccount.fromJson(Map<String, dynamic> json) {
    return BankAccount(
      bankName: json['bankName'] as String? ?? '',
      cardNumber: json['cardNumber'] as String? ?? '',
      accountNumber: json['accountNumber'] as String? ?? '',
      iban: json['iban'] as String? ?? '',
      // LEGACY MIGRATION (one-time): rows written by Locket carry
      // `balanceToman`. A Toman value is multiplied by 10 to become
      // Rial; `balanceRial` wins when both keys are present. New rows
      // write `balanceRial` only (see toJson).
      balanceRial: _rialFromJson(json, 'balanceRial', 'balanceToman'),
      holderName: json['holderName'] as String? ?? '',
      expiry: json['expiry'] as String? ?? '',
      id: json['id'] as String? ?? '',
      sender: json['sender'] as String? ?? '',
      accountClue: json['accountClue'] as String? ?? '',
      ledgerAccountId: json['ledgerAccountId'] as String? ?? '',
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      lastSmsDateMillis: (json['lastSmsDateMillis'] as num?)?.toInt(),
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
      lowBalanceThresholdRial: _rialFromJsonNullable(
        json,
        'lowBalanceThresholdRial',
        'lowBalanceThresholdToman',
      ),
      balanceUpdatedAtMillis:
          (json['balanceUpdatedAtMillis'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'bankName': bankName,
      'cardNumber': cardNumber,
      'accountNumber': accountNumber,
      'iban': iban,
      'balanceRial': balanceRial,
      'holderName': holderName,
      'expiry': expiry,
      'id': id,
      'sender': sender,
      'accountClue': accountClue,
      'ledgerAccountId': ledgerAccountId,
      'createdAtMillis': createdAtMillis,
      'updatedAtMillis': updatedAtMillis,
      if (lastSmsDateMillis != null) 'lastSmsDateMillis': lastSmsDateMillis,
      if (lowBalanceThresholdRial != null)
        'lowBalanceThresholdRial': lowBalanceThresholdRial,
      if (balanceUpdatedAtMillis > 0)
        'balanceUpdatedAtMillis': balanceUpdatedAtMillis,
    };
  }

  /// The same account with a refreshed cached ledger sum (and,
  /// optionally, a newer applied-SMS marker). Every other field —
  /// holder name, expiry, low-balance threshold, identifiers, clocks —
  /// is carried over untouched. This is the ONLY way a balance-cache
  /// refresh may rebuild an account (audit F-01/F-02): rebuilding by
  /// hand from a field list silently dropped holderName (and, in the
  /// SMS refresh, expiry and the threshold too), and the dropped
  /// values then uploaded and wiped the server copy. Ledger code
  /// only; details edits go through [copyWith], which deliberately
  /// has no balance parameter.
  BankAccount withCachedBalanceRial(
    int balanceRial, {
    int? lastSmsDateMillis,
    int? balanceUpdatedAtMillis,
  }) {
    return BankAccount(
      bankName: bankName,
      cardNumber: cardNumber,
      accountNumber: accountNumber,
      iban: iban,
      balanceRial: balanceRial,
      holderName: holderName,
      expiry: expiry,
      id: id,
      sender: sender,
      accountClue: accountClue,
      ledgerAccountId: ledgerAccountId,
      createdAtMillis: createdAtMillis,
      lastSmsDateMillis: lastSmsDateMillis ?? this.lastSmsDateMillis,
      updatedAtMillis: updatedAtMillis,
      lowBalanceThresholdRial: lowBalanceThresholdRial,
      balanceUpdatedAtMillis:
          balanceUpdatedAtMillis ?? this.balanceUpdatedAtMillis,
    );
  }

  /// Copies the account with new details. There is deliberately no
  /// balanceRial parameter: the balance is the ledger sum and can only
  /// change through the ledger functions, never through an edit.
  BankAccount copyWith({
    String? bankName,
    String? cardNumber,
    String? accountNumber,
    String? iban,
    String? holderName,
    String? expiry,
    String? id,
    String? sender,
    String? accountClue,
    String? ledgerAccountId,
    int? createdAtMillis,
    int? lastSmsDateMillis,
    int? updatedAtMillis,
    int? lowBalanceThresholdRial,
    bool clearLowBalanceThreshold = false,
    int? balanceUpdatedAtMillis,
  }) {
    return BankAccount(
      bankName: bankName ?? this.bankName,
      cardNumber: cardNumber ?? this.cardNumber,
      accountNumber: accountNumber ?? this.accountNumber,
      iban: iban ?? this.iban,
      balanceRial: balanceRial,
      holderName: holderName ?? this.holderName,
      expiry: expiry ?? this.expiry,
      id: id ?? this.id,
      sender: sender ?? this.sender,
      accountClue: accountClue ?? this.accountClue,
      ledgerAccountId: ledgerAccountId ?? this.ledgerAccountId,
      createdAtMillis: createdAtMillis ?? this.createdAtMillis,
      lastSmsDateMillis: lastSmsDateMillis ?? this.lastSmsDateMillis,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
      lowBalanceThresholdRial: clearLowBalanceThreshold
          ? null
          : (lowBalanceThresholdRial ?? this.lowBalanceThresholdRial),
      balanceUpdatedAtMillis:
          balanceUpdatedAtMillis ?? this.balanceUpdatedAtMillis,
    );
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

/// The low-balance threshold used when a card has none of its own
/// (D-143): 1,000,000 Toman = 10,000,000 Rial, editable per card in the
/// details view.
const int defaultLowBalanceThresholdRial = 10000000;

/// The threshold that applies to [account]: its own value when set,
/// otherwise the default (D-143).
int lowBalanceThresholdFor(BankAccount account) {
  return account.lowBalanceThresholdRial ?? defaultLowBalanceThresholdRial;
}

/// Best-effort symbol inference for legacy crypto rows, from the
/// free-text name (R-132 migration): 'sol'/'solana' -> SOL, 'btc'/
/// 'bitcoin' -> BTC. Anything else keeps '' — the edit sheet asks
/// the owner once. Never used for new rows (they store the symbol).
String inferCryptoSymbol(String name) {
  final lowered = name.toLowerCase();
  if (lowered.contains('sol')) {
    return 'SOL';
  }
  if (lowered.contains('btc') || lowered.contains('bitcoin')) {
    return 'BTC';
  }
  return '';
}

/// Maps a crypto symbol to its rateKey ('BTC' -> 'btc'). Unknown
/// symbols map to '' (no rate).
String cryptoRateKeyForSymbol(String symbol) {
  switch (symbol.toUpperCase()) {
    case 'BTC':
      return 'btc';
    case 'SOL':
      return 'sol';
    default:
      return '';
  }
}
