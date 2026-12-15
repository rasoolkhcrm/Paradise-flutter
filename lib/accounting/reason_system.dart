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

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/store_write_lock.dart';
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

  /// Smallest plausible amount in Toman. Below this the option
  /// is ranked last as implausible (rent at 1,000 Toman) but
  /// never hidden (audit Low, batch 11).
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
  /// 40,000 Toman — so above 50,000 Toman it sinks in ranking
  /// but stays offered (audit Low, batch 11).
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
        (obligation.needsAlert ||
            // Receivables never needsAlert (that rule is about
            // paying), so a partial repayment of money owed TO
            // the owner was never suggested (audit Low, batch
            // 11): suggest it when the receivable is overdue or
            // due within a week, same window as payables.
            (obligation.direction == 'receivable' &&
                obligation.dueDateMillis != 0 &&
                obligation.dueDateMillis <=
                    DateTime.now().millisecondsSinceEpoch +
                        7 * 24 * 60 * 60 * 1000))) {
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
      // Exact-match suggestions respect the file status (audit
      // Low, batch 11): a sold file does not receive rent, an
      // archived file receives nothing, and only an available
      // file's price is sale proceeds.
      if (file.status == 'archived') continue;
      if (file.status != 'sold' && file.monthlyRentRial == doc.amountRial) {
        add(
          ReasonKind.rentReceived,
          90,
          suggested: true,
          suggestionText: 'مبلغ برابر اجارهٔ «${file.title}» است',
          propertyId: file.id,
        );
      }
      if (file.status != 'sold' && file.rentDepositRial == doc.amountRial) {
        add(
          ReasonKind.depositReceived,
          90,
          suggested: true,
          suggestionText: 'مبلغ برابر رهن «${file.title}» است',
          propertyId: file.id,
        );
      }
      if (file.status == 'available' && file.totalPriceRial == doc.amountRial) {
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

  // Base set, ranked. Every direction-appropriate option is
  // offered; amount thresholds only move it in the ranking
  // (audit Low, batch 11).
  for (final kind in ReasonKind.values) {
    if (kind.moneyIn != null && kind.moneyIn != moneyIn) continue;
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
    // Implausible-amount penalty: below the kind's floor or
    // above its ceiling it sinks below every plausible option
    // (and below سایر) but remains tappable.
    final max = kind.maxToman;
    if (toman < kind.minToman || (max != null && toman >= max)) {
      score -= 100;
    }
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
    this.personId = '',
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

  /// Stable person identity when the picker knows it (audit
  /// F-28). Empty: identity resolves from the document's
  /// existing person (a rename keeps it), then known persons,
  /// then a deterministic id from the normalized name.
  final String personId;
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

/// Transactions naming one person as counterparty, matched by
/// stable identity first (audit F-28): a renamed person keeps
/// one history. Legacy documents without an id match by
/// normalized name.
List<LedgerDocument> transactionsForPerson(
  List<LedgerDocument> documents,
  String personName, {
  String personId = '',
}) {
  final id = personId.isNotEmpty ? personId : personIdForName(personName);
  final linked = documents
      .where((d) =>
          !d.rejected &&
          ((id.isNotEmpty && d.reasonPersonId == id) ||
              (d.reasonPersonId.isEmpty &&
                  normalizePersonName(d.reasonPersonName) ==
                      normalizePersonName(personName) &&
                  personName.trim().isNotEmpty)))
      .toList();
  linked.sort((a, b) => (a.smsDateMillis ?? a.createdAtMillis)
      .compareTo(b.smsDateMillis ?? b.createdAtMillis));
  return linked;
}

/// Normalized person-name identity key: Persian/Arabic letter
/// forms compare equal, ZWNJ and whitespace collapse, digits go
/// Latin. Two spellings of one name are one person.
String normalizePersonName(String name) {
  return normalizeDigits(name)
      .replaceAll('ي', 'ی')
      .replaceAll('ك', 'ک')
      .replaceAll('ى', 'ی')
      .replaceAll('ة', 'ه')
      .replaceAll('‌', ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
}

/// Deterministic stable person id for a name (audit F-28):
/// minted once from the normalized name, then carried on every
/// record naming that person, so a later rename — which keeps
/// the id — never splits the history. '' for an empty name.
String personIdForName(String name) {
  final normalized = normalizePersonName(name);
  if (normalized.isEmpty) return '';
  final hash = sha256.convert(utf8.encode('person|$normalized')).toString();
  return 'person-${hash.substring(0, 16)}';
}

String _stableId(String prefix, String seed) {
  final hash = sha256.convert(utf8.encode(seed)).toString();
  return '$prefix-${hash.substring(0, 16)}';
}

/// Deterministic id of the obligation a reason on [doc]
/// creates. Re-saving, double-tapping, or retrying after a
/// save failure reuses the same record instead of duplicating
/// it (audit F-28).
String createdObligationId(LedgerDocument doc, ReasonKind kind) =>
    _stableId('obl-r', 'obl|${doc.id}|${kind.id}');

/// Deterministic id of the next-rent obligation a rent reason
/// on [doc] schedules.
String rentScheduleId(LedgerDocument doc) =>
    _stableId('obl-rent', 'rent|${doc.id}');

/// Deterministic id of the deal a commission reason on [doc]
/// creates from a property file.
String createdDealId(LedgerDocument doc) =>
    _stableId('deal-r', 'deal|${doc.id}');

/// Deterministic receipt id for [doc]'s money on one deal.
String commissionReceiptId(LedgerDocument doc, String dealId) =>
    _stableId('rcpt-r', 'rcpt|${doc.id}|$dealId');

/// Recomputes an obligation's paid/remaining/status from its
/// manual settlements plus its linked transactions (R-351).
/// Legacy paid amounts with no settlement history are kept as
/// the manual base, so nothing already recorded is lost.
///
/// Direction is validated here, in the core (audit F-28): a
/// receivable settles only from money IN, a payable only from
/// money OUT. The old abs() settled either sign, so a wrongly
/// linked deposit could settle a debt. Overpayment keeps the
/// FULL settlement record and caps paidRial at the obligation
/// total; the excess derives as [Obligation.overpaidRial]
/// credit instead of vanishing.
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
  var settledTotal = manualBase;
  final records = [...manualRecords];
  for (final doc in linked) {
    if (doc.isOwnTransfer) continue;
    final directionOk = obligation.direction == 'receivable'
        ? doc.amountRial > 0
        : doc.amountRial < 0;
    if (!directionOk) continue;
    settledTotal += doc.amountRial.abs();
    records.add(SettlementRecord(
      amountRial: doc.amountRial.abs(),
      dateMillis: doc.smsDateMillis ?? doc.createdAtMillis,
      transactionId: doc.id,
    ));
  }
  final paid = settledTotal > obligation.amountRial
      ? obligation.amountRial
      : settledTotal;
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

/// Removes every entity effect of [doc] and reverses what the
/// reason created (audit F-28): the obligation settlement, the
/// deal receipt (received or paid-out), the legacy commission
/// note, a reason-created obligation/deal/rent schedule with
/// no other life of its own, the property status flip when no
/// other evidence justifies it, and the own-transfer pairing
/// on the other leg. Used on unlink/relink and on rejection,
/// so entity state never keeps money from a transaction that
/// no longer points at it.
///
/// Returns a Persian note when part of the reversal is
/// impossible (a created record other money has since settled
/// against is kept, recomputed without this transaction), or
/// null when everything reversed cleanly.
Future<String?> unlinkTransactionEffects({
  required LedgerDocument doc,
  Phase5Store? phase5,
  LedgerStore? ledger,
  List<LedgerDocument> documents = const [],
}) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  String? note;
  final kind = ReasonKind.byId(doc.reasonKind);
  final remaining = documents.where((d) => d.id != doc.id).toList();

  // Own-transfer pairing: unmark the other leg too, or it stays
  // excluded from income/expense with no pair (audit F-28).
  if (ledger != null && doc.isOwnTransfer) {
    final all = documents.isEmpty ? await ledger.loadDocuments() : documents;
    for (final other in all) {
      if (other.id == doc.id || !other.isOwnTransfer) continue;
      final paired = other.relatedTransactionId == doc.id ||
          (doc.relatedTransactionId.isNotEmpty &&
              other.id == doc.relatedTransactionId);
      if (!paired) continue;
      await ledger.setDocumentReason(
        other.id,
        '',
        isOwnTransfer: false,
        reasonKind: '',
        reasonPersonName: '',
        reasonPersonId: '',
        relatedTransactionId: '',
        propertyId: other.propertyId,
        dealId: other.dealId,
        dueId: other.dueId,
      );
    }
  }
  if (phase5 == null) return note;

  // --- Obligation effect -------------------------------------
  final obligationIds = <String>{
    if (doc.dueId.isNotEmpty) doc.dueId,
    if (kind != null) createdObligationId(doc, kind),
    rentScheduleId(doc),
  };
  final obligations = await phase5.loadObligations();
  for (final obligation in obligations) {
    if (!obligationIds.contains(obligation.id) &&
        obligation.sourceTransactionId != doc.id) {
      continue;
    }
    final createdByDoc = obligation.sourceTransactionId == doc.id ||
        (kind != null && obligation.id == createdObligationId(doc, kind)) ||
        obligation.id == rentScheduleId(doc);
    final otherLinked =
        remaining.where((d) => d.dueId == obligation.id && !d.rejected);
    final manualSettlements =
        obligation.settlements.where((s) => s.transactionId.isEmpty);
    final otherTxSettlements = obligation.settlements
        .where((s) => s.transactionId.isNotEmpty && s.transactionId != doc.id);
    if (createdByDoc &&
        otherLinked.isEmpty &&
        manualSettlements.isEmpty &&
        otherTxSettlements.isEmpty) {
      // The record exists only because of this reason: remove
      // it (to trash, syncing the delete like every delete).
      await phase5.deleteObligation(obligation, 'حذف اتصال تراکنش');
    } else {
      if (createdByDoc) {
        note = 'رکورد تعهد ساخته‌شده با این دلیل، چون پرداخت دیگری هم '
            'روی آن ثبت شده، نگه داشته شد و بدون این تراکنش دوباره محاسبه شد.';
      }
      final recomputed = recomputeObligationFromLinks(obligation, remaining);
      await phase5.upsertObligation(
        recomputed.copyWith(updatedAtMillis: now),
      );
    }
  }

  // --- Deal effect -------------------------------------------
  Deal? affectedDeal;
  if (doc.dealId.isNotEmpty || kind != null) {
    final deals = await phase5.loadDeals();
    for (final deal in deals) {
      final createdByDoc = deal.id == createdDealId(doc);
      if (deal.id != doc.dealId && !createdByDoc) continue;
      affectedDeal = deal;
      final receipts =
          deal.receipts.where((r) => r.transactionId != doc.id).toList();
      // Legacy commission-paid note lines naming this document.
      final cleanedNotes = deal.notes
          .split('\n')
          .where((line) => !line.contains(doc.id))
          .join('\n')
          .trim();
      final obligationsNow = await phase5.loadObligations();
      final dealObligations =
          obligationsNow.where((o) => o.dealId == deal.id).toList();
      if (createdByDoc && receipts.isEmpty && dealObligations.isEmpty) {
        await phase5.deleteDeal(deal, 'حذف اتصال تراکنش');
        affectedDeal = null;
      } else {
        if (createdByDoc) {
          note = 'معاملهٔ ساخته‌شده با این دلیل، چون دریافت دیگری هم '
              'روی آن ثبت شده، نگه داشته شد.';
        }
        if (receipts.length != deal.receipts.length ||
            cleanedNotes != deal.notes) {
          final updated = deal.copyWith(
            receipts: receipts,
            notes: cleanedNotes,
            updatedAtMillis: now,
          );
          await phase5.upsertDeal(updated);
          affectedDeal = updated;
        }
      }
    }
  }

  // --- Property status flip reversal -------------------------
  final propertyId = doc.propertyId.isNotEmpty
      ? doc.propertyId
      : (affectedDeal?.propertyId ?? '');
  if (propertyId.isNotEmpty && kind != null) {
    final flipKinds = {
      ReasonKind.rentReceived,
      ReasonKind.depositReceived,
      ReasonKind.commissionReceived,
      ReasonKind.propertyProceeds,
    };
    if (flipKinds.contains(kind)) {
      final files = await phase5.loadProperties();
      for (final file in files) {
        if (file.id != propertyId) continue;
        if (file.status != 'sold' && file.status != 'rented') continue;
        final otherEvidence = remaining.any((d) =>
            !d.rejected &&
            !d.isOwnTransfer &&
            d.propertyId == propertyId &&
            flipKinds.contains(ReasonKind.byId(d.reasonKind)));
        final deals = await phase5.loadDeals();
        final dealEvidence = deals.any((d) =>
            d.propertyId == propertyId &&
            (d.status == 'completed' ||
                d.receipts.any(
                    (r) => r.kind != 'paid' && r.transactionId != doc.id)));
        if (!otherEvidence && !dealEvidence) {
          await phase5.upsertProperty(
            file.copyWith(status: 'available', updatedAtMillis: now),
          );
        }
      }
    }
  }
  return note;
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
///
/// The whole pass runs under the process-wide write lock and
/// every created record carries a deterministic id (audit
/// F-28), so a double-tap queues behind itself and reuses the
/// same obligation/deal/rent schedule/receipt, and a save
/// failure mid-pass is completed — not duplicated — by saving
/// again. Direction/kind are validated in the core: a reason
/// whose money direction contradicts the transaction, or an
/// obligation of the wrong kind/direction, is refused with a
/// Persian error before anything is written.
Future<ReasonApplyResult> applyReasonSelection({
  required LedgerStore ledger,
  required LedgerDocument doc,
  required ReasonSelection selection,
  Phase5Store? phase5,
}) {
  return StoreWriteLock.run(
    () => _applyReasonSelectionLocked(
      ledger: ledger,
      doc: doc,
      selection: selection,
      phase5: phase5,
    ),
  );
}

Future<ReasonApplyResult> _applyReasonSelectionLocked({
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
  if (doc.amountRial == 0) {
    throw ArgumentError('مبلغ تراکنش صفر است و دلیل نمی‌گیرد.');
  }
  if (kind.moneyIn != null && (doc.amountRial > 0) != kind.moneyIn) {
    throw ArgumentError('جهت این تراکنش با دلیل انتخاب‌شده نمی‌خواند.');
  }
  if (kind.needsPerson && person.isEmpty) {
    throw ArgumentError('نام شخص برای این دلیل لازم است.');
  }
  if (kind == ReasonKind.other && selection.note.trim().isEmpty) {
    throw ArgumentError('دلیل را بنویسید.');
  }

  final documents = await ledger.loadDocuments();
  // The document as stored now, not the caller's snapshot: a
  // double-tap's second pass must see the first pass's links.
  final current = documents.where((d) => d.id == doc.id).firstOrNull ?? doc;

  // --- Validate selected entities before writing anything ---
  Obligation? selectedObligation;
  if (phase5 != null && selection.obligationId.isNotEmpty) {
    final obligations = await phase5.loadObligations();
    selectedObligation =
        obligations.where((o) => o.id == selection.obligationId).firstOrNull;
    if (selectedObligation == null) {
      throw ArgumentError('تعهد انتخاب‌شده پیدا نشد.');
    }
    if (kind.obligationKind != null &&
        selectedObligation.kind != kind.obligationKind) {
      throw ArgumentError('نوع تعهد انتخاب‌شده با این دلیل نمی‌خواند.');
    }
    if (selectedObligation.direction != kind.obligationDirection) {
      throw ArgumentError('جهت تعهد انتخاب‌شده با این دلیل نمی‌خواند.');
    }
  }
  Deal? selectedDeal;
  if (phase5 != null && selection.dealId.isNotEmpty) {
    final deals = await phase5.loadDeals();
    selectedDeal = deals.where((d) => d.id == selection.dealId).firstOrNull;
    if (selectedDeal == null) {
      throw ArgumentError('معاملهٔ انتخاب‌شده پیدا نشد.');
    }
  }
  if (kind == ReasonKind.fee && selection.relatedTransactionId.isNotEmpty) {
    final parent = documents
        .where((d) => d.id == selection.relatedTransactionId)
        .firstOrNull;
    if (parent == null ||
        parent.accountId != doc.accountId ||
        parent.amountRial >= 0 ||
        parent.rejected) {
      throw ArgumentError('تراکنش اصلی کارمزد معتبر نیست.');
    }
  }

  // --- Person identity ---------------------------------------
  final known = knownPersons(
    documents: documents,
    obligations: phase5 == null ? const [] : await phase5.loadObligations(),
    deals: phase5 == null ? const [] : await phase5.loadDeals(),
    properties: phase5 == null ? const [] : await phase5.loadProperties(),
  );
  final String personId;
  if (person.isEmpty) {
    personId = '';
  } else if (selection.personId.isNotEmpty) {
    personId = selection.personId;
  } else if (current.reasonPersonId.isNotEmpty &&
      current.reasonPersonName.isNotEmpty) {
    // Editing the person on the same transaction is a rename:
    // identity stays, history never splits (audit F-28).
    personId = current.reasonPersonId;
  } else {
    final match = known
        .where(
            (p) => normalizePersonName(p.name) == normalizePersonName(person))
        .firstOrNull;
    personId = match?.id ?? personIdForName(person);
  }

  // Relink: drop the old entity effects before applying the new
  // ones, unless kind and primary entities are unchanged (a
  // plain re-save, which must not churn created records).
  final sameObligation = selection.obligationId.isNotEmpty &&
      selection.obligationId == current.dueId;
  final sameDeal =
      selection.dealId.isNotEmpty && selection.dealId == current.dealId;
  final unchanged = current.reasonKind == kind.id &&
      (selection.obligationId.isEmpty || sameObligation) &&
      (selection.dealId.isEmpty || sameDeal) &&
      (selection.propertyId.isEmpty ||
          selection.propertyId == current.propertyId);
  if (!unchanged &&
      (current.reasonKind.isNotEmpty ||
          current.dueId.isNotEmpty ||
          current.dealId.isNotEmpty ||
          current.isOwnTransfer)) {
    await unlinkTransactionEffects(
      doc: current,
      phase5: phase5,
      ledger: ledger,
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
    final ok = await phase5.upsertProperty(
      file.copyWith(status: status, updatedAtMillis: now),
    );
    if (!ok) throw StateError('وضعیت فایل ذخیره نشد؛ دوباره تلاش کنید.');
  }

  // --- Obligation scenarios -------------------------------------
  final obligationKind = kind.obligationKind;
  final isRentSchedule =
      (kind == ReasonKind.rentReceived || kind == ReasonKind.rentPaid) &&
          selection.createRecord &&
          obligationId.isEmpty;
  if (phase5 != null && (obligationKind != null || isRentSchedule)) {
    if (obligationId.isNotEmpty) {
      var obligation = selectedObligation!;
      if (person.isNotEmpty && obligation.personName.isEmpty) {
        obligation = obligation.copyWith(
          personName: person,
          personId: personId,
        );
      } else if (personId.isNotEmpty && obligation.personId.isEmpty) {
        obligation = obligation.copyWith(personId: personId);
      }
      // Derived state: link first, then recompute from links.
      final linkedDocs = [
        for (final d in documents)
          if (d.id == doc.id) d.copyWith(dueId: obligationId) else d,
      ];
      final recomputed = recomputeObligationFromLinks(obligation, linkedDocs);
      final ok = await phase5.upsertObligation(
        recomputed.copyWith(updatedAtMillis: now),
      );
      if (!ok) throw StateError('تعهد ذخیره نشد؛ دوباره تلاش کنید.');
      // Cheque/installment for a deal's remaining commission:
      // settling it is also a commission receipt on the deal.
      // Over-receipt never inflates the deal total (F-28).
      if (obligation.dealId.isNotEmpty && doc.amountRial > 0) {
        dealId = obligation.dealId;
        final deals = await phase5.loadDeals();
        final deal = deals.where((d) => d.id == dealId).firstOrNull;
        if (deal != null &&
            !deal.receipts.any((r) => r.transactionId == doc.id)) {
          final okDeal = await phase5.upsertDeal(deal.copyWith(
            status: deal.status == 'draft' ? 'active' : deal.status,
            receipts: [
              ...deal.receipts,
              CommissionReceipt(
                id: commissionReceiptId(doc, deal.id),
                amountRial: amount,
                dateMillis: when,
                kind: obligation.kind,
                transactionId: doc.id,
              ),
            ],
            updatedAtMillis: now,
          ));
          if (!okDeal) {
            throw StateError('معامله ذخیره نشد؛ دوباره تلاش کنید.');
          }
        }
      }
    } else if (selection.createRecord) {
      final count = kind == ReasonKind.installmentPaid ||
              kind == ReasonKind.installmentReceived
          ? (selection.installmentCount < 1 ? 1 : selection.installmentCount)
          : 1;
      final isLoanReceived = kind == ReasonKind.loanReceived;
      final deterministicId =
          isRentSchedule ? rentScheduleId(doc) : createdObligationId(doc, kind);
      final existing = (await phase5.loadObligations())
          .where((o) => o.id == deterministicId)
          .firstOrNull;
      if (existing != null) {
        // Re-save / retry / double-tap: reuse, never duplicate.
        // A still-open rent schedule follows the edited fields;
        // anything with settlements keeps its own life and is
        // only recomputed from links.
        if (isRentSchedule && existing.settlements.isEmpty) {
          final ok = await phase5.upsertObligation(existing.copyWith(
            title: _obligationTitle(kind, person),
            amountRial: amount,
            dueDateMillis: selection.dueDateMillis ?? addJalaliMonths(when, 1),
            personName: person,
            personId: personId,
            propertyId: propertyId,
            direction: kind.obligationDirection,
            updatedAtMillis: now,
          ));
          if (!ok) throw StateError('تعهد اجاره ذخیره نشد؛ دوباره تلاش کنید.');
        } else if (!isRentSchedule) {
          obligationId = existing.id;
          final linkedDocs = [
            for (final d in documents)
              if (d.id == doc.id) d.copyWith(dueId: obligationId) else d,
          ];
          final recomputed = recomputeObligationFromLinks(existing, linkedDocs);
          final ok = await phase5.upsertObligation(
            recomputed.copyWith(updatedAtMillis: now),
          );
          if (!ok) throw StateError('تعهد ذخیره نشد؛ دوباره تلاش کنید.');
        }
      } else {
        final total = amount * count;
        final obligation = Obligation(
          id: deterministicId,
          kind: isRentSchedule ? 'debt' : obligationKind!,
          title: _obligationTitle(kind, person),
          amountRial: total,
          paidRial: isLoanReceived || isRentSchedule ? 0 : amount,
          dueDateMillis: selection.dueDateMillis ??
              (isLoanReceived || isRentSchedule || count > 1
                  // Calendar month, not a fixed +30 days (F-28):
                  // rent and installments fall due by the Jalali
                  // month they are paid in.
                  ? addJalaliMonths(when, 1)
                  : when),
          personName: person,
          personId: personId,
          dealId: dealId,
          propertyId: propertyId,
          sourceTransactionId: doc.id,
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
        final ok = await phase5.upsertObligation(obligation);
        if (!ok) throw StateError('تعهد ذخیره نشد؛ دوباره تلاش کنید.');
        // A scheduled next rent is not settled by this
        // transaction, so the transaction does not link to it
        // as its settler; the schedule links back through
        // sourceTransactionId + propertyId + person instead.
        if (!isRentSchedule) obligationId = obligation.id;
      }
    }
  }

  // --- Deal / commission scenarios ------------------------------
  if (phase5 != null &&
      (kind == ReasonKind.commissionReceived ||
          kind == ReasonKind.commissionPaid ||
          kind == ReasonKind.propertyProceeds ||
          kind == ReasonKind.propertyPayment)) {
    Deal? deal = selectedDeal;
    final file = await loadProperty(propertyId);
    if (deal == null &&
        file != null &&
        (kind == ReasonKind.commissionReceived ||
            kind == ReasonKind.commissionPaid)) {
      final deterministicId = createdDealId(doc);
      deal = (await phase5.loadDeals())
          .where((d) => d.id == deterministicId)
          .firstOrNull;
      if (deal == null) {
        deal = Deal(
          id: deterministicId,
          propertyId: file.id,
          propertyCode: file.code,
          kind: file.purpose == 'rent' ? 'rent' : 'sell',
          finalPriceRial: file.totalPriceRial ?? 0,
          totalCommissionRial:
              kind == ReasonKind.commissionReceived ? amount : 0,
          buyerName: kind == ReasonKind.commissionReceived ? person : '',
          buyerPersonId: kind == ReasonKind.commissionReceived ? personId : '',
          sellerName: file.ownerName,
          sellerPersonId: file.ownerPersonId,
          notes: selection.note.trim(),
          status: 'active',
          createdAtMillis: now,
          updatedAtMillis: now,
        );
        final ok = await phase5.upsertDeal(deal);
        if (!ok) throw StateError('معامله ذخیره نشد؛ دوباره تلاش کنید.');
      }
      dealId = deal.id;
    }
    if (deal != null) {
      propertyId = propertyId.isEmpty ? deal.propertyId : propertyId;
      if (kind == ReasonKind.commissionReceived &&
          !deal.receipts.any((r) => r.transactionId == doc.id)) {
        // Over-receipt stays visible as overReceivedCommission
        // credit; the total is never inflated to hide it (F-28).
        deal = deal.copyWith(
          status: deal.status == 'draft' ? 'active' : deal.status,
          receipts: [
            ...deal.receipts,
            CommissionReceipt(
              id: commissionReceiptId(doc, deal.id),
              amountRial: amount,
              dateMillis: when,
              kind: 'bank',
              note: selection.note.trim(),
              transactionId: doc.id,
            ),
          ],
          updatedAtMillis: now,
        );
        final ok = await phase5.upsertDeal(deal);
        if (!ok) throw StateError('معامله ذخیره نشد؛ دوباره تلاش کنید.');
      } else if (kind == ReasonKind.commissionPaid &&
          !deal.receipts
              .any((r) => r.transactionId == doc.id && r.kind == 'paid')) {
        // Paid-out commission is a real payment record linked
        // to this transaction (audit F-28), not only a note.
        // Legacy note lines naming the document are stripped.
        final cleanedNotes = deal.notes
            .split('\n')
            .where((line) => !line.contains(doc.id))
            .join('\n')
            .trim();
        deal = deal.copyWith(
          notes: cleanedNotes,
          status: deal.status == 'draft' ? 'active' : deal.status,
          receipts: [
            ...deal.receipts,
            CommissionReceipt(
              id: commissionReceiptId(doc, deal.id),
              amountRial: amount,
              dateMillis: when,
              kind: 'paid',
              note: [
                'کمیسیون پرداخت‌شده به ${person.isEmpty ? 'همکار' : person}',
                if (selection.note.trim().isNotEmpty) selection.note.trim(),
              ].join(' — '),
              transactionId: doc.id,
            ),
          ],
          updatedAtMillis: now,
        );
        final ok = await phase5.upsertDeal(deal);
        if (!ok) throw StateError('معامله ذخیره نشد؛ دوباره تلاش کنید.');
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

  // --- Own-transfer pairing -------------------------------------
  // Both legs are marked and cross-linked (audit F-28): the
  // opposite leg on another account, same amount, within three
  // days, with no other classification of its own. No pair
  // found: the single leg still marks (cash moved by hand),
  // unlinked.
  LedgerDocument? pairLeg;
  if (kind == ReasonKind.ownTransfer) {
    var bestGap = 1 << 62;
    for (final other in documents) {
      if (other.id == doc.id || other.kind != 'transaction') continue;
      if (other.accountId == doc.accountId) continue;
      if (other.amountRial != -doc.amountRial) continue;
      if (other.rejected) continue;
      if (other.dealId.isNotEmpty || other.dueId.isNotEmpty) continue;
      if (other.reasonKind.isNotEmpty &&
          other.reasonKind != ReasonKind.ownTransfer.id) {
        continue;
      }
      if (other.relatedTransactionId.isNotEmpty &&
          other.relatedTransactionId != doc.id) {
        continue;
      }
      final gap = ((other.smsDateMillis ?? other.createdAtMillis) - when).abs();
      if (gap > 3 * 24 * 60 * 60 * 1000) continue;
      if (gap < bestGap) {
        bestGap = gap;
        pairLeg = other;
      }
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
    reasonPersonId: personId,
    relatedTransactionId: kind == ReasonKind.ownTransfer
        ? (pairLeg?.id ?? '')
        : selection.relatedTransactionId,
    propertyId: propertyId,
    dealId: dealId,
    dueId: obligationId,
  );
  if (!saved) {
    throw StateError('دلیل ذخیره نشد؛ دوباره تلاش کنید.');
  }
  if (pairLeg != null) {
    await ledger.setDocumentReason(
      pairLeg.id,
      ReasonKind.ownTransfer.label,
      isOwnTransfer: true,
      reasonKind: ReasonKind.ownTransfer.id,
      reasonPersonName: '',
      reasonPersonId: '',
      relatedTransactionId: doc.id,
      propertyId: pairLeg.propertyId,
      dealId: '',
      dueId: '',
    );
  }
  await ledger.removePendingReason(doc.id);
  return ReasonApplyResult(
    dealToOpen: selection.openDealAfter ? dealToOpen : null,
    obligationId: obligationId,
    dealId: dealId,
    propertyId: propertyId,
  );
}

/// One known counterparty: stable [id] plus the newest display
/// [name] seen for it.
typedef KnownPerson = ({String id, String name});

/// Known counterparties for the person picker, by stable
/// identity (audit F-28): obligations, deal buyer/seller,
/// property owners, past reason persons. Legacy records
/// without an id mint the deterministic name id, so picking
/// the person links the same identity everywhere.
List<KnownPerson> knownPersons({
  List<LedgerDocument> documents = const [],
  List<Obligation> obligations = const [],
  List<Deal> deals = const [],
  List<PropertyFile> properties = const [],
}) {
  final byId = <String, ({String name, int updated})>{};
  void add(String id, String name, int updated) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final effectiveId = id.isNotEmpty ? id : personIdForName(trimmed);
    if (effectiveId.isEmpty) return;
    final current = byId[effectiveId];
    if (current == null || updated >= current.updated) {
      byId[effectiveId] = (name: trimmed, updated: updated);
    }
  }

  for (final d in documents) {
    add(d.reasonPersonId, d.reasonPersonName, d.updatedAtMillis);
  }
  for (final o in obligations) {
    add(o.personId, o.personName, o.updatedAtMillis);
  }
  for (final deal in deals) {
    add(deal.buyerPersonId, deal.buyerName, deal.updatedAtMillis);
    add(deal.sellerPersonId, deal.sellerName, deal.updatedAtMillis);
  }
  for (final file in properties) {
    add(file.ownerPersonId, file.ownerName, file.updatedAtMillis);
  }
  final persons = byId.entries
      .map((e) => (id: e.key, name: e.value.name))
      .toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  return persons;
}

/// Known counterparty names for the person picker.
List<String> knownPersonNames({
  List<LedgerDocument> documents = const [],
  List<Obligation> obligations = const [],
  List<Deal> deals = const [],
  List<PropertyFile> properties = const [],
}) {
  return knownPersons(
    documents: documents,
    obligations: obligations,
    deals: deals,
    properties: properties,
  ).map((p) => p.name).toList();
}

/// Journal ↔ bank-ledger reconciliation for one window (audit
/// F-28): the journal is a separate book, so its income/expense
/// totals are checked against the countable bank transactions
/// instead of silently double-counting the same money. Linked
/// entries ([JournalEntry.transactionId]) are verified against
/// their transaction; unlinked journal money and the totals
/// difference are reported, never hidden.
({
  int journalIncomeRial,
  int journalExpenseRial,
  int ledgerIncomeRial,
  int ledgerExpenseRial,
  int incomeDifferenceRial,
  int expenseDifferenceRial,
  int linkedCount,
  int unlinkedCount,
  int mismatchedLinkCount,
}) journalReconciliation(
  List<JournalEntry> entries,
  List<LedgerDocument> documents,
  int startMillis,
  int endMillis,
) {
  final journal = cashFlowReport(entries, startMillis, endMillis);
  var ledgerIncome = 0;
  var ledgerExpense = 0;
  for (final doc in documents) {
    if (!countsAsIncomeExpense(doc)) continue;
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    if (millis < startMillis || millis >= endMillis) continue;
    if (doc.amountRial > 0) {
      ledgerIncome += doc.amountRial;
    } else if (doc.amountRial < 0) {
      ledgerExpense += -doc.amountRial;
    }
  }
  final byId = {for (final d in documents) d.id: d};
  var linked = 0;
  var unlinked = 0;
  var mismatched = 0;
  for (final entry in entries) {
    if (entry.dateMillis < startMillis || entry.dateMillis >= endMillis) {
      continue;
    }
    if (entry.transactionId.isEmpty) {
      if (entry.kind == 'income' || entry.kind == 'expense') unlinked++;
      continue;
    }
    linked++;
    final doc = byId[entry.transactionId];
    final journalAmount =
        entry.kind == 'income' ? entry.totalCredits : entry.totalDebits;
    final ok = doc != null &&
        !doc.rejected &&
        doc.amountRial.abs() == journalAmount &&
        switch (entry.kind) {
          'income' => doc.amountRial > 0 && !doc.isOwnTransfer,
          'expense' => doc.amountRial < 0 && !doc.isOwnTransfer,
          'transfer' => doc.isOwnTransfer,
          _ => false,
        };
    if (!ok) mismatched++;
  }
  return (
    journalIncomeRial: journal.incomeRial,
    journalExpenseRial: journal.expenseRial,
    ledgerIncomeRial: ledgerIncome,
    ledgerExpenseRial: ledgerExpense,
    incomeDifferenceRial: journal.incomeRial - ledgerIncome,
    expenseDifferenceRial: journal.expenseRial - ledgerExpense,
    linkedCount: linked,
    unlinkedCount: unlinked,
    mismatchedLinkCount: mismatched,
  );
}
