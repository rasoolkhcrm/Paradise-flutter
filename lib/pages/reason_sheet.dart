// Shared transaction reason sheet (old R-088/R-118, R-101, R-126,
// R-102, R-128, R-154, R-179).
//
// One sheet for every place a bank SMS transaction is reviewed:
// the Bank Accounts page's unified list, the Dashboard banner and
// the Bank SMS review page. It offers the top-five reason chips
// and the own-transfer chip, a free-text reason, and — when the
// Phase 5 store is available — the classification links: a
// commission creates a draft deal with an SMS-sourced receipt
// (old R-102), and a cleared cheque / installment / debt links
// the transaction to that obligation (old R-128, R-154). The
// owner can also reject the transaction, which moves it to the
// review page's rejected view (old R-179).
//
// Returns true when anything changed (reason, link or rejection),
// so the caller reloads its lists.
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';

/// Shows the reason sheet for one transaction. Returns true when
/// the document changed.
Future<bool> showTransactionReasonSheet({
  required BuildContext context,
  required LedgerStore ledger,
  required LedgerDocument doc,
  Phase5Store? phase5Store,
}) async {
  final topReasons = await ledger.mostUsedReasons();
  final controller = TextEditingController(text: doc.reason);
  var ownTransfer = doc.isOwnTransfer;
  String? linkedDealId = doc.dealId.isEmpty ? null : doc.dealId;
  String? linkedDueId = doc.dueId.isEmpty ? null : doc.dueId;
  String? linkedDealLabel;
  String? linkedDueLabel;
  var rejected = false;

  if (!context.mounted) return false;
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(ParadiseRadii.card),
      ),
    ),
    builder: (sheetContext) {
      return StatefulBuilder(
        builder: (context, setSheetState) {
          Future<void> linkCommission() async {
            final store = phase5Store;
            if (store == null) return;
            final files = await store.loadProperties();
            if (!sheetContext.mounted) return;
            final picked = await _pickFile(sheetContext, files);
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
              linkedDealLabel =
                  'فایل ${toFaDigits(deal.propertyCode)}';
            });
          }

          Future<void> linkObligation() async {
            final store = phase5Store;
            if (store == null) return;
            final obligations = await store.loadObligations();
            if (!sheetContext.mounted) return;
            final picked = await _pickObligation(
              sheetContext,
              obligations,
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

          return Padding(
            padding: EdgeInsets.only(
              left: ParadiseSpacing.pagePadding,
              right: ParadiseSpacing.pagePadding,
              top: ParadiseSpacing.lg,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom +
                  ParadiseSpacing.lg,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const ParadiseSectionHeader(title: 'دلیل تراکنش'),
                  const SizedBox(height: ParadiseSpacing.sm),
                  Text(
                    'مبلغ: ${formatTomanWithUnit(doc.amountRial)}',
                    style: ParadiseTypography.body(context.paradisePalette),
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  TextField(
                    controller: controller,
                    decoration: const InputDecoration(
                      labelText: 'دلیل',
                      hintText: 'مثلاً خرید روزانه',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 200,
                  ),
                  if (topReasons.isNotEmpty) ...[
                    const SizedBox(height: ParadiseSpacing.sm),
                    Wrap(
                      spacing: ParadiseSpacing.sm,
                      children: topReasons
                          .map(
                            (reason) => ActionChip(
                              label: Text(reason),
                              onPressed: () {
                                controller.text = reason;
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: ParadiseSpacing.sm),
                  FilterChip(
                    label: const Text('انتقال بین حساب‌های خودم'),
                    selected: ownTransfer,
                    onSelected: (selected) {
                      setSheetState(() {
                        ownTransfer = selected;
                      });
                    },
                  ),
                  // Classification links (old R-102, R-128, R-154):
                  // only when the Phase 5 store is available and
                  // the transaction is not linked yet.
                  if (phase5Store != null) ...[
                    const SizedBox(height: ParadiseSpacing.lg),
                    const ParadiseSectionHeader(title: 'اتصال'),
                    const SizedBox(height: ParadiseSpacing.sm),
                    if (linkedDealLabel != null)
                      Text('متصل به معامله: $linkedDealLabel'),
                    if (linkedDueLabel != null)
                      Text('متصل به تعهد: $linkedDueLabel'),
                    if (linkedDealId == null && doc.amountRial > 0) ...[
                      const SizedBox(height: ParadiseSpacing.sm),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.handshake_outlined),
                          label: const Text(
                            'کمیسیون معامله (ساخت پیش‌نویس معامله)',
                          ),
                          onPressed: linkCommission,
                        ),
                      ),
                    ],
                    if (linkedDueId == null) ...[
                      const SizedBox(height: ParadiseSpacing.sm),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.link_outlined),
                          label: const Text('متصل به چک / قسط / بدهی'),
                          onPressed: linkObligation,
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: ParadiseSpacing.lg),
                  ParadisePrimaryButton(
                    label: 'ثبت دلیل',
                    icon: Icons.check,
                    onPressed: () =>
                        Navigator.of(sheetContext).pop(true),
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () {
                        rejected = true;
                        Navigator.of(sheetContext).pop(true);
                      },
                      child: const Text('رد کردن تراکنش'),
                    ),
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () => Navigator.of(sheetContext).pop(false),
                      child: const Text('انصراف'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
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

/// Picks a property file for the commission link (old R-102): the
/// draft deal needs a file. Returns null when the owner cancels.
Future<PropertyFile?> _pickFile(
  BuildContext context,
  List<PropertyFile> files,
) {
  if (files.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('اول یک فایل ملکی بسازید تا معامله به آن وصل شود.'),
      ),
    );
    return Future.value();
  }
  return showDialog<PropertyFile>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('فایل معامله'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: files.length,
          itemBuilder: (context, index) {
            final file = files[index];
            return ListTile(
              title: Text(
                '${file.title.isEmpty ? 'فایل' : file.title} • ${toFaDigits(file.code)}',
              ),
              subtitle: Text('${file.city} • ${file.type}'),
              onTap: () => Navigator.of(context).pop(file),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('انصراف'),
        ),
      ],
    ),
  );
}

/// Picks an open obligation to link the transaction to (old
/// R-128, R-154). Returns null when the owner cancels.
Future<Obligation?> _pickObligation(
  BuildContext context,
  List<Obligation> obligations,
) {
  final open = obligations.where((o) => !o.isSettled).toList()
    ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
  if (open.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تعهد بازی نیست.')),
    );
    return Future.value();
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

  return showDialog<Obligation>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('اتصال به تعهد'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: open.length,
          itemBuilder: (context, index) {
            final obligation = open[index];
            return ListTile(
              title: Text(obligation.title),
              subtitle: Text(
                '${kindLabel(obligation.kind)} • مانده ${formatTomanWithUnit(obligation.remainingRial)}',
              ),
              onTap: () => Navigator.of(context).pop(obligation),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('انصراف'),
        ),
      ],
    ),
  );
}
