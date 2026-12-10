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
/// - The `package:material_ui/material_ui.dart` import is removed. It
///   was only used for the `characters` extension in
///   [bankAvatarInitial]; the first character is now taken from the
///   string's first rune instead, which is identical for Persian and
///   Latin initials (the only inputs this function ever sees).
/// - No money DISPLAY code lives here: display in Toman (truncating
///   toward zero) lives in `lib/ui/paradise_format.dart`. This file is
///   storage only.
library;

/// The avatar letter for a bank display name. In Persian mode every
/// bank name starts with "بانک", so the first letter is always "ب"
/// and every card looks identical (U-M5). Use the first letter of the
/// distinctive word instead: "بانک تجارت" -> "ت", "Tejarat" -> "T".
String bankAvatarInitial(String displayName) {
  final words = displayName.trim().split(RegExp(r'\s+'));
  final distinctive = words.length > 1 && words.first == 'بانک'
      ? words[1]
      : words.first;
  // First rune, not first UTF-16 code unit: identical to Locket's
  // `characters.first` for Persian/Latin initials, with no dependency
  // on package:characters (which Locket reached via material_ui).
  return distinctive.isNotEmpty
      ? String.fromCharCode(distinctive.runes.first)
      : '?';
}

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
    };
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

class OtherAsset {
  OtherAsset({
    required this.kind,
    required this.name,
    required this.amount,
    this.id = '',
    this.updatedAtMillis = 0,
    this.symbol = '',
    this.unit = '',
    this.rateKey = '',
    this.purchasePriceRial,
    this.purchaseAtMillis,
  });

  final String kind;
  final String name;
  final double amount;

  /// Stable row id used by synchronization (R-026). Legacy rows saved
  /// without an id get one backfilled on load, so the field is never
  /// empty after a load/save round trip.
  final String id;

  /// Last local modification time, the ordering key for last-write-
  /// wins conflict resolution during synchronization.
  final int updatedAtMillis;

  /// The asset's symbol for kinds that have one: 'USD' for fiat
  /// currency, 'BTC'/'SOL' for crypto, '' for plain cash and gold
  /// (R-132). Legacy rows get a value inferred from their name on
  /// load (see [fromLegacyJson]) so old data prices itself the same
  /// way new data does.
  final String symbol;

  /// The measuring unit: 'toman' (plain cash), 'gram' (gold),
  /// 'coin', 'fiat', 'crypto'. Empty on legacy rows and derived from
  /// [kind] by [unitOrNull]; new rows always store it explicitly.
  /// NOTE: 'toman' here is a denomination LABEL for plain cash, not a
  /// stored money amount — the purchase price itself is stored in Rial
  /// ([purchasePriceRial]). Display converts Rial to Toman.
  final String unit;

  /// Which rate prices this asset: 'gold', 'dollar', 'emami',
  /// 'bahar', 'half', 'quarter', 'btc', 'sol', or '' for plain cash
  /// (R-112: the link is a chosen field, never guessed from the
  /// name at display time). Legacy rows get it inferred on load.
  final String rateKey;

  /// Optional purchase price in Rial for the profit/loss figure
  /// (R-132). Null = unknown: no P/L is shown, never a fake 0.
  final int? purchasePriceRial;

  /// When it was purchased, epoch millis. Null = unknown.
  final int? purchaseAtMillis;

  factory OtherAsset.fromJson(Map<String, dynamic> json) {
    return OtherAsset.fromLegacyJson(
      kind: json['kind'] as String? ?? 'cash',
      name: json['name'] as String? ?? '',
      amount: (json['amount'] as num?)?.toDouble() ?? 0,
      id: json['id'] as String? ?? '',
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
      symbol: json['symbol'] as String?,
      unit: json['unit'] as String?,
      rateKey: json['rateKey'] as String?,
      // LEGACY MIGRATION (one-time): Locket stored `purchasePriceToman`;
      // multiply by 10 to become Rial. `purchasePriceRial` wins when
      // both keys are present.
      purchasePriceRial: _rialFromJsonNullable(
        json,
        'purchasePriceRial',
        'purchasePriceToman',
      ),
      purchaseAtMillis: (json['purchaseAtMillis'] as num?)?.toInt(),
    );
  }

  /// The single load path for stored rows, legacy and new (the lazy
  /// migration, R-132): a row saved before the Phase 2 fields existed
  /// carries no symbol/unit/rateKey, so they are derived here by rule
  /// from the legacy [kind] and [name] — never guessed at display
  /// time. New rows carry the fields and pass them through. A legacy
  /// crypto row whose name names no known symbol keeps an empty
  /// symbol and rateKey: it shows "no rate" until the owner picks the
  /// symbol once in the edit sheet.
  factory OtherAsset.fromLegacyJson({
    required String kind,
    required String name,
    required double amount,
    required String id,
    required int updatedAtMillis,
    String? symbol,
    String? unit,
    String? rateKey,
    int? purchasePriceRial,
    int? purchaseAtMillis,
  }) {
    var resolvedSymbol = symbol ?? '';
    var resolvedUnit = unit ?? '';
    var resolvedRateKey = rateKey ?? '';
    if (rateKey == null || unit == null) {
      switch (kind) {
        case 'cash':
          resolvedUnit = resolvedUnit.isNotEmpty ? resolvedUnit : 'toman';
          resolvedRateKey = resolvedRateKey.isNotEmpty ? resolvedRateKey : '';
          break;
        case 'dollar':
          resolvedUnit = resolvedUnit.isNotEmpty ? resolvedUnit : 'fiat';
          resolvedSymbol = resolvedSymbol.isNotEmpty ? resolvedSymbol : 'USD';
          resolvedRateKey = resolvedRateKey.isNotEmpty
              ? resolvedRateKey
              : 'dollar';
          break;
        case 'gold':
          resolvedUnit = resolvedUnit.isNotEmpty ? resolvedUnit : 'gram';
          resolvedRateKey = resolvedRateKey.isNotEmpty
              ? resolvedRateKey
              : 'gold';
          break;
        case 'cryptocurrency':
          resolvedUnit = resolvedUnit.isNotEmpty ? resolvedUnit : 'crypto';
          if (resolvedSymbol.isEmpty) {
            resolvedSymbol = inferCryptoSymbol(name);
          }
          resolvedRateKey = resolvedRateKey.isNotEmpty
              ? resolvedRateKey
              : cryptoRateKeyForSymbol(resolvedSymbol);
          break;
      }
    }
    return OtherAsset(
      kind: kind,
      name: name,
      amount: amount,
      id: id,
      updatedAtMillis: updatedAtMillis,
      symbol: resolvedSymbol,
      unit: resolvedUnit,
      rateKey: resolvedRateKey,
      purchasePriceRial: purchasePriceRial,
      purchaseAtMillis: purchaseAtMillis,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'kind': kind,
      'name': name,
      'amount': amount,
      'id': id,
      'updatedAtMillis': updatedAtMillis,
      'symbol': symbol,
      'unit': unit,
      'rateKey': rateKey,
      if (purchasePriceRial != null) 'purchasePriceRial': purchasePriceRial,
      if (purchaseAtMillis != null) 'purchaseAtMillis': purchaseAtMillis,
    };
  }

  OtherAsset copyWith({
    String? kind,
    String? name,
    double? amount,
    String? id,
    int? updatedAtMillis,
    String? symbol,
    String? unit,
    String? rateKey,
    int? purchasePriceRial,
    bool clearPurchasePrice = false,
    int? purchaseAtMillis,
    bool clearPurchaseAt = false,
  }) {
    return OtherAsset(
      kind: kind ?? this.kind,
      name: name ?? this.name,
      amount: amount ?? this.amount,
      id: id ?? this.id,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
      symbol: symbol ?? this.symbol,
      unit: unit ?? this.unit,
      rateKey: rateKey ?? this.rateKey,
      purchasePriceRial: clearPurchasePrice
          ? null
          : (purchasePriceRial ?? this.purchasePriceRial),
      purchaseAtMillis: clearPurchaseAt
          ? null
          : (purchaseAtMillis ?? this.purchaseAtMillis),
    );
  }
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
