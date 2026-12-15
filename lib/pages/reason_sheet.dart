// Smart transaction reason sheet (R-351).
//
// Direction- and amount-aware scenarios, ranked by context,
// with the automation each scenario performs shown before the
// owner commits. One linking model: the transaction links to
// its obligation/deal/property/person/parent transaction, and
// entity state derives from those links (reason_system.dart).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Legacy preset labels, kept for callers/tests that read them.
/// The sheet itself is scenario-driven (R-351).
const moneyInReasonPresets = <String>[
  'کمیسیون معامله',
  'دریافت اجاره‌بها',
  'دریافت طلب',
  'دریافت قسط',
  'دریافت بابت فروش ملک',
];

const moneyOutReasonPresets = <String>[
  'خرید روزانه',
  'کارمزد',
  'پرداخت اجاره‌بها',
  'پرداخت قسط',
  'پرداخت چک',
  'قبض و خدمات',
  'پرداخت بدهی',
];

const otherReasonPreset = 'سایر';

Future<bool> showTransactionReasonSheet({
  required BuildContext context,
  required LedgerStore ledger,
  required LedgerDocument doc,
  Phase5Store? phase5Store,
}) async {
  final documents = await ledger.loadDocuments();
  final obligations = phase5Store == null
      ? <Obligation>[]
      : await phase5Store.loadObligations();
  final deals = phase5Store == null ? <Deal>[] : await phase5Store.loadDeals();
  final properties = phase5Store == null
      ? <PropertyFile>[]
      : await phase5Store.loadProperties();
  if (!context.mounted) return false;
  final options = reasonOptionsFor(
    doc,
    documents: documents,
    obligations: obligations,
    deals: deals,
    properties: properties,
  );
  final persons = knownPersons(
    documents: documents,
    obligations: obligations,
    deals: deals,
    properties: properties,
  );

  ReasonOption? selected;
  final existingKind = ReasonKind.byId(doc.reasonKind);
  if (existingKind != null) {
    for (final option in options) {
      if (option.kind == existingKind) {
        selected = option;
        break;
      }
    }
  }
  var obligationId = doc.dueId;
  var dealId = doc.dealId;
  var propertyId = doc.propertyId;
  var relatedId = doc.relatedTransactionId;
  final personController = TextEditingController(text: doc.reasonPersonName);
  final noteController = TextEditingController(
    text: existingKind == ReasonKind.other ? doc.reason : '',
  );
  final countController = TextEditingController(text: '۱');
  var createRecord = true;
  var scheduleNextRent = false;
  var flipStatus = true;
  var openDealAfter = true;
  ReasonApplyResult? applied;
  var rejected = false;
  var saving = false;
  var selectedPersonId = '';
  // Dirty-form snapshot (audit F-20).
  final initialKind = existingKind;
  final initialObligationId = obligationId;
  final initialDealId = dealId;
  final initialPropertyId = propertyId;
  bool extraDirty() =>
      selected?.kind != initialKind ||
      obligationId != initialObligationId ||
      dealId != initialDealId ||
      propertyId != initialPropertyId ||
      !createRecord ||
      scheduleNextRent ||
      !flipStatus ||
      !openDealAfter;
  bool dirty() =>
      extraDirty() ||
      personController.text != doc.reasonPersonName ||
      noteController.text !=
          (existingKind == ReasonKind.other ? doc.reason : '') ||
      countController.text != '۱';

  String obligationLabel() {
    for (final o in obligations) {
      if (o.id == obligationId) {
        return '${o.title} • مانده ${formatTomanWithUnit(o.remainingRial)}';
      }
    }
    return 'ساخت رکورد جدید با مبلغ ${formatTomanWithUnit(doc.amountRial.abs())}';
  }

  String dealLabel() {
    for (final d in deals) {
      if (d.id == dealId) {
        return 'معاملهٔ فایل ${toFaDigits(d.propertyCode)} • ماندهٔ کمیسیون ${formatTomanWithUnit(d.remainingCommissionRial)}';
      }
    }
    return 'معاملهٔ جدید از روی فایل ساخته می‌شود';
  }

  String propertyLabel() {
    for (final f in properties) {
      if (f.id == propertyId) {
        return '${f.title.isEmpty ? 'فایل' : f.title} • ${f.city} • ${toFaDigits(f.code)}';
      }
    }
    return 'انتخاب فایل ملکی';
  }

  final changed = await showParadiseSheet<bool>(
    context: context,
    title: 'دلیل تراکنش',
    isDismissible: false,
    enableDrag: false,
    child: StatefulBuilder(
      builder: (context, setSheetState) {
        final palette = context.paradisePalette;
        final kind = selected?.kind;

        void pickOption(ReasonOption option) {
          setSheetState(() {
            selected = option;
            if (option.obligationId.isNotEmpty) {
              obligationId = option.obligationId;
            }
            if (option.dealId.isNotEmpty) dealId = option.dealId;
            if (option.propertyId.isNotEmpty) {
              propertyId = option.propertyId;
            }
            if (option.relatedTransactionId.isNotEmpty) {
              relatedId = option.relatedTransactionId;
            }
            if (option.personName.isNotEmpty && personController.text.isEmpty) {
              personController.text = option.personName;
            }
            flipStatus = option.kind != ReasonKind.depositReturned;
          });
        }

        Future<void> pickObligation() async {
          if (kind == null) return;
          final matching = obligations
              .where((o) =>
                  !o.isSettled &&
                  o.kind == kind.obligationKind &&
                  o.direction == kind.obligationDirection)
              .toList()
            ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
          final picked = await showParadiseDialog<String>(
            context: context,
            builder: (context) => ParadiseDialog(
              title: 'اتصال به تعهد',
              content: SizedBox(
                width: double.maxFinite,
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ParadisePickerRow(
                      icon: Icons.add_circle_outline,
                      title: 'ساخت رکورد جدید',
                      subtitle:
                          'مبلغ ${formatTomanWithUnit(doc.amountRial.abs())}',
                      onTap: () => Navigator.of(context).pop(''),
                    ),
                    for (final o in matching)
                      ParadisePickerRow(
                        icon: Icons.event_note_outlined,
                        title: o.title,
                        subtitle:
                            '${o.direction == 'receivable' ? 'طلب' : 'بدهی'} • مانده ${formatTomanWithUnit(o.remainingRial)}${o.personName.isEmpty ? '' : ' • ${o.personName}'}',
                        onTap: () => Navigator.of(context).pop(o.id),
                      ),
                  ],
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
          if (picked == null) return;
          setSheetState(() => obligationId = picked);
        }

        Future<void> pickDeal() async {
          final open = deals
              .where((d) => d.status == 'active' || d.status == 'draft')
              .toList()
            ..sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
          final picked = await showParadiseDialog<String>(
            context: context,
            builder: (context) => ParadiseDialog(
              title: 'اتصال به معامله',
              content: SizedBox(
                width: double.maxFinite,
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    ParadisePickerRow(
                      icon: Icons.add_circle_outline,
                      title: 'معاملهٔ جدید از روی فایل',
                      onTap: () => Navigator.of(context).pop(''),
                    ),
                    for (final d in open)
                      ParadisePickerRow(
                        icon: Icons.handshake_outlined,
                        title: 'معاملهٔ فایل ${toFaDigits(d.propertyCode)}',
                        subtitle:
                            'دریافتی ${formatTomanWithUnit(d.receivedCommissionRial)} از ${formatTomanWithUnit(d.totalCommissionRial)}',
                        onTap: () => Navigator.of(context).pop(d.id),
                      ),
                  ],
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
          if (picked == null) return;
          setSheetState(() {
            dealId = picked;
            for (final d in deals) {
              if (d.id == picked && d.propertyId.isNotEmpty) {
                propertyId = d.propertyId;
              }
            }
          });
        }

        Future<void> pickProperty() async {
          if (properties.isEmpty) {
            showParadiseSnackBar(
              context,
              'اول یک فایل ملکی بسازید.',
              isError: true,
            );
            return;
          }
          final picked = await showParadiseDialog<String>(
            context: context,
            builder: (context) => ParadiseDialog(
              title: 'فایل ملکی',
              content: SizedBox(
                width: double.maxFinite,
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: properties.length,
                  itemBuilder: (context, index) {
                    final f = properties[index];
                    return ParadisePickerRow(
                      icon: Icons.home_work_outlined,
                      title:
                          '${f.title.isEmpty ? 'فایل' : f.title} • ${toFaDigits(f.code)}',
                      subtitle:
                          '${f.city} • ${f.purpose == 'rent' ? 'اجاره' : 'فروش'}',
                      onTap: () => Navigator.of(context).pop(f.id),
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
          if (picked == null) return;
          setSheetState(() => propertyId = picked);
        }

        Widget toggleRow(
            String label, bool value, ValueChanged<bool> onChanged) {
          return Row(
            children: [
              Expanded(
                child: Text(label, style: ParadiseTypography.body(palette)),
              ),
              Switch(value: value, onChanged: onChanged),
            ],
          );
        }

        final suggested = options.where((o) => o.suggested).toList();
        final rest = options.where((o) => !o.suggested).toList();

        return ParadiseDirtyGuard(
          controllers: [personController, noteController, countController],
          extraDirty: extraDirty,
          resultOnDiscard: false,
          child: Column(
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
                        doc.amountRial >= 0
                            ? 'واریز به حساب'
                            : 'برداشت از حساب',
                        style: ParadiseTypography.cardTitle(palette),
                      ),
                    ),
                    ParadiseMoneyText(
                        amountRial: doc.amountRial, withUnit: true),
                  ],
                ),
              ),
              if (doc.dueId.isNotEmpty ||
                  doc.dealId.isNotEmpty ||
                  doc.propertyId.isNotEmpty ||
                  doc.reasonPersonName.isNotEmpty) ...[
                const SizedBox(height: ParadiseSpacing.md),
                const ParadiseSectionHeader(title: 'اتصال‌های فعلی'),
                const SizedBox(height: ParadiseSpacing.sm),
                Wrap(
                  spacing: ParadiseSpacing.sm,
                  runSpacing: ParadiseSpacing.sm,
                  children: [
                    if (doc.dealId.isNotEmpty)
                      ParadiseChip(
                        label: 'باز کردن معامله',
                        selected: false,
                        icon: Icons.handshake_outlined,
                        onSelected: (_) async {
                          final fresh = phase5Store == null
                              ? deals
                              : await phase5Store.loadDeals();
                          if (!context.mounted) return;
                          for (final d in fresh) {
                            if (d.id == doc.dealId && phase5Store != null) {
                              await Navigator.of(context).push(
                                paradisePageRoute(
                                  (_) => DealDetailPage(
                                    store: phase5Store,
                                    deal: d,
                                  ),
                                ),
                              );
                            }
                          }
                        },
                      ),
                    if (doc.reasonPersonName.isNotEmpty)
                      ParadiseChip(
                        label: doc.reasonPersonName,
                        selected: false,
                        icon: Icons.person_outline,
                        onSelected: (_) {
                          Navigator.of(context).push(
                            paradisePageRoute(
                              (_) => PersonLinksPage(
                                personName: doc.reasonPersonName,
                                personId: doc.reasonPersonId,
                                ledger: ledger,
                                phase5Store: phase5Store,
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ],
              if (suggested.isNotEmpty) ...[
                const SizedBox(height: ParadiseSpacing.lg),
                const ParadiseSectionHeader(title: 'پیشنهاد هوشمند'),
                const SizedBox(height: ParadiseSpacing.sm),
                for (final option in suggested)
                  _ReasonOptionRow(
                    option: option,
                    selected: selected?.kind == option.kind &&
                        obligationId == option.obligationId &&
                        dealId == option.dealId,
                    onTap: () => pickOption(option),
                  ),
              ],
              const SizedBox(height: ParadiseSpacing.lg),
              const ParadiseSectionHeader(title: 'دلیل'),
              const SizedBox(height: ParadiseSpacing.sm),
              for (final option in rest)
                _ReasonOptionRow(
                  option: option,
                  selected: selected?.kind == option.kind && !option.suggested,
                  onTap: () => pickOption(option),
                ),
              if (kind != null) ...[
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        kind.label,
                        style: ParadiseTypography.cardTitle(palette),
                      ),
                      if (kind.automationHint.isNotEmpty) ...[
                        const SizedBox(height: ParadiseSpacing.xs),
                        Text(
                          kind.automationHint,
                          style: ParadiseTypography.caption(palette),
                        ),
                      ],
                      if (kind.wantsPerson) ...[
                        const SizedBox(height: ParadiseSpacing.md),
                        ParadiseTextField(
                          controller: personController,
                          label: kind.personLabel,
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(80),
                          ],
                          onChanged: (_) => selectedPersonId = '',
                        ),
                        if (persons.isNotEmpty) ...[
                          const SizedBox(height: ParadiseSpacing.sm),
                          ParadiseChipRow(
                            children: [
                              for (final person in persons.take(8))
                                ParadiseChip(
                                  label: person.name,
                                  selected:
                                      personController.text == person.name,
                                  onSelected: (_) => setSheetState(() {
                                    personController.text = person.name;
                                    // Stable identity (audit F-28):
                                    // picking a known person links
                                    // their id, even after a rename.
                                    selectedPersonId = person.id;
                                  }),
                                ),
                            ],
                          ),
                        ],
                      ],
                      if (kind.obligationKind != null &&
                          phase5Store != null) ...[
                        const SizedBox(height: ParadiseSpacing.md),
                        ParadiseButton(
                          label: obligationLabel(),
                          icon: Icons.link_outlined,
                          variant: ParadiseButtonVariant.secondary,
                          fullWidth: true,
                          onPressed: pickObligation,
                        ),
                        if (obligationId.isEmpty)
                          toggleRow(
                            'رکورد تعهد ساخته شود',
                            createRecord,
                            (v) => setSheetState(() => createRecord = v),
                          ),
                        if (obligationId.isEmpty &&
                            (kind == ReasonKind.installmentPaid ||
                                kind == ReasonKind.installmentReceived)) ...[
                          ParadiseTextField(
                            controller: countController,
                            label: 'تعداد کل اقساط (این پرداخت قسط اول است)',
                            keyboardType: TextInputType.number,
                            normalizeDigits: true,
                          ),
                          const SizedBox(height: ParadiseSpacing.xs),
                          Text(
                            'مبلغ هر قسط ${formatTomanWithUnit(doc.amountRial.abs())} است.',
                            style: ParadiseTypography.caption(palette),
                          ),
                        ],
                      ],
                      if (kind.wantsDeal && phase5Store != null) ...[
                        const SizedBox(height: ParadiseSpacing.md),
                        ParadiseButton(
                          label: dealLabel(),
                          icon: Icons.handshake_outlined,
                          variant: ParadiseButtonVariant.secondary,
                          fullWidth: true,
                          onPressed: pickDeal,
                        ),
                      ],
                      if (kind.wantsProperty && phase5Store != null) ...[
                        const SizedBox(height: ParadiseSpacing.md),
                        ParadiseButton(
                          label: propertyLabel(),
                          icon: Icons.home_work_outlined,
                          variant: ParadiseButtonVariant.secondary,
                          fullWidth: true,
                          onPressed: pickProperty,
                        ),
                      ],
                      if (kind == ReasonKind.rentReceived ||
                          kind == ReasonKind.rentPaid)
                        toggleRow(
                          'تعهد اجارهٔ ماه بعد ساخته شود',
                          scheduleNextRent,
                          (v) => setSheetState(() => scheduleNextRent = v),
                        ),
                      if (kind == ReasonKind.commissionReceived ||
                          kind == ReasonKind.rentReceived ||
                          kind == ReasonKind.depositReceived ||
                          kind == ReasonKind.propertyProceeds ||
                          kind == ReasonKind.depositReturned)
                        toggleRow(
                          kind == ReasonKind.depositReturned
                              ? 'فایل به حالت فعال برگردد'
                              : 'وضعیت فایل به‌روز شود (فروخته/اجاره‌رفته)',
                          flipStatus,
                          (v) => setSheetState(() => flipStatus = v),
                        ),
                      if (kind == ReasonKind.commissionReceived ||
                          kind == ReasonKind.commissionPaid)
                        toggleRow(
                          'بعد از ثبت، معامله باز شود',
                          openDealAfter,
                          (v) => setSheetState(() => openDealAfter = v),
                        ),
                      const SizedBox(height: ParadiseSpacing.md),
                      ParadiseTextField(
                        controller: noteController,
                        label: kind == ReasonKind.other
                            ? 'دلیل'
                            : 'توضیح تکمیلی (اختیاری)',
                        hint:
                            kind == ReasonKind.other ? 'مثلاً خرید نان' : null,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(200),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: ParadiseSpacing.lg),
              ParadiseButton(
                label: 'ثبت دلیل',
                icon: Icons.check,
                fullWidth: true,
                loading: saving,
                onPressed: kind == null || saving
                    ? null
                    : () async {
                        if (kind.needsPerson &&
                            personController.text.trim().isEmpty) {
                          showParadiseSnackBar(
                            context,
                            'نام شخص را وارد کنید.',
                            isError: true,
                          );
                          return;
                        }
                        if ((kind == ReasonKind.commissionReceived ||
                                kind == ReasonKind.commissionPaid) &&
                            dealId.isEmpty &&
                            propertyId.isEmpty) {
                          showParadiseSnackBar(
                            context,
                            'معامله یا فایل معامله را انتخاب کنید.',
                            isError: true,
                          );
                          return;
                        }
                        if ((kind == ReasonKind.propertyProceeds ||
                                kind == ReasonKind.depositReceived ||
                                kind == ReasonKind.rentReceived) &&
                            propertyId.isEmpty) {
                          showParadiseSnackBar(
                            context,
                            'فایل ملکی را انتخاب کنید.',
                            isError: true,
                          );
                          return;
                        }
                        final count = int.tryParse(
                              paradiseDigitsToLatin(
                                  countController.text.trim()),
                            ) ??
                            1;
                        if (count < 1) {
                          showParadiseSnackBar(
                            context,
                            'تعداد اقساط معتبر نیست.',
                            isError: true,
                          );
                          return;
                        }
                        // Double-tap guard (audit F-28): the core
                        // is idempotent, and the button locks too.
                        setSheetState(() => saving = true);
                        try {
                          applied = await applyReasonSelection(
                            ledger: ledger,
                            doc: doc,
                            phase5: phase5Store,
                            selection: ReasonSelection(
                              kind: kind,
                              personName: personController.text,
                              personId: selectedPersonId,
                              note: noteController.text,
                              obligationId: obligationId,
                              dealId: dealId,
                              propertyId: propertyId,
                              relatedTransactionId:
                                  kind == ReasonKind.fee ? relatedId : '',
                              createRecord: kind == ReasonKind.rentReceived ||
                                      kind == ReasonKind.rentPaid
                                  ? scheduleNextRent
                                  : createRecord,
                              flipPropertyStatus: flipStatus,
                              installmentCount: count,
                              openDealAfter: openDealAfter,
                            ),
                          );
                        } on ArgumentError catch (e) {
                          if (context.mounted) {
                            setSheetState(() => saving = false);
                            showParadiseSnackBar(
                              context,
                              e.message.toString(),
                              isError: true,
                            );
                          }
                          return;
                        } on StateError catch (e) {
                          if (context.mounted) {
                            setSheetState(() => saving = false);
                            showParadiseSnackBar(
                              context,
                              e.message,
                              isError: true,
                            );
                          }
                          return;
                        }
                        if (context.mounted) {
                          Navigator.of(context).pop(true);
                        }
                      },
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextButton(
                label: 'رد کردن تراکنش',
                danger: true,
                onPressed: saving
                    ? null
                    : () async {
                        setSheetState(() => saving = true);
                        final note = await unlinkTransactionEffects(
                          doc: doc,
                          phase5: phase5Store,
                          ledger: ledger,
                          documents: documents,
                        );
                        await ledger.setDocumentReason(
                          doc.id,
                          '',
                          // Rejecting never flips the own-transfer
                          // classification (audit F-28).
                          isOwnTransfer: doc.isOwnTransfer,
                          reasonKind: '',
                          reasonPersonName: '',
                          reasonPersonId: '',
                          relatedTransactionId: '',
                          propertyId: '',
                          dealId: '',
                          dueId: '',
                        );
                        rejected = true;
                        if (context.mounted) {
                          if (note != null) {
                            showParadiseSnackBar(context, note);
                          }
                          Navigator.of(context).pop(true);
                        }
                      },
              ),
              ParadiseTextButton(
                label: 'انصراف',
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: dirty(),
                  result: false,
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (changed != true) return false;
  if (rejected) {
    return ledger.setDocumentRejected(doc.id, true);
  }
  final deal = applied?.dealToOpen;
  if (deal != null && phase5Store != null && context.mounted) {
    final fresh = await phase5Store.loadDeals();
    Deal? current;
    for (final d in fresh) {
      if (d.id == deal.id) current = d;
    }
    if (current != null && context.mounted) {
      await Navigator.of(context).push(
        paradisePageRoute(
          (_) => DealDetailPage(store: phase5Store, deal: current!),
        ),
      );
    }
  }
  return true;
}

class _ReasonOptionRow extends StatelessWidget {
  const _ReasonOptionRow({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final ReasonOption option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final subtitle = option.suggested && option.suggestionText.isNotEmpty
        ? option.suggestionText
        : option.kind.automationHint;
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
                      ? Icon(Icons.check, size: 16, color: palette.onPrimary)
                      : option.suggested
                          ? Icon(
                              Icons.auto_awesome_outlined,
                              size: 15,
                              color: palette.primary,
                            )
                          : null,
                ),
                const SizedBox(width: ParadiseSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        option.kind.label,
                        style: ParadiseTypography.body(palette).copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w400,
                          color: selected ? palette.primary : palette.text,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: ParadiseTypography.caption(palette),
                        ),
                    ],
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

/// Linked transactions of one entity (R-351 bidirectional
/// visibility): shown on deal/obligation/property/person views;
/// tapping one opens its reason sheet.
class LinkedTransactionsSection extends StatelessWidget {
  const LinkedTransactionsSection({
    super.key,
    required this.transactions,
    required this.ledger,
    this.phase5Store,
    this.onChanged,
  });

  final List<LedgerDocument> transactions;
  final LedgerStore ledger;
  final Phase5Store? phase5Store;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ParadiseSectionHeader(title: 'تراکنش‌های متصل'),
        const SizedBox(height: ParadiseSpacing.sm),
        if (transactions.isEmpty)
          Text(
            'هنوز تراکنشی به این مورد وصل نشده است.',
            style: ParadiseTypography.caption(palette),
          )
        else
          ParadiseListGroup(
            children: [
              for (final tx in transactions)
                ParadisePickerRow(
                  icon: tx.amountRial >= 0
                      ? Icons.arrow_downward
                      : Icons.arrow_upward,
                  title: tx.reason.isEmpty ? 'تراکنش بانکی' : tx.reason,
                  subtitle:
                      '${formatJalaliDateMillis(tx.smsDateMillis ?? tx.createdAtMillis)} • ${formatTomanWithUnit(tx.amountRial)}',
                  onTap: () async {
                    final changed = await showTransactionReasonSheet(
                      context: context,
                      ledger: ledger,
                      doc: tx,
                      phase5Store: phase5Store,
                    );
                    if (changed) onChanged?.call();
                  },
                ),
            ],
          ),
      ],
    );
  }
}

/// Everything connected to one person (R-351): their
/// transactions, debts/receivables and deals, each opening its
/// own view. Persons are plain names, not records (owner rule).
class PersonLinksPage extends StatefulWidget {
  const PersonLinksPage({
    super.key,
    required this.personName,
    this.personId = '',
    required this.ledger,
    this.phase5Store,
  });

  final String personName;

  /// Stable identity (audit F-28): history follows the id
  /// across renames; name is the legacy fallback.
  final String personId;
  final LedgerStore ledger;
  final Phase5Store? phase5Store;

  @override
  State<PersonLinksPage> createState() => _PersonLinksPageState();
}

class _PersonLinksPageState extends State<PersonLinksPage> {
  List<LedgerDocument> _transactions = const [];
  List<Obligation> _obligations = const [];
  List<Deal> _deals = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final documents = await widget.ledger.loadDocuments();
    final obligations = widget.phase5Store == null
        ? <Obligation>[]
        : await widget.phase5Store!.loadObligations();
    final deals = widget.phase5Store == null
        ? <Deal>[]
        : await widget.phase5Store!.loadDeals();
    if (!mounted) return;
    setState(() {
      _transactions = transactionsForPerson(
        documents,
        widget.personName,
        personId: widget.personId,
      );
      bool samePerson(String id, String name) =>
          (widget.personId.isNotEmpty && id == widget.personId) ||
          (id.isEmpty &&
              normalizePersonName(name) ==
                  normalizePersonName(widget.personName));
      _obligations = obligations
          .where((o) => samePerson(o.personId, o.personName))
          .toList();
      _deals = deals
          .where((d) =>
              samePerson(d.buyerPersonId, d.buyerName) ||
              samePerson(d.sellerPersonId, d.sellerName))
          .toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: ParadiseAppBar(title: widget.personName),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          LinkedTransactionsSection(
            transactions: _transactions,
            ledger: widget.ledger,
            phase5Store: widget.phase5Store,
            onChanged: _load,
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'بدهی و طلب'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_obligations.isEmpty)
            Text(
              'بدهی یا طلبی برای این شخص ثبت نشده است.',
              style: ParadiseTypography.caption(palette),
            )
          else
            ParadiseListGroup(
              children: [
                for (final o in _obligations)
                  ParadisePickerRow(
                    icon: Icons.event_note_outlined,
                    title: o.title,
                    subtitle:
                        '${o.direction == 'receivable' ? 'طلب' : 'بدهی'} • مانده ${formatTomanWithUnit(o.remainingRial)}',
                    onTap: () {},
                  ),
              ],
            ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'معامله‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_deals.isEmpty)
            Text(
              'معامله‌ای برای این شخص ثبت نشده است.',
              style: ParadiseTypography.caption(palette),
            )
          else
            ParadiseListGroup(
              children: [
                for (final d in _deals)
                  ParadisePickerRow(
                    icon: Icons.handshake_outlined,
                    title: 'معاملهٔ فایل ${toFaDigits(d.propertyCode)}',
                    subtitle:
                        'ماندهٔ کمیسیون ${formatTomanWithUnit(d.remainingCommissionRial)}',
                    onTap: () async {
                      if (widget.phase5Store == null) return;
                      await Navigator.of(context).push(
                        paradisePageRoute(
                          (_) => DealDetailPage(
                            store: widget.phase5Store!,
                            deal: d,
                          ),
                        ),
                      );
                      await _load();
                    },
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
