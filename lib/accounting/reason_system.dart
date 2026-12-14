// Smart transaction-reason system (R-351).
//
// One linking model for the whole book: a bank transaction links
// to exactly one primary entity (an obligation — cheque,
// installment plan, debt or receivable — or a deal), plus the
// cross-links that are real (the deal's property file, the
// counterparty person, the parent transaction of a bank fee).
// Entity state is derived from those links: an obligation's paid
// amount, remaining amount and status are recomputed from its
// manual settlements plus its linked transactions, and a deal's
// received commission is the sum of its receipts, bank receipts
// carrying their transaction id. Unlinking or rejecting a
// transaction removes its settlement/receipt and recomputes, so
// state can never drift from the links. One transaction settles
// one entity: re-saving the same reason is idempotent and never
// double-counts.
//
// Options are direction-aware and amount-aware, ranked by
// context. Amount-awareness is ranking plus hiding only the
// clearly implausible: a fee is an option across the whole
// small-amount range (tens of Toman to about 40,000 Toman) and
// is suggested by timing/odd amounts, but it is never forced
// and never the only option — under 50,000 Toman خرید روزانه
// and the other plausible small options stay available.
library;

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';

/// Every smart-reason scenario. The [id] is what is stored on the
/// transaction (`reasonKind`); labels are Persian UI text.
enum ReasonKind {
  fee('fee', 'کارمزد', moneyIn: false),
  feeRefund('feeRefund', 'برگشت کارمزد', moneyIn: true),
  dailyPurchase('dailyPurchase', 'خرید روزانه', moneyIn: false),
  utility('utility', 'قبض و خدمات', moneyIn: false),
  officeExpense('officeExpense', 'هزینهٔ دفتر و تبلیغات', moneyIn: false),
  salaryPaid('salaryPaid', 'پرداخت حقوق و دستمزد', moneyIn: false),
  refundPaid('refundPaid', 'بازپرداخت به مشتری', moneyIn: false),
  rentPaid('rentPaid', 'پرداخت اجاره‌بها', moneyIn: false),
  depositReturned('depositReturned', 'برگشت رهن و ودیعه', moneyIn: false),
  installmentPaid('installmentPaid', 'پرداخت قسط', moneyIn: false),
  chequePaid('chequePaid', 'پرداخت چک', moneyIn: false),
  debtPaid('debtPaid', 'پرداخت بدهی', moneyIn: false),
  loanRepaid('loanRepaid', 'بازپرداخت وام', moneyIn: false),
  commissionPaid('commissionPaid', 'پرداخت کمیسیون', moneyIn: false),
  propertyPayment('propertyPayment', 'پرداخت بابت معاملهٔ ملک', moneyIn: false),
  rentReceived('rentReceived', 'دریافت اجاره‌بها', moneyIn: true),
  depositReceived('depositReceived', 'دریافت رهن و ودیعه', moneyIn: true),
  installmentReceived('installmentReceived', 'دریافت قسط', moneyIn: true),
  chequeReceived('chequeReceived', 'وصول چک دریافتی', moneyIn: true),
  debtRepaymentReceived('debtRepaymentReceived', 'دریافت طلب', moneyIn: true),
  loanReceived('loanReceived', 'دریافت وام', moneyIn: true),
  commissionReceived('commissionReceived', 'کمیسیون معامله', moneyIn: true),
  propertyProceeds('propertyProceeds', 'دریافت بابت فروش ملک', moneyIn: true),
  salaryIncome('salaryIncome', 'حقوق و درآمد ثابت', moneyIn: true),
  refundReceived('refundReceived', 'برگشت وجه', moneyIn: true),
  otherIncome('otherIncome', 'درآمد دیگر', moneyIn: true),
  ownTransfer('ownTransfer', 'انتقال بین حساب‌های خودم', moneyIn: null),
  other('other', 'سایر', moneyIn: null);

  const ReasonKind(this.id, this.label, {required this.moneyIn});

  final String id;
  final String label;

  /// True: money-in only. False: money-out only. Null: both.
  final bool? moneyIn;

  static ReasonKind? byId(String id) {
    for (final kind in values) {
      if (kind.id == id) return kind;
    }
    return null;
  }

  /// Smallest plausible amount in Toman. Below this the option is
  /// hidden as clearly implausible (rent at 1,000 Toman); at or
  /// above it the option is always offered and only ranked.
  int get minToman => switch (this) {
        ReasonKind.fee ||
        ReasonKind.feeRefund ||
        ReasonKind.dailyPurchase ||
        ReasonKind.otherIncome ||
        ReasonKind.ownTransfer ||
        ReasonKind.other =>
          0,
        ReasonKind.utility ||
        ReasonKind.officeExpense ||
        ReasonKind.refundPaid ||
        ReasonKind.refundReceived =>
          5000,
        ReasonKind.debtPaid || ReasonKind.debtRepaymentReceived => 10000,
        ReasonKind.installmentPaid ||
        ReasonKind.installmentReceived ||
        ReasonKind.chequePaid ||
        ReasonKind.chequeReceived ||
        ReasonKind.loanRepaid ||
        ReasonKind.loanReceived ||
        ReasonKind.commissionPaid ||
        ReasonKind.commissionReceived =>
          50000,
        ReasonKind.rentPaid ||
        ReasonKind.rentReceived ||
        ReasonKind.salaryPaid ||
        ReasonKind.salaryIncome =>
          500000,
        ReasonKind.depositReturned ||
        ReasonKind.depositReceived ||
        ReasonKind.propertyPayment ||
        ReasonKind.propertyProceeds =>
          1000000,
      };

  /// Largest plausible amount in Toman, null when unbounded. A
  /// bank fee lives in a range — tens of Toman to roughly
  /// 40,000 Toman — so above 50,000 Toman it stops being offered.
  int? get maxToman => switch (this) {
        ReasonKind.fee || ReasonKind.feeRefund => 50000,
        // Daily shopping and utility bills stop being plausible
        // at large amounts (a 25,000,000-Toman debit is not bread).
        ReasonKind.dailyPurchase => 2000000,
        ReasonKind.utility => 5000000,
        _ => null,
      };

  bool get needsPerson => switch (this) {
        ReasonKind.debtPaid ||
        ReasonKind.debtRepaymentReceived ||
        ReasonKind.loanReceived ||
        ReasonKind.loanRepaid =>
          true,
        _ => false,
      };

  String get personLabel => switch (this) {
        ReasonKind.debtPaid => 'بدهی به چه کسی پرداخت شد؟',
        ReasonKind.debtRepaymentReceived => 'چه کسی طلب را پرداخت کرد؟',
        ReasonKind.loanReceived => 'وام از چه کسی گرفته شد؟',
        ReasonKind.loanRepaid => 'وام به چه کسی بازپرداخت شد؟',
        ReasonKind.rentReceived => 'مستأجر',
        ReasonKind.rentPaid => 'موجر',
        ReasonKind.depositReceived ||
        ReasonKind.depositReturned =>
          'طرف قرارداد',
        ReasonKind.commissionReceived => 'پرداخت‌کنندهٔ کمیسیون',
        ReasonKind.commissionPaid => 'گیرندهٔ کمیسیون',
        ReasonKind.propertyProceeds => 'خریدار',
        ReasonKind.propertyPayment => 'فروشنده',
        ReasonKind.salaryPaid => 'گیرنده',
        ReasonKind.salaryIncome => 'پرداخت‌کننده',
        _ => 'شخص (اختیاری)',
      };

  bool get wantsPerson =>
      needsPerson ||
      switch (this) {
        ReasonKind.rentReceived ||
        ReasonKind.rentPaid ||
        ReasonKind.depositReceived ||
        ReasonKind.depositReturned ||
        ReasonKind.commissionReceived ||
        ReasonKind.commissionPaid ||
        ReasonKind.propertyProceeds ||
        ReasonKind.propertyPayment ||
        ReasonKind.salaryPaid ||
        ReasonKind.salaryIncome ||
        ReasonKind.chequePaid ||
        ReasonKind.chequeReceived ||
        ReasonKind.installmentPaid ||
        ReasonKind.installmentReceived =>
          true,
        _ => false,
      };

  bool get wantsProperty => switch (this) {
        ReasonKind.rentReceived ||
        ReasonKind.rentPaid ||
        ReasonKind.depositReceived ||
        ReasonKind.depositReturned ||
        ReasonKind.propertyProceeds ||
        ReasonKind.propertyPayment ||
        ReasonKind.commissionReceived ||
        ReasonKind.commissionPaid =>
          true,
        _ => false,
      };

  bool get wantsDeal => switch (this) {
        ReasonKind.commissionReceived ||
        ReasonKind.commissionPaid ||
        ReasonKind.propertyProceeds ||
        ReasonKind.propertyPayment =>
          true,
        _ => false,
      };

  /// Obligation kind this scenario settles/creates, null when it
  /// is not an obligation scenario.
  String? get obligationKind => switch (this) {
        ReasonKind.installmentPaid ||
        ReasonKind.installmentReceived =>
          'installment',
        ReasonKind.chequePaid || ReasonKind.chequeReceived => 'cheque',
        ReasonKind.debtPaid ||
        ReasonKind.debtRepaymentReceived ||
        ReasonKind.loanReceived ||
        ReasonKind.loanRepaid =>
          'debt',
        _ => null,
      };

  /// Direction of the obligation this scenario works on.
  String get obligationDirection => switch (this) {
        ReasonKind.installmentReceived ||
        ReasonKind.chequeReceived ||
        ReasonKind.debtRepaymentReceived =>
          'receivable',
        _ => 'payable',
      };

  /// One-line explanation of the automation, shown under the
  /// option so the owner sees what will happen before tapping.
  String get automationHint => switch (this) {
        ReasonKind.fee => 'به تراکنش قبلی وصل می‌شود',
        ReasonKind.feeRefund => 'برگشت کارمزد بانکی ثبت می‌شود',
        ReasonKind.debtPaid => 'شخص ثبت و بدهی تسویه یا ساخته می‌شود',
        ReasonKind.debtRepaymentReceived =>
          'شخص ثبت و طلب تسویه یا ساخته می‌شود',
        ReasonKind.loanReceived => 'بدهی وام با سررسید ساخته می‌شود',
        ReasonKind.loanRepaid => 'از ماندهٔ وام کم می‌شود',
        ReasonKind.commissionReceived =>
          'رسید روی معامله ثبت و فایل فروخته/اجاره‌رفته می‌شود',
        ReasonKind.commissionPaid => 'روی معامله ثبت می‌شود',
        ReasonKind.rentReceived => 'به فایل وصل و فایل اجاره‌رفته می‌شود',
        ReasonKind.depositReceived => 'به فایل وصل و فایل اجاره‌رفته می‌شود',
        ReasonKind.installmentPaid ||
        ReasonKind.installmentReceived =>
          'از ماندهٔ طرح اقساط کم می‌شود',
        ReasonKind.chequePaid ||
        ReasonKind.chequeReceived =>
          'چک تسویه یا ثبت می‌شود',
        ReasonKind.propertyProceeds => 'به فایل وصل و فایل فروخته می‌شود',
        ReasonKind.ownTransfer => 'درآمد و هزینه حساب نمی‌شود',
        _ => '',
      };
}

/// One ranked option for the sheet. [score] orders the list;
/// [suggested] marks a contextual suggestion shown first with
/// its [suggestionText]. Link ids are pre-filled when a
/// suggestion already knows its entity.
class ReasonOption {
  const ReasonOption({
    required this.kind,
    required this.score,
    this.suggested = false,
    this.suggestionText = '',
    this.obligationId = '',
    this.dealId = '',
    this.propertyId = '',
    this.relatedTransactionId = '',
    this.personName = '',
  });

  final ReasonKind kind;
  final int score;
  final bool suggested;
  final String suggestionText;
  final String obligationId;
  final String dealId;
  final String propertyId;
  final String relatedTransactionId;
  final String personName;
}

int _absToman(int amountRial) => amountRial.abs() ~/ 10;

bool _isRoundToman(int toman) => toman > 0 && toman % 5000 == 0;

/// The larger same-account transaction a small debit is most
/// likely the fee of: shortly before it (SMS timestamps are
/// minute-resolution, so same-minute counts), at least ten
/// times larger. The parent must itself be money OUT (a fee
/// accompanies a withdrawal/transfer, never a deposit — a large
/// salary deposit just before a small unrelated debit is not
/// its parent), must not itself be a fee, and must not already
/// have a fee child recorded. Null when there is no plausible
/// parent.
LedgerDocument? feeParentCandidate(
  LedgerDocument doc,
  List<LedgerDocument> documents,
) {
  if (doc.amountRial >= 0) return null;
  final feeToman = _absToman(doc.amountRial);
  if (feeToman >= 50000) return null;
  final when = doc.smsDateMillis ?? doc.createdAtMillis;
  final claimedParentIds = documents
      .where((d) =>
          d.id != doc.id &&
          d.reasonKind == ReasonKind.fee.id &&
          d.relatedTransactionId.isNotEmpty)
      .map((d) => d.relatedTransactionId)
      .toSet();
  LedgerDocument? best;
  var bestWhen = -1;
  for (final other in documents) {
    if (other.id == doc.id || other.accountId != doc.accountId) continue;
    if (other.kind != 'transaction' || other.rejected) continue;
    if (other.amountRial >= 0) continue;
    if (other.reasonKind == ReasonKind.fee.id ||
        other.reasonKind == ReasonKind.feeRefund.id) {
      continue;
    }
    if (claimedParentIds.contains(other.id)) continue;
    if (other.amountRial.abs() < doc.amountRial.abs() * 10) continue;
    final otherWhen = other.smsDateMillis ?? other.createdAtMillis;
    final gap = when - otherWhen;
    if (gap < 0 || gap > 15 * 60 * 1000) continue;
    if (otherWhen > bestWhen) {
      best = other;
      bestWhen = otherWhen;
    }
  }
  return best;
}

/// Ranked, direction- and amount-aware options for [doc].
/// Suggestions (fee parent, exact obligation/deal/rent/deposit
/// matches) come first; every plausible option stays available.
List<ReasonOption> reasonOptionsFor(
  LedgerDocument doc, {
  List<LedgerDocument> documents = const [],
  List<Obligation> obligations = const [],
  List<Deal> deals = const [],
  List<PropertyFile> properties = const [],
}) {
  final moneyIn = doc.amountRial > 0;
  final toman = _absToman(doc.amountRial);
  final options = <ReasonOption>[];

  void add(
    ReasonKind kind,
    int score, {
    bool suggested = false,
    String suggestionText = '',
    String obligationId = '',
    String dealId = '',
    String propertyId = '',
    String relatedTransactionId = '',
    String personName = '',
  }) {
    options.add(ReasonOption(
      kind: kind,
      score: score,
      suggested: suggested,
      suggestionText: suggestionText,
      obligationId: obligationId,
      dealId: dealId,
      propertyId: propertyId,
      relatedTransactionId: relatedTransactionId,
      personName: personName,
    ));
  }

  // Contextual suggestions first.
  final parent = feeParentCandidate(doc, documents);
  if (parent != null) {
    add(
      ReasonKind.fee,
      100,
      suggested: true,
      suggestionText: 'کارمزدِ تراکنش قبلی',
      relatedTransactionId: parent.id,
    );
  }
  for (final obligation in obligations) {
    if (obligation.isSettled) continue;
    final directionOk = moneyIn
        ? obligation.direction == 'receivable'
        : obligation.direction != 'receivable';
    if (!directionOk) continue;
    final kind = switch ((obligation.kind, moneyIn)) {
      ('installment', false) => ReasonKind.installmentPaid,
      ('installment', true) => ReasonKind.installmentReceived,
      ('cheque', false) => ReasonKind.chequePaid,
      ('cheque', true) => ReasonKind.chequeReceived,
      ('debt', false) => ReasonKind.debtPaid,
      ('debt', true) => ReasonKind.debtRepaymentReceived,
      _ => null,
    };
    if (kind == null) continue;
    if (obligation.remainingRial == doc.amountRial.abs()) {
      add(
        kind,
        95,
        suggested: true,
        suggestionText: 'مبلغ دقیقاً ماندهٔ «${obligation.title}» است',
        obligationId: obligation.id,
        personName: obligation.personName,
        dealId: obligation.dealId,
      );
    } else if (obligation.remainingRial > doc.amountRial.abs() &&
        obligation.needsAlert) {
      add(
        kind,
        60,
        suggested: true,
        suggestionText: 'پرداخت بخشی از «${obligation.title}»',
        obligationId: obligation.id,
        personName: obligation.personName,
        dealId: obligation.dealId,
      );
    }
  }
  if (moneyIn) {
    for (final deal in deals) {
      if (deal.status != 'active' && deal.status != 'draft') continue;
      if (deal.remainingCommissionRial == doc.amountRial &&
          deal.remainingCommissionRial > 0) {
        add(
          ReasonKind.commissionReceived,
          95,
          suggested: true,
          suggestionText:
              'مبلغ دقیقاً ماندهٔ کمیسیون معاملهٔ فایل ${deal.propertyCode} است',
          dealId: deal.id,
          propertyId: deal.propertyId,
        );
      }
    }
    for (final file in properties) {
      if (file.monthlyRentRial == doc.amountRial) {
        add(
          ReasonKind.rentReceived,
          90,
          suggested: true,
          suggestionText: 'مبلغ برابر اجارهٔ «${file.title}» است',
          propertyId: file.id,
        );
      }
      if (file.rentDepositRial == doc.amountRial) {
        add(
          ReasonKind.depositReceived,
          90,
          suggested: true,
          suggestionText: 'مبلغ برابر رهن «${file.title}» است',
          propertyId: file.id,
        );
      }
      if (file.totalPriceRial == doc.amountRial) {
        add(
          ReasonKind.propertyProceeds,
          85,
          suggested: true,
          suggestionText: 'مبلغ برابر قیمت «${file.title}» است',
          propertyId: file.id,
        );
      }
    }
  }

  // Base plausible set, ranked. Small amounts keep every
  // plausible small option; only the clearly implausible hide.
  for (final kind in ReasonKind.values) {
    if (kind.moneyIn != null && kind.moneyIn != moneyIn) continue;
    if (toman < kind.minToman) continue;
    final max = kind.maxToman;
    if (max != null && toman >= max) continue;
    if (options.any((o) => o.kind == kind && o.suggested)) continue;
    var score = switch (kind) {
      ReasonKind.dailyPurchase => 50,
      ReasonKind.fee || ReasonKind.feeRefund => 30,
      ReasonKind.utility => 35,
      ReasonKind.commissionReceived => 45,
      ReasonKind.debtPaid || ReasonKind.debtRepaymentReceived => 44,
      ReasonKind.rentReceived || ReasonKind.rentPaid => 43,
      ReasonKind.installmentPaid ||
      ReasonKind.installmentReceived ||
      ReasonKind.chequePaid ||
      ReasonKind.chequeReceived =>
        42,
      ReasonKind.ownTransfer => 20,
      ReasonKind.other => 0,
      _ => 40,
    };
    // Fee ranking by context, never forced: an odd, non-round
    // small amount (۷۰ تومان, ۱٬۰۰۰ تومان right after a transfer)
    // smells like a fee; a round ۲۰٬۰۰۰ تومان standalone reads
    // as daily shopping first, with کارمزد still offered.
    if (kind == ReasonKind.fee || kind == ReasonKind.feeRefund) {
      if (!_isRoundToman(toman)) score += 25;
      if (toman <= 2000) score += 15;
      if (toman >= 30000) score += 5;
    }
    if (kind == ReasonKind.dailyPurchase && toman < 50000) score += 10;
    add(kind, score);
  }

  options.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    return a.kind.index.compareTo(b.kind.index);
  });
  return options;
}

/// What the owner picked in the sheet.
class ReasonSelection {
  const ReasonSelection({
    required this.kind,
    this.personName = '',
    this.note = '',
    this.obligationId = '',
    this.dealId = '',
    this.propertyId = '',
    this.relatedTransactionId = '',
    this.createRecord = true,
    this.flipPropertyStatus = true,
    this.installmentCount = 1,
    this.dueDateMillis,
    this.openDealAfter = false,
  });

  final ReasonKind kind;
  final String personName;
  final String note;
  final String obligationId;
  final String dealId;
  final String propertyId;
  final String relatedTransactionId;

  /// Create the matching obligation/deal record when none was
  /// picked (debt/loan/cheque/installment/commission scenarios),
  /// or schedule the next rent obligation (rent scenarios).
  final bool createRecord;

  /// Flip the linked file to sold/rented (or back to available
  /// for a returned deposit) as the scenario implies.
  final bool flipPropertyStatus;
  final int installmentCount;
  final int? dueDateMillis;
  final bool openDealAfter;
}

class ReasonApplyResult {
  const ReasonApplyResult({
    this.dealToOpen,
    this.obligationId = '',
    this.dealId = '',
    this.propertyId = '',
  });

  final Deal? dealToOpen;
  final String obligationId;
  final String dealId;
  final String propertyId;
}

/// Transactions linked to one obligation, oldest first.
List<LedgerDocument> transactionsForObligation(
  List<LedgerDocument> documents,
  String obligationId,
) {
  final linked =
      documents.where((d) => d.dueId == obligationId && !d.rejected).toList();
  linked.sort((a, b) => (a.smsDateMillis ?? a.createdAtMillis)
      .compareTo(b.smsDateMillis ?? b.createdAtMillis));
  return linked;
}

/// Transactions linked to one deal (directly or via a receipt).
List<LedgerDocument> transactionsForDeal(
  List<LedgerDocument> documents,
  Deal deal,
) {
  final receiptTxIds =
      deal.receipts.map((r) => r.transactionId).where((id) => id.isNotEmpty);
  final linked = documents
      .where((d) =>
          !d.rejected && (d.dealId == deal.id || receiptTxIds.contains(d.id)))
      .toList();
  linked.sort((a, b) => (a.smsDateMillis ?? a.createdAtMillis)
      .compareTo(b.smsDateMillis ?? b.createdAtMillis));
  return linked;
}

/// Transactions linked to one property file.
List<LedgerDocument> transactionsForProperty(
  List<LedgerDocument> documents,
  String propertyId,
) {
  final linked = documents
      .where((d) => d.propertyId == propertyId && !d.rejected)
      .toList();
  linked.sort((a, b) => (a.smsDateMillis ?? a.createdAtMillis)
      .compareTo(b.smsDateMillis ?? b.createdAtMillis));
  return linked;
}

/// Transactions naming one person as counterparty.
List<LedgerDocument> transactionsForPerson(
  List<LedgerDocument> documents,
  String personName,
) {
  final linked = documents
      .where((d) => d.reasonPersonName == personName && !d.rejected)
      .toList();
  linked.sort((a, b) => (a.smsDateMillis ?? a.createdAtMillis)
      .compareTo(b.smsDateMillis ?? b.createdAtMillis));
  return linked;
}

/// Recomputes an obligation's paid/remaining/status from its
/// manual settlements plus its linked transactions (R-351).
/// Legacy paid amounts with no settlement history are kept as
/// the manual base, so nothing already recorded is lost.
Obligation recomputeObligationFromLinks(
  Obligation obligation,
  List<LedgerDocument> documents,
) {
  final linked = transactionsForObligation(documents, obligation.id);
  final txSettlementSum = obligation.settlements
      .where((s) => s.transactionId.isNotEmpty)
      .fold(0, (sum, s) => sum + s.amountRial);
  var manualBase = obligation.paidRial - txSettlementSum;
  if (manualBase < 0) manualBase = 0;
  final manualRecords =
      obligation.settlements.where((s) => s.transactionId.isEmpty).toList();
  var paid = manualBase;
  final records = [...manualRecords];
  for (final doc in linked) {
    final room = obligation.amountRial - paid;
    if (room <= 0) break;
    final applied = doc.amountRial.abs() > room ? room : doc.amountRial.abs();
    paid += applied;
    records.add(SettlementRecord(
      amountRial: applied,
      dateMillis: doc.smsDateMillis ?? doc.createdAtMillis,
      transactionId: doc.id,
    ));
  }
  final status = paid >= obligation.amountRial && obligation.amountRial > 0
      ? 'settled'
      : paid > 0
          ? 'partial'
          : obligation.status == 'bounced'
              ? 'bounced'
              : 'pending';
  return obligation.copyWith(
    paidRial: paid,
    status: status,
    settlements: records,
  );
}

/// Removes every entity effect of [doc] (obligation settlement,
/// deal receipt) and recomputes the entities (R-351). Used on
/// unlink/relink and on rejection, so entity state never keeps
/// money from a transaction that no longer points at it.
Future<void> unlinkTransactionEffects({
  required LedgerDocument doc,
  Phase5Store? phase5,
  List<LedgerDocument> documents = const [],
}) async {
  if (phase5 == null) return;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (doc.dueId.isNotEmpty) {
    final obligations = await phase5.loadObligations();
    final index = obligations.indexWhere((o) => o.id == doc.dueId);
    if (index >= 0) {
      final remaining = documents.where((d) => d.id != doc.id).toList();
      final recomputed =
          recomputeObligationFromLinks(obligations[index], remaining);
      await phase5.upsertObligation(
        recomputed.copyWith(updatedAtMillis: now),
      );
    }
  }
  if (doc.dealId.isNotEmpty) {
    final deals = await phase5.loadDeals();
    final index = deals.indexWhere((d) => d.id == doc.dealId);
    if (index >= 0) {
      final deal = deals[index];
      final receipts =
          deal.receipts.where((r) => r.transactionId != doc.id).toList();
      if (receipts.length != deal.receipts.length) {
        await phase5.upsertDeal(
          deal.copyWith(receipts: receipts, updatedAtMillis: now),
        );
      }
    }
  }
}

String _obligationTitle(ReasonKind kind, String personName) {
  final who = personName.isEmpty ? '' : ' $personName';
  return switch (kind) {
    ReasonKind.debtPaid => 'بدهی به$who',
    ReasonKind.debtRepaymentReceived => 'طلب از$who',
    ReasonKind.loanReceived => 'وام از$who',
    ReasonKind.loanRepaid => 'وام به$who',
    ReasonKind.installmentPaid => 'قسط$who',
    ReasonKind.installmentReceived => 'قسط دریافتی$who',
    ReasonKind.chequePaid => 'چک$who',
    ReasonKind.chequeReceived => 'چک دریافتی$who',
    ReasonKind.rentReceived => 'اجارهٔ ماه بعد$who',
    ReasonKind.rentPaid => 'اجارهٔ ماه بعد$who',
    _ => kind.label,
  };
}

/// Applies one smart-reason selection: entity automation first
/// (settle/create/link/flip), then the transaction's own reason
/// and links, then pending removal. Idempotent for the same
/// transaction + entity: re-saving never settles twice.
Future<ReasonApplyResult> applyReasonSelection({
  required LedgerStore ledger,
  required LedgerDocument doc,
  required ReasonSelection selection,
  Phase5Store? phase5,
}) async {
  final kind = selection.kind;
  final amount = doc.amountRial.abs();
  final when = doc.smsDateMillis ?? doc.createdAtMillis;
  final now = DateTime.now().millisecondsSinceEpoch;
  final person = selection.personName.trim();
  if (kind.needsPerson && person.isEmpty) {
    throw ArgumentError('نام شخص برای این دلیل لازم است.');
  }
  if (kind == ReasonKind.other && selection.note.trim().isEmpty) {
    throw ArgumentError('دلیل را بنویسید.');
  }

  final documents = await ledger.loadDocuments();
  // Relink: drop the old entity effects before applying the new
  // ones, unless the primary entity is unchanged.
  final sameObligation =
      selection.obligationId.isNotEmpty && selection.obligationId == doc.dueId;
  final sameDeal =
      selection.dealId.isNotEmpty && selection.dealId == doc.dealId;
  if ((doc.dueId.isNotEmpty && !sameObligation) ||
      (doc.dealId.isNotEmpty && !sameDeal)) {
    await unlinkTransactionEffects(
      doc: doc,
      phase5: phase5,
      documents: documents,
    );
  }

  var obligationId = selection.obligationId;
  var dealId = selection.dealId;
  var propertyId = selection.propertyId;
  Deal? dealToOpen;

  Future<PropertyFile?> loadProperty(String id) async {
    if (phase5 == null || id.isEmpty) return null;
    final files = await phase5.loadProperties();
    for (final file in files) {
      if (file.id == id) return file;
    }
    return null;
  }

  Future<void> flipProperty(String id, String status) async {
    if (phase5 == null || !selection.flipPropertyStatus) return;
    final file = await loadProperty(id);
    if (file == null || file.status == status) return;
    if (file.status == 'archived') return;
    await phase5.upsertProperty(
      file.copyWith(status: status, updatedAtMillis: now),
    );
  }

  // --- Obligation scenarios -------------------------------------
  final obligationKind = kind.obligationKind;
  final isRentSchedule =
      (kind == ReasonKind.rentReceived || kind == ReasonKind.rentPaid) &&
          selection.createRecord &&
          obligationId.isEmpty;
  if (phase5 != null && (obligationKind != null || isRentSchedule)) {
    if (obligationId.isNotEmpty) {
      final obligations = await phase5.loadObligations();
      final index = obligations.indexWhere((o) => o.id == obligationId);
      if (index >= 0) {
        var obligation = obligations[index];
        if (person.isNotEmpty && obligation.personName.isEmpty) {
          obligation = obligation.copyWith(personName: person);
        }
        // Derived state: link first, then recompute from links.
        final linkedDocs = [
          for (final d in documents)
            if (d.id == doc.id) d.copyWith(dueId: obligationId) else d,
        ];
        final recomputed = recomputeObligationFromLinks(obligation, linkedDocs);
        await phase5.upsertObligation(
          recomputed.copyWith(updatedAtMillis: now),
        );
        // Cheque/installment for a deal's remaining commission:
        // settling it is also a commission receipt on the deal.
        if (obligation.dealId.isNotEmpty && doc.amountRial > 0) {
          dealId = obligation.dealId;
          final deals = await phase5.loadDeals();
          final dealIndex = deals.indexWhere((d) => d.id == dealId);
          if (dealIndex >= 0) {
            final deal = deals[dealIndex];
            if (!deal.receipts.any((r) => r.transactionId == doc.id)) {
              final total = deal.receivedCommissionRial + amount >
                      deal.totalCommissionRial
                  ? deal.receivedCommissionRial + amount
                  : deal.totalCommissionRial;
              await phase5.upsertDeal(deal.copyWith(
                totalCommissionRial: total,
                status: deal.status == 'draft' ? 'active' : deal.status,
                receipts: [
                  ...deal.receipts,
                  CommissionReceipt(
                    id: newPhase5Id('rcpt'),
                    amountRial: amount,
                    dateMillis: when,
                    kind: obligation.kind,
                    transactionId: doc.id,
                  ),
                ],
                updatedAtMillis: now,
              ));
            }
          }
        }
      }
    } else if (selection.createRecord) {
      final count = kind == ReasonKind.installmentPaid ||
              kind == ReasonKind.installmentReceived
          ? (selection.installmentCount < 1 ? 1 : selection.installmentCount)
          : 1;
      final isLoanReceived = kind == ReasonKind.loanReceived;
      final total = amount * count;
      final obligation = Obligation(
        id: newPhase5Id('obl'),
        kind: isRentSchedule ? 'debt' : obligationKind!,
        title: _obligationTitle(kind, person),
        amountRial: total,
        paidRial: isLoanReceived || isRentSchedule ? 0 : amount,
        dueDateMillis: selection.dueDateMillis ??
            (isLoanReceived || isRentSchedule || count > 1
                ? when + 30 * 24 * 60 * 60 * 1000
                : when),
        personName: person,
        dealId: dealId,
        status: isLoanReceived || isRentSchedule
            ? 'pending'
            : count > 1
                ? 'partial'
                : 'settled',
        notes: selection.note.trim(),
        installmentCount: count > 1 ? count : 0,
        settlements: isLoanReceived || isRentSchedule
            ? const []
            : [
                SettlementRecord(
                  amountRial: amount,
                  dateMillis: when,
                  transactionId: doc.id,
                ),
              ],
        direction: kind.obligationDirection,
        createdAtMillis: now,
        updatedAtMillis: now,
      );
      await phase5.upsertObligation(obligation);
      // A scheduled next rent is not settled by this transaction,
      // so the transaction does not link to it as its settler.
      if (!isRentSchedule) obligationId = obligation.id;
    }
  }

  // --- Deal / commission scenarios ------------------------------
  if (phase5 != null &&
      (kind == ReasonKind.commissionReceived ||
          kind == ReasonKind.commissionPaid ||
          kind == ReasonKind.propertyProceeds ||
          kind == ReasonKind.propertyPayment)) {
    Deal? deal;
    if (dealId.isNotEmpty) {
      final deals = await phase5.loadDeals();
      for (final candidate in deals) {
        if (candidate.id == dealId) deal = candidate;
      }
    }
    final file = await loadProperty(propertyId);
    if (deal == null &&
        file != null &&
        (kind == ReasonKind.commissionReceived ||
            kind == ReasonKind.commissionPaid)) {
      deal = Deal(
        id: newPhase5Id('deal'),
        propertyId: file.id,
        propertyCode: file.code,
        kind: file.purpose == 'rent' ? 'rent' : 'sell',
        finalPriceRial: file.totalPriceRial ?? 0,
        totalCommissionRial: kind == ReasonKind.commissionReceived ? amount : 0,
        buyerName: kind == ReasonKind.commissionReceived ? person : '',
        sellerName: file.ownerName,
        notes: selection.note.trim(),
        status: 'active',
        createdAtMillis: now,
        updatedAtMillis: now,
      );
      await phase5.upsertDeal(deal);
      dealId = deal.id;
    }
    if (deal != null) {
      propertyId = propertyId.isEmpty ? deal.propertyId : propertyId;
      if (kind == ReasonKind.commissionReceived &&
          !deal.receipts.any((r) => r.transactionId == doc.id)) {
        final received = deal.receivedCommissionRial + amount;
        deal = deal.copyWith(
          totalCommissionRial: received > deal.totalCommissionRial
              ? received
              : deal.totalCommissionRial,
          status: deal.status == 'draft' ? 'active' : deal.status,
          receipts: [
            ...deal.receipts,
            CommissionReceipt(
              id: newPhase5Id('rcpt'),
              amountRial: amount,
              dateMillis: when,
              kind: 'bank',
              note: selection.note.trim(),
              transactionId: doc.id,
            ),
          ],
          updatedAtMillis: now,
        );
        await phase5.upsertDeal(deal);
      } else if (kind == ReasonKind.commissionPaid) {
        // Paid-out commission is recorded on the deal as a note,
        // never as a receipt: receipts are money received.
        final line =
            'کمیسیون پرداخت‌شده به ${person.isEmpty ? 'همکار' : person}';
        if (!deal.notes.contains(doc.id)) {
          deal = deal.copyWith(
            notes: [
              if (deal.notes.isNotEmpty) deal.notes,
              '$line (${doc.id})',
              if (selection.note.trim().isNotEmpty) selection.note.trim(),
            ].join('\n'),
            status: deal.status == 'draft' ? 'active' : deal.status,
            updatedAtMillis: now,
          );
          await phase5.upsertDeal(deal);
        }
      }
      dealToOpen = deal;
      final dealFile = await loadProperty(deal.propertyId);
      if (dealFile != null &&
          (kind == ReasonKind.commissionReceived ||
              kind == ReasonKind.propertyProceeds)) {
        await flipProperty(
          dealFile.id,
          deal.kind == 'rent' ? 'rented' : 'sold',
        );
      }
    }
  }

  // --- Property scenarios ---------------------------------------
  if (propertyId.isNotEmpty) {
    switch (kind) {
      case ReasonKind.rentReceived:
      case ReasonKind.depositReceived:
        await flipProperty(propertyId, 'rented');
      case ReasonKind.propertyProceeds:
        await flipProperty(propertyId, 'sold');
      case ReasonKind.depositReturned:
        await flipProperty(propertyId, 'available');
      default:
        break;
    }
  }

  // --- The transaction itself -----------------------------------
  final reasonText = switch (kind) {
    ReasonKind.other => selection.note.trim(),
    ReasonKind.fee when selection.relatedTransactionId.isNotEmpty =>
      'کارمزد تراکنش قبلی',
    _ => [
        kind.label,
        if (person.isNotEmpty) person,
        if (selection.note.trim().isNotEmpty &&
            kind != ReasonKind.commissionReceived)
          selection.note.trim(),
      ].join(' — '),
  };
  final saved = await ledger.setDocumentReason(
    doc.id,
    reasonText,
    isOwnTransfer: kind == ReasonKind.ownTransfer,
    reasonKind: kind.id,
    reasonPersonName: person,
    relatedTransactionId: selection.relatedTransactionId,
    propertyId: propertyId,
    dealId: dealId,
    dueId: obligationId,
  );
  if (!saved) {
    throw StateError('دلیل ذخیره نشد.');
  }
  await ledger.removePendingReason(doc.id);
  return ReasonApplyResult(
    dealToOpen: selection.openDealAfter ? dealToOpen : null,
    obligationId: obligationId,
    dealId: dealId,
    propertyId: propertyId,
  );
}

/// Known counterparty names for the person picker: obligations,
/// deal buyer/seller, property owners, past reason persons.
List<String> knownPersonNames({
  List<LedgerDocument> documents = const [],
  List<Obligation> obligations = const [],
  List<Deal> deals = const [],
  List<PropertyFile> properties = const [],
}) {
  final names = <String>{};
  for (final d in documents) {
    if (d.reasonPersonName.isNotEmpty) names.add(d.reasonPersonName);
  }
  for (final o in obligations) {
    if (o.personName.isNotEmpty) names.add(o.personName);
  }
  for (final deal in deals) {
    if (deal.buyerName.isNotEmpty) names.add(deal.buyerName);
    if (deal.sellerName.isNotEmpty) names.add(deal.sellerName);
  }
  for (final file in properties) {
    if (file.ownerName.isNotEmpty) names.add(file.ownerName);
  }
  final sorted = names.toList()..sort();
  return sorted;
}
