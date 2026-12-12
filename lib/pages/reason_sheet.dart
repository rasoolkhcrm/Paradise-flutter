// Shared transaction reason sheet (old R-088/R-118, R-101, R-126,
// R-102, R-128, R-154, R-179).
//
// One sheet for every place a bank SMS transaction is reviewed:
// the Bank Accounts page's unified list, the Dashboard banner and
// the Bank SMS review page. It offers a direction-aware LIST of
// reason presets first — one list for money-in, another for
// money-out — with free text only as the "Other" preset (tapping
// it opens the free-text field), plus the own-transfer chip, and
// — when the Phase 5 store is available — the classification
// links: a commission creates a draft deal with an SMS-sourced
// receipt or links to an existing deal (old R-102, R-043), and a
// cleared cheque / installment / debt links the transaction to
// that obligation — or to a newly created installment plan (old
// R-128, R-154). The owner can also reject the transaction, which
// moves it to the review page's rejected view (old R-179).
//
// Returns true when anything changed (reason, link or rejection),
// so the caller reloads its lists.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Direction-aware reason presets (R-101, R-126): the money-in
/// list and the money-out list share no entry, so the sheet never
/// offers a reason that points the wrong way. Free text is not a
/// preset here: it appears only through [otherReasonPreset].
const moneyInReasonPresets = <String>[
  'فروش ملک',
  'کمیسیون معامله',
  'دریافت اجاره‌بها',
  'بازپرداخت بدهی',
  'دریافت قسط',
];

/// Direction-aware reason presets for money-out (R-101, R-126).
const moneyOutReasonPresets = <String>[
  'خرید روزانه',
  'پرداخت اجاره‌بها',
  'پرداخت قسط',
  'پرداخت چک',
  'قبض و خدمات',
  'پرداخت بدهی',
];

/// The "Other" preset (R-101, R-126): the only way to reach the
/// free-text reason field.
const otherReasonPreset = 'سایر';

/// Shows the reason sheet for one transaction. Returns true when
/// the document changed.
Future<bool> showTransactionReasonSheet({
  required BuildContext context,
  required LedgerStore ledger,
  required LedgerDocument doc,
  Phase5Store? phase5Store,
}) async {
  // One preset list for money-in, a different one for money-out
  // (R-101, R-126); a zero amount is not money-in.
  final presets =
      doc.amountRial > 0 ? moneyInReasonPresets : moneyOutReasonPresets;
  final controller = TextEditingController(text: doc.reason);
  // A reason that is not one of the presets is free text, so the
  // sheet opens with the "Other" preset selected and the field
  // visible; a preset reason opens with that row selected.
  var showFreeText = doc.reason.isNotEmpty && !presets.contains(doc.reason);
  var ownTransfer = doc.isOwnTransfer;
  String? linkedDealId = doc.dealId.isEmpty ? null : doc.dealId;
  String? linkedDueId = doc.dueId.isEmpty ? null : doc.dueId;
  String? linkedDealLabel;
  String? linkedDueLabel;
  var rejected = false;

  if (!context.mounted) return false;
  final changed = await showParadiseSheet<bool>(
    context: context,
    title: 'دلیل تراکنش',
    child: StatefulBuilder(
      builder: (context, setSheetState) {
        Future<void> linkCommission() async {
          final store = phase5Store;
          if (store == null) return;
          final files = await store.loadProperties();
          if (!context.mounted) return;
          final picked = await _pickFile(context, files);
          if (picked == null) return;
          final deal = await store.createDraftDealFromSms(
            propertyId: picked.id,
            propertyCode: picked.code,
            amountRial: doc.amountRial,
            dateMillis: doc.smsDateMillis ?? doc.createdAtMillis,
            transactionId: doc.id,
          );
          if (deal == null) return;
          final ok = await ledger.setDocumentLink(
            doc.id,
            dealId: deal.id,
          );
          if (!ok) return;
          setSheetState(() {
            linkedDealId = deal.id;
            linkedDealLabel = 'فایل ${toFaDigits(deal.propertyCode)}';
          });
        }

        Future<void> linkObligation() async {
          final store = phase5Store;
          if (store == null) return;
          final obligations = await store.loadObligations();
          if (!context.mounted) return;
          final picked = await _pickObligation(
            context,
            obligations,
            onCreatePlan: () => _createObligationPlan(
              context,
              store,
              doc.amountRial,
              doc.reason.isNotEmpty ? doc.reason : 'قسط',
            ),
          );
          if (picked == null) return;
          final ok = await ledger.setDocumentLink(
            doc.id,
            dueId: picked.id,
          );
          if (!ok) return;
          setSheetState(() {
            linkedDueId = picked.id;
            linkedDueLabel = picked.title;
          });
        }

        /// Links the transaction to an EXISTING deal as a bank
        /// receipt (old R-043): the alternative to creating a new
        /// draft. Refused when the amount would push the received
        /// commission past the deal's total.
        Future<void> linkExistingDeal() async {
          final store = phase5Store;
          if (store == null) return;
          final deals = await store.loadDeals();
          if (!context.mounted) return;
          final picked = await _pickDeal(context, deals);
          if (picked == null) return;
          if (!picked.canAddReceipt(doc.amountRial)) {
            if (!context.mounted) return;
            showParadiseSnackBar(
              context,
              'مبلغ تراکنش بیشتر از ماندهٔ کمیسیون این معامله است.',
              isError: true,
            );
            return;
          }
          final now = DateTime.now().millisecondsSinceEpoch;
          final updated = picked.copyWith(
            receipts: [
              ...picked.receipts,
              CommissionReceipt(
                id: newPhase5Id('rcpt'),
                amountRial: doc.amountRial,
                dateMillis: doc.smsDateMillis ?? doc.createdAtMillis,
                kind: 'bank',
                transactionId: doc.id,
              ),
            ],
            updatedAtMillis: now,
          );
          final saved = await store.upsertDeal(updated);
          if (!saved) return;
          final linked = await ledger.setDocumentLink(
            doc.id,
            dealId: picked.id,
          );
          if (!linked) return;
          setSheetState(() {
            linkedDealId = picked.id;
            linkedDealLabel = 'فایل ${toFaDigits(picked.propertyCode)}';
          });
        }

        final palette = context.paradisePalette;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ParadiseCard(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: ParadiseSpacing.md,
                vertical: ParadiseSpacing.sm,
              ),
              child: Row(
                children: [
                  ParadiseIconTile(
                    icon: doc.amountRial >= 0
                        ? Icons.arrow_downward
                        : Icons.arrow_upward,
                    tone: doc.amountRial >= 0
                        ? ParadiseTileTone.success
                        : ParadiseTileTone.danger,
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Text(
                      doc.amountRial >= 0 ? 'واریز به حساب' : 'برداشت از حساب',
                      style: ParadiseTypography.cardTitle(palette),
                    ),
                  ),
                  ParadiseMoneyText(
                    amountRial: doc.amountRial,
                    withUnit: true,
                  ),
                ],
              ),
            ),
            const SizedBox(height: ParadiseSpacing.md),
            const ParadiseSectionHeader(title: 'دلیل'),
            const SizedBox(height: ParadiseSpacing.sm),
            // Direction-aware preset LIST (R-101, R-126): one list
            // for money-in, a different one for money-out — never
            // a cloud of chips, and free text only through the
            // "Other" preset below.
            ...presets.map(
              (preset) => _ReasonPresetRow(
                label: preset,
                selected: !showFreeText && controller.text == preset,
                onTap: () {
                  setSheetState(() {
                    controller.text = preset;
                    showFreeText = false;
                  });
                },
              ),
            ),
            _ReasonPresetRow(
              label: otherReasonPreset,
              selected: showFreeText,
              onTap: () {
                setSheetState(() {
                  // A preset chosen before is not free text:
                  // open the field empty instead of editing it.
                  if (presets.contains(controller.text)) {
                    controller.clear();
                  }
                  showFreeText = true;
                });
              },
            ),
            if (showFreeText) ...[
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextField(
                controller: controller,
                label: 'دلیل',
                hint: 'مثلاً خرید روزانه',
                inputFormatters: [
                  LengthLimitingTextInputFormatter(200),
                ],
              ),
            ],
            const SizedBox(height: ParadiseSpacing.sm),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: ParadiseChip(
                label: 'انتقال بین حساب‌های خودم',
                selected: ownTransfer,
                onSelected: (selected) {
                  setSheetState(() {
                    ownTransfer = selected;
                  });
                },
              ),
            ),
            // Classification links (old R-102, R-128, R-154):
            // only when the Phase 5 store is available and
            // the transaction is not linked yet.
            if (phase5Store != null) ...[
              const SizedBox(height: ParadiseSpacing.lg),
              const ParadiseSectionHeader(title: 'اتصال'),
              const SizedBox(height: ParadiseSpacing.sm),
              if (linkedDealLabel != null)
                Text(
                  'متصل به معامله: $linkedDealLabel',
                  style: ParadiseTypography.body(palette),
                ),
              if (linkedDueLabel != null)
                Text(
                  'متصل به تعهد: $linkedDueLabel',
                  style: ParadiseTypography.body(palette),
                ),
              if (linkedDealId == null && doc.amountRial > 0) ...[
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseButton(
                  label: 'کمیسیون معامله (ساخت پیش‌نویس معامله)',
                  icon: Icons.handshake_outlined,
                  variant: ParadiseButtonVariant.secondary,
                  fullWidth: true,
                  onPressed: linkCommission,
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseButton(
                  label: 'کمیسیون معاملهٔ موجود',
                  icon: Icons.link_outlined,
                  variant: ParadiseButtonVariant.secondary,
                  fullWidth: true,
                  onPressed: linkExistingDeal,
                ),
              ],
              if (linkedDueId == null) ...[
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseButton(
                  label: 'متصل به چک / قسط / بدهی',
                  icon: Icons.link_outlined,
                  variant: ParadiseButtonVariant.secondary,
                  fullWidth: true,
                  onPressed: linkObligation,
                ),
              ],
            ],
            const SizedBox(height: ParadiseSpacing.lg),
            ParadiseButton(
              label: 'ثبت دلیل',
              icon: Icons.check,
              fullWidth: true,
              onPressed: () => Navigator.of(context).pop(true),
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseTextButton(
              label: 'رد کردن تراکنش',
              danger: true,
              onPressed: () {
                rejected = true;
                Navigator.of(context).pop(true);
              },
            ),
            ParadiseTextButton(
              label: 'انصراف',
              onPressed: () => Navigator.of(context).pop(false),
            ),
          ],
        );
      },
    ),
  );
  if (changed != true) {
    return false;
  }
  if (rejected) {
    return ledger.setDocumentRejected(doc.id, true);
  }
  final reason = controller.text.trim();
  // Only write when something changed: saving the same reason
  // again would bump updatedAtMillis for no reason (C-S01).
  if (reason != doc.reason || ownTransfer != doc.isOwnTransfer) {
    final saved = await ledger.setDocumentReason(
      doc.id,
      reason,
      isOwnTransfer: ownTransfer,
    );
    if (!saved) {
      return linkedDealId != null || linkedDueId != null;
    }
  }
  // A handled transaction leaves the pending list: its banner
  // never reappears.
  if (reason.isNotEmpty ||
      ownTransfer ||
      linkedDealId != null ||
      linkedDueId != null) {
    await ledger.removePendingReason(doc.id);
  }
  return true;
}

/// One row of the direction-aware reason preset list (R-101,
/// R-126): a radio mark plus the preset label, full-width and
/// tappable. A plain [RadioListTile] cannot be used here: the
/// sheet body is a DecoratedBox without a Material ancestor, and
/// ListTile asserts its ink would be invisible under it — so the
/// row carries its own transparent Material for the ink splash.
class _ReasonPresetRow extends StatelessWidget {
  const _ReasonPresetRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Padding(
      padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
      child: Material(
        color: selected ? palette.primarySoft : palette.surface,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.control),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.control),
          ),
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: ParadiseSpacing.md,
              vertical: ParadiseSpacing.sm,
            ),
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.control),
              ),
              border: Border.fromBorderSide(
                BorderSide(
                  color: selected ? palette.primary : palette.border,
                  width: selected ? 1.5 : 1,
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected ? palette.primary : Colors.transparent,
                    shape: BoxShape.circle,
                    border: selected
                        ? null
                        : Border.fromBorderSide(
                            BorderSide(
                              color: palette.borderStrong,
                              width: 1.5,
                            ),
                          ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check,
                          size: 16,
                          color: palette.onPrimary,
                        )
                      : null,
                ),
                const SizedBox(width: ParadiseSpacing.md),
                Expanded(
                  child: Text(
                    label,
                    style: ParadiseTypography.body(palette).copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                      color: selected ? palette.primary : palette.text,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Picks a property file for the commission link (old R-102): the
/// draft deal needs a file. Returns null when the owner cancels.
Future<PropertyFile?> _pickFile(
  BuildContext context,
  List<PropertyFile> files,
) {
  if (files.isEmpty) {
    showParadiseSnackBar(
      context,
      'اول یک فایل ملکی بسازید تا معامله به آن وصل شود.',
      isError: true,
    );
    return Future.value();
  }
  return showParadiseDialog<PropertyFile>(
    context: context,
    builder: (context) => ParadiseDialog(
      title: 'فایل معامله',
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: files.length,
          itemBuilder: (context, index) {
            final file = files[index];
            return ParadisePickerRow(
              icon: Icons.home_work_outlined,
              title:
                  '${file.title.isEmpty ? 'فایل' : file.title} • ${toFaDigits(file.code)}',
              subtitle: '${file.city} • ${file.type}',
              onTap: () => Navigator.of(context).pop(file),
            );
          },
        ),
      ),
      actions: [
        ParadiseButton(
          label: 'انصراف',
          variant: ParadiseButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}

/// Picks an open obligation to link the transaction to (old
/// R-128, R-154). Returns null when the owner cancels. The
/// "طرح جدید" action creates a NEW installment plan from the
/// sheet instead of linking to an existing obligation (old R-128).
Future<Obligation?> _pickObligation(
  BuildContext context,
  List<Obligation> obligations, {
  required Future<Obligation?> Function() onCreatePlan,
}) {
  final open = obligations.where((o) => !o.isSettled).toList()
    ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
  if (open.isEmpty) {
    // No open obligation to link to — offer the new plan
    // straight away instead of a dead end (old R-128).
    return onCreatePlan();
  }

  String kindLabel(String kind) {
    switch (kind) {
      case 'cheque':
        return 'چک';
      case 'installment':
        return 'قسط';
      default:
        return 'بدهی';
    }
  }

  return showParadiseDialog<Obligation>(
    context: context,
    builder: (context) => ParadiseDialog(
      title: 'اتصال به تعهد',
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: open.length,
          itemBuilder: (context, index) {
            final obligation = open[index];
            return ParadisePickerRow(
              icon: Icons.event_note_outlined,
              title: obligation.title,
              subtitle:
                  '${kindLabel(obligation.kind)} • مانده ${formatTomanWithUnit(obligation.remainingRial)}',
              onTap: () => Navigator.of(context).pop(obligation),
            );
          },
        ),
      ),
      actions: [
        ParadiseButton(
          label: 'طرح اقساط جدید',
          variant: ParadiseButtonVariant.secondary,
          onPressed: () async {
            final created = await onCreatePlan();
            if (created == null) return;
            if (context.mounted) Navigator.of(context).pop(created);
          },
        ),
        ParadiseButton(
          label: 'انصراف',
          variant: ParadiseButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}

/// Creates a NEW installment plan from the reason sheet (old
/// R-128): the plan's amount is this transaction's amount, the
/// title and first due date are the owner's. Returns the created
/// obligation, or null when the owner cancels or it cannot save.
Future<Obligation?> _createObligationPlan(
  BuildContext context,
  Phase5Store store,
  int amountRial,
  String defaultTitle,
) async {
  final titleController = TextEditingController(text: defaultTitle);
  DateTime due = DateTime.now().add(const Duration(days: 30));
  final saved = await showParadiseDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => ParadiseDialog(
        title: 'طرح اقساط جدید',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ParadiseTextField(
              label: 'عنوان طرح',
              controller: titleController,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'سررسید نخستین قسط: ${formatJalaliDateMillis(due.millisecondsSinceEpoch)}',
                  ),
                ),
                ParadiseTextButton(
                  label: 'تغییر',
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: due,
                      firstDate: DateTime.now(),
                      lastDate: DateTime.now().add(const Duration(days: 3650)),
                    );
                    if (picked != null) setDialogState(() => due = picked);
                  },
                ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              'مبلغ طرح برابر مبلغ همین تراکنش است: ${formatTomanWithUnit(amountRial)}.',
              style: ParadiseTypography.caption(
                context.paradisePalette,
              ),
            ),
          ],
        ),
        actions: [
          ParadiseButton(
            label: 'انصراف',
            variant: ParadiseButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          ParadiseButton(
            label: 'ساخت طرح',
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    ),
  );
  if (saved != true) return null;
  final now = DateTime.now().millisecondsSinceEpoch;
  final plan = Obligation(
    id: newPhase5Id('obl'),
    kind: 'installment',
    title: titleController.text.trim().isEmpty
        ? 'قسط'
        : titleController.text.trim(),
    amountRial: amountRial,
    dueDateMillis: due.millisecondsSinceEpoch,
    createdAtMillis: now,
    updatedAtMillis: now,
  );
  final ok = await store.upsertObligation(plan);
  return ok ? plan : null;
}

/// Picks an existing deal to link the transaction to as a
/// commission receipt (old R-043). Active and draft deals,
/// newest first. Returns null when the owner cancels or there is
/// no deal at all.
Future<Deal?> _pickDeal(BuildContext context, List<Deal> deals) {
  final open = deals
      .where((d) => d.status == 'active' || d.status == 'draft')
      .toList()
    ..sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
  if (open.isEmpty) {
    showParadiseSnackBar(context, 'معاملهٔ فعالی نیست.', isError: true);
    return Future.value();
  }

  String kindLabel(String kind) {
    switch (kind) {
      case 'buy':
        return 'خرید';
      case 'rent':
        return 'اجاره';
      default:
        return 'فروش';
    }
  }

  return showParadiseDialog<Deal>(
    context: context,
    builder: (context) => ParadiseDialog(
      title: 'اتصال به معاملهٔ موجود',
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: open.length,
          itemBuilder: (context, index) {
            final deal = open[index];
            return ParadisePickerRow(
              icon: Icons.handshake_outlined,
              title:
                  '${kindLabel(deal.kind)} — فایل ${toFaDigits(deal.propertyCode)}',
              subtitle:
                  'دریافتی ${formatTomanWithUnit(deal.receivedCommissionRial)} از ${formatTomanWithUnit(deal.totalCommissionRial)}',
              onTap: () => Navigator.of(context).pop(deal),
            );
          },
        ),
      ),
      actions: [
        ParadiseButton(
          label: 'انصراف',
          variant: ParadiseButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}
