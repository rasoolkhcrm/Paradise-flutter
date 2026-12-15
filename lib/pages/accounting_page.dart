// Accounting module (R-016; old R-010, R-048, R-170, R-180).
//
// Transaction list and add (double-entry journal), plus the
// Reports page: three ready reports over a selectable Jalali-month
// period — commissions (received vs remaining, per deal), cash flow
// (per bank account is approximated by the journal accounts until
// bank sync lands), and dues (old R-170, R-180). Transfers between
// the owner's own accounts are neither income nor expense
// (old R-010). Money is stored Rial, displayed Toman truncated
// toward zero (old R-048).
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/reports/excel_export.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/phase5_helpers.dart';

class AccountingPage extends StatefulWidget {
  const AccountingPage({super.key, required this.store, this.now, this.ledger});

  final Phase5Store store;

  /// Bank ledger for journal reconciliation (audit F-28);
  /// defaults to the shared local store like other pages.
  final LedgerStore? ledger;

  /// Clock for the report period and the dues snapshot
  /// (screenshot review V2, clock drift): defaults to the real
  /// clock. Tests pass a fixed "today" so the month label never
  /// shifts the goldens when the real month rolls over. Write
  /// paths (new journal entries, exports) still use the real
  /// clock.
  final DateTime Function()? now;

  @override
  State<AccountingPage> createState() => _AccountingPageState();
}

class _AccountingPageState extends State<AccountingPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  List<JournalEntry> _entries = [];
  List<Deal> _deals = [];
  List<Obligation> _obligations = [];
  List<LedgerDocument> _documents = [];
  late final LedgerStore _ledger =
      widget.ledger ?? LedgerStore(backend: JsonStore());
  bool _loading = true;
  String? _loadError;
  // Selected period for the reports (old R-170): this month, last
  // month, the current Jalali fiscal year (Farvardin 1 to Esfand
  // 29/30), a custom month picked with the stepper, or a custom
  // from-to date range. The cash flow report follows the period;
  // commissions are cumulative and dues are a snapshot, as on screen.
  String _periodKind = 'month';
  // Selected Jalali month for the reports (old R-170).
  late int _reportJy;
  late int _reportJm;
  // Custom from-to range (old R-170), inclusive of both days.
  DateTime? _customFrom;
  DateTime? _customTo;

  /// Pinned "now" for display logic (see the widget's `now`
  /// field): the report period, the dues snapshot and the
  /// initial month all read this, never the real clock directly.
  int get _nowMillis => (widget.now ?? DateTime.now)().millisecondsSinceEpoch;

  /// Start (inclusive) and end (exclusive) epoch millis of the
  /// selected period, plus its Persian label.
  ({int startMillis, int endMillis, String label}) get _reportRange {
    final now = jalaliFromMillis(_nowMillis);
    switch (_periodKind) {
      case 'lastMonth':
        var jy = now.jy;
        var jm = now.jm - 1;
        if (jm < 1) {
          jm = 12;
          jy -= 1;
        }
        final range = jalaliMonthRange(jy, jm);
        return (
          startMillis: range.startMillis,
          endMillis: range.endMillis,
          label: '${jalaliMonthNamesFa[jm - 1]} ${toFaDigits('$jy')}',
        );
      case 'fiscalYear':
        final start = jalaliToMillis(now.jy, 1, 1);
        final end = jalaliToMillis(now.jy + 1, 1, 1);
        return (
          startMillis: start,
          endMillis: end,
          label: 'سال مالی ${toFaDigits('${now.jy}')}',
        );
      case 'custom':
        final range = jalaliMonthRange(_reportJy, _reportJm);
        return (
          startMillis: range.startMillis,
          endMillis: range.endMillis,
          label:
              '${jalaliMonthNamesFa[_reportJm - 1]} ${toFaDigits('$_reportJy')}',
        );
      case 'customRange':
        // Custom from-to range (old R-170): both days inclusive.
        final today = (widget.now ?? DateTime.now)();
        final from = _customFrom ?? today;
        final to = _customTo ?? today;
        final start =
            DateTime(from.year, from.month, from.day).millisecondsSinceEpoch;
        final end = DateTime(to.year, to.month, to.day).millisecondsSinceEpoch +
            24 * 60 * 60 * 1000;
        return (
          startMillis: start,
          endMillis: end,
          label:
              '${formatJalaliDateMillis(start)} تا ${formatJalaliDateMillis(end - 1)}',
        );
      case 'month':
      default:
        final range = jalaliMonthRange(now.jy, now.jm);
        return (
          startMillis: range.startMillis,
          endMillis: range.endMillis,
          label: '${jalaliMonthNamesFa[now.jm - 1]} ${toFaDigits('${now.jy}')}',
        );
    }
  }

  /// Exports one report to an Excel file (old R-170, R-180) and
  /// tells the owner where it was saved.
  Future<void> _exportReport(String which) async {
    final range = _reportRange;
    // Latin file stamp (Jalali year-month), so the name is safe on
    // every filesystem; the Persian period label lives inside the
    // file.
    final now = jalaliFromMillis(DateTime.now().millisecondsSinceEpoch);
    String dateStamp(DateTime d) =>
        '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';
    final stamp = _periodKind == 'fiscalYear'
        ? 'fy-${now.jy}'
        : _periodKind == 'custom'
            ? '$_reportJy-${_reportJm.toString().padLeft(2, '0')}'
            : _periodKind == 'customRange' &&
                    _customFrom != null &&
                    _customTo != null
                ? 'range-${dateStamp(_customFrom!)}-${dateStamp(_customTo!)}'
                : '${now.jy}-${now.jm.toString().padLeft(2, '0')}';
    try {
      final List<int> bytes;
      final String fileName;
      switch (which) {
        case 'commissions':
          bytes = buildCommissionExcel(
            deals: _deals,
            periodLabel: range.label,
          );
          fileName = 'paradise-commissions-$stamp.xlsx';
        case 'cashflow':
          bytes = buildCashFlowExcel(
            entries: _entries,
            startMillis: range.startMillis,
            endMillis: range.endMillis,
            periodLabel: range.label,
          );
          fileName = 'paradise-cashflow-$stamp.xlsx';
        case 'dues':
        default:
          bytes = buildDuesExcel(
            obligations: _obligations,
            periodLabel: range.label,
          );
          fileName = 'paradise-dues-$stamp.xlsx';
      }
      final file = await saveReportExcel(fileName: fileName, bytes: bytes);
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'فایل اکسل «${file.path.split('/').last}» در پوشهٔ اسناد برنامه ذخیره شد.',
      );
    } catch (_) {
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'ذخیرهٔ فایل اکسل ناموفق بود.',
        isError: true,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
    final now = jalaliFromMillis(_nowMillis);
    _reportJy = now.jy;
    _reportJm = now.jm;
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await _loadInner();
      if (mounted && _loadError != null) {
        setState(() => _loadError = null);
      }
    } catch (_) {
      // Error state, never skeleton-forever or fake zeros
      // (audit F-41).
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = 'خطا در خواندن اطلاعات ذخیره‌شده';
        });
      }
    }
  }

  Future<void> _loadInner() async {
    final entries = await widget.store.loadJournal();
    final deals = await widget.store.loadDeals();
    final obligations = await widget.store.loadObligations();
    final documents = await _ledger.loadDocuments();
    entries.sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _deals = deals;
      _obligations = obligations;
      _documents = documents;
      _loading = false;
    });
  }

  void _shiftMonth(int delta) {
    var jy = _reportJy;
    var jm = _reportJm + delta;
    while (jm > 12) {
      jm -= 12;
      jy += 1;
    }
    while (jm < 1) {
      jm += 12;
      jy -= 1;
    }
    setState(() {
      _reportJy = jy;
      _reportJm = jm;
    });
  }

  Future<void> _addEntry() async {
    String kind = 'income';
    String linkedTransactionId = '';
    String? error;
    final amountController = TextEditingController();
    final descriptionController = TextEditingController();
    final fromController = TextEditingController(text: 'بانک');
    final toController = TextEditingController(text: 'بانک');
    bool dirty() =>
        kind != 'income' ||
        linkedTransactionId.isNotEmpty ||
        amountController.text.trim().isNotEmpty ||
        descriptionController.text.trim().isNotEmpty ||
        fromController.text != 'بانک' ||
        toController.text != 'بانک';
    List<LedgerDocument> linkCandidates() {
      final candidates = _documents.where((d) {
        if (d.kind != 'transaction' || d.rejected) return false;
        return switch (kind) {
          'income' => d.amountRial > 0 && !d.isOwnTransfer,
          'expense' => d.amountRial < 0 && !d.isOwnTransfer,
          _ => d.isOwnTransfer,
        };
      }).toList()
        ..sort((a, b) => (b.smsDateMillis ?? b.createdAtMillis)
            .compareTo(a.smsDateMillis ?? a.createdAtMillis));
      return candidates.take(8).toList();
    }

    final saved = await showParadiseDialog<bool>(
      context: context,
      // Form dialog (audit F-20): no barrier discard; invalid
      // input validates inside and keeps every field.
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDirtyGuard(
          controllers: [
            amountController,
            descriptionController,
            fromController,
            toController,
          ],
          extraDirty: () => kind != 'income' || linkedTransactionId.isNotEmpty,
          resultOnDiscard: false,
          child: ParadiseDialog(
            title: 'تراکنش جدید',
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'نوع',
                    style: ParadiseTypography.label(context.paradisePalette),
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  ParadiseChipRow(
                    children: [
                      for (final option in const [
                        ('income', 'درآمد'),
                        ('expense', 'هزینه'),
                        ('transfer', 'انتقال بین حساب‌های خودم'),
                      ])
                        ParadiseChip(
                          label: option.$2,
                          selected: kind == option.$1,
                          onSelected: (_) => setDialogState(() {
                            kind = option.$1;
                            linkedTransactionId = '';
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseTextField(
                    label: 'مبلغ (تومان)',
                    controller: amountController,
                    keyboardType: TextInputType.number,
                    normalizeDigits: true,
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseTextField(
                    label: 'شرح',
                    controller: descriptionController,
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  if (kind == 'transfer') ...[
                    ParadiseTextField(
                      label: 'از حساب',
                      controller: fromController,
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    ParadiseTextField(
                      label: 'به حساب',
                      controller: toController,
                    ),
                  ] else
                    ParadiseTextField(
                      label: 'حساب',
                      controller:
                          kind == 'income' ? toController : fromController,
                    ),
                  if (kind == 'transfer') ...[
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      'انتقال بین حساب‌های خودم نه درآمد است و نه هزینه.',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                  ],
                  // Journal ↔ bank link (audit F-28): optionally
                  // book this entry against the bank transaction
                  // it records, so reconciliation can verify the
                  // two books instead of double-counting.
                  if (linkCandidates().isNotEmpty) ...[
                    const SizedBox(height: ParadiseSpacing.md),
                    Text(
                      'اتصال به تراکنش بانکی (اختیاری)',
                      style: ParadiseTypography.label(context.paradisePalette),
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    ParadiseChipRow(
                      children: [
                        ParadiseChip(
                          label: 'بدون اتصال',
                          selected: linkedTransactionId.isEmpty,
                          onSelected: (_) =>
                              setDialogState(() => linkedTransactionId = ''),
                        ),
                        for (final doc in linkCandidates())
                          ParadiseChip(
                            label:
                                '${formatJalaliDateMillis(doc.smsDateMillis ?? doc.createdAtMillis)} • ${formatTomanWithUnit(doc.amountRial.abs())}',
                            selected: linkedTransactionId == doc.id,
                            onSelected: (_) => setDialogState(
                                () => linkedTransactionId = doc.id),
                          ),
                      ],
                    ),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      error!,
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ).copyWith(color: context.paradisePalette.danger),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              ParadiseButton(
                label: 'انصراف',
                variant: ParadiseButtonVariant.secondary,
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: dirty(),
                  result: false,
                ),
              ),
              ParadiseButton(
                label: 'ثبت',
                onPressed: () {
                  final checked = validateTomanField(amountController);
                  if (checked.error != null) {
                    setDialogState(() => error = checked.error);
                    return;
                  }
                  final from = fromController.text.trim();
                  final to = toController.text.trim();
                  if ((kind != 'income' && from.isEmpty) ||
                      (kind != 'expense' && to.isEmpty)) {
                    setDialogState(() => error = 'نام حساب را وارد کنید.');
                    return;
                  }
                  if (linkedTransactionId.isNotEmpty) {
                    final linked = _documents
                        .where((d) => d.id == linkedTransactionId)
                        .firstOrNull;
                    if (linked == null ||
                        linked.amountRial.abs() != checked.rial) {
                      setDialogState(() => error =
                          'مبلغ با تراکنش بانکی انتخاب‌شده یکی نیست؛ مبلغ را اصلاح کنید یا اتصال را بردارید.');
                      return;
                    }
                  }
                  Navigator.of(context).pop(true);
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true) return;
    if (!mounted) return;
    final amount = validateTomanField(amountController).rial;
    if (amount == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final description = descriptionController.text.trim().isEmpty
        ? (kind == 'income'
            ? 'درآمد'
            : kind == 'expense'
                ? 'هزینه'
                : 'انتقال')
        : descriptionController.text.trim();
    final JournalEntry entry;
    if (kind == 'income') {
      entry = JournalEntry.income(
        id: newPhase5Id('jrnl'),
        dateMillis: now,
        description: description,
        amountRial: amount,
        toAccount: toController.text.trim(),
        transactionId: linkedTransactionId,
      );
    } else if (kind == 'expense') {
      entry = JournalEntry.expense(
        id: newPhase5Id('jrnl'),
        dateMillis: now,
        description: description,
        amountRial: amount,
        fromAccount: fromController.text.trim(),
        transactionId: linkedTransactionId,
      );
    } else {
      entry = JournalEntry.transfer(
        id: newPhase5Id('jrnl'),
        dateMillis: now,
        description: description,
        amountRial: amount,
        fromAccount: fromController.text.trim(),
        toAccount: toController.text.trim(),
        transactionId: linkedTransactionId,
      );
    }
    final ok = await widget.store.addJournalEntry(entry);
    if (!ok && mounted) {
      showParadiseSnackBar(
        context,
        'تراکنش نامتوازن است و ثبت نشد.',
        isError: true,
      );
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'حسابداری',
        subtitle: _loading || _entries.isEmpty
            ? null
            : '${toFaDigits('${_entries.length}')} تراکنش',
      ),
      body: _loadError != null && !_loading
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
                child: ParadiseErrorState(
                  message: _loadError!,
                  onRetry: () {
                    setState(() {
                      _loading = true;
                      _loadError = null;
                    });
                    _load();
                  },
                ),
              ),
            )
          : _loading
              ? const Padding(
                  padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
                  child: ParadiseSkeletonList(itemCount: 6),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.sm,
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.md,
                      ),
                      child: ParadiseSegmentedTabs(
                        tabs: const [
                          ParadiseSegmentedTab(
                            label: 'تراکنش‌ها',
                            icon: Icons.receipt_long_outlined,
                          ),
                          ParadiseSegmentedTab(
                            label: 'گزارش‌ها',
                            icon: Icons.bar_chart_outlined,
                          ),
                        ],
                        selectedIndex: _tabs.index,
                        onChanged: (index) => _tabs.animateTo(index),
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabs,
                        children: [
                          _journalList(),
                          _reports(),
                        ],
                      ),
                    ),
                  ],
                ),
      // The centred gradient pill FAB, like files/obligations.
      // Hidden only on the genuinely-empty journal tab, where
      // the empty state carries the one CTA; reports keep it.
      floatingActionButton: _loading || (_entries.isEmpty && _tabs.index == 0)
          ? null
          : ParadisePillFab(label: 'تراکنش جدید', onPressed: _addEntry),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }

  Widget _journalList() {
    if (_entries.isEmpty) {
      return Center(
        child: ParadiseEmptyState(
          icon: Icons.receipt_long_outlined,
          title: 'تراکنشی نیست',
          message: 'درآمد، هزینه یا انتقال را با دکمهٔ + ثبت کنید.',
          actionLabel: 'تراکنش جدید',
          onAction: _addEntry,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsetsDirectional.fromSTEB(
        ParadiseSpacing.pagePadding,
        0,
        ParadiseSpacing.pagePadding,
        ParadiseSpacing.fabClearance,
      ),
      itemCount: _entries.length,
      itemBuilder: (context, index) {
        final entry = _entries[index];
        final amount = entry.totalDebits;
        final palette = context.paradisePalette;
        return ParadiseStaggeredEntrance(
          index: index,
          child: Padding(
            padding: const EdgeInsets.only(
              bottom: ParadiseSpacing.cardGap,
            ),
            child: ParadiseCard(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The money-direction mark, now inside the
                  // shared tile motif: the SAME arrows (deposit /
                  // withdrawal direction, not chevrons — they are
                  // explicitly untouched by R-249) on the fixed
                  // financial tone (in = success, out = danger,
                  // transfer = neutral).
                  ParadiseIconTile(
                    icon: entry.kind == 'income'
                        ? Icons.arrow_downward
                        : entry.kind == 'expense'
                            ? Icons.arrow_upward
                            : Icons.swap_horiz_outlined,
                    tone: entry.kind == 'income'
                        ? ParadiseTileTone.success
                        : entry.kind == 'expense'
                            ? ParadiseTileTone.danger
                            : ParadiseTileTone.neutral,
                  ),
                  const SizedBox(width: ParadiseSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.description,
                          style: ParadiseTypography.cardTitle(palette),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${entry.kind == 'income' ? 'درآمد' : entry.kind == 'expense' ? 'هزینه' : 'انتقال'} • ${phase5Date(entry.dateMillis)}',
                          style: ParadiseTypography.caption(palette),
                        ),
                        const SizedBox(height: ParadiseSpacing.hairline),
                        // The amount sits under the title, not
                        // beside it: side by side, the 20 px
                        // amount plus the delete button left the
                        // title ~48 px, so a description wrapped
                        // letter by letter ("انتقا / ل / بین …") on
                        // a 360 px phone (screenshot-pass finding
                        // F-014). Stacked, the title gets the full
                        // column and the amount keeps its full size.
                        // Signed money: income is +, expense is −, a
                        // transfer between the owner's own accounts is
                        // neither, so it stays unsigned.
                        if (entry.kind == 'transfer')
                          ParadiseBalanceText(amountRial: amount)
                        else
                          ParadiseMoneyText(
                            amountRial:
                                entry.kind == 'income' ? amount : -amount,
                            withUnit: true,
                          ),
                      ],
                    ),
                  ),
                  ParadiseIconButton(
                    icon: Icons.delete_outline,
                    tooltip: 'حذف تراکنش',
                    onPressed: () async {
                      final confirmed =
                          await confirmDelete(context, 'حذف تراکنش');
                      if (!confirmed) return;
                      await widget.store.deleteJournalEntry(entry, '');
                      await _load();
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _reports() {
    final palette = context.paradisePalette;
    final range = _reportRange;
    final flow = cashFlowReport(
      _entries,
      range.startMillis,
      range.endMillis,
    );
    // Cash flow per bank account (old R-170).
    final flowByAccount = cashFlowReportByAccount(
      _entries,
      range.startMillis,
      range.endMillis,
    );
    final commission = commissionReport(_deals);
    final now = _nowMillis;
    final dues = upcomingDues(_obligations, now);
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(
        ParadiseSpacing.pagePadding,
        0,
        ParadiseSpacing.pagePadding,
        ParadiseSpacing.fabClearance,
      ),
      children: [
        // One shared changeable period (old R-180): this month /
        // last month / fiscal year / a custom month. Stage 8:
        // labelled chips in the period card, not a dropdown.
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'دورهٔ گزارش',
                style: ParadiseTypography.label(palette),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseChipRow(
                children: [
                  for (final period in const [
                    ('month', 'ماه جاری'),
                    ('lastMonth', 'ماه گذشته'),
                    ('fiscalYear', 'سال مالی جاری'),
                    ('custom', 'ماه دلخواه'),
                    ('customRange', 'بازهٔ دلخواه'),
                  ])
                    ParadiseChip(
                      label: period.$2,
                      selected: _periodKind == period.$1,
                      onSelected: (_) =>
                          setState(() => _periodKind = period.$1),
                    ),
                ],
              ),
              if (_periodKind == 'customRange') ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'از: ${_customFrom == null ? '—' : formatJalaliDateMillis(_customFrom!.millisecondsSinceEpoch)}',
                      ),
                    ),
                    ParadiseTextButton(
                      label: 'تغییر',
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _customFrom ?? DateTime.now(),
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now(),
                        );
                        if (picked != null) {
                          setState(() => _customFrom = picked);
                        }
                      },
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'تا: ${_customTo == null ? '—' : formatJalaliDateMillis(_customTo!.millisecondsSinceEpoch)}',
                      ),
                    ),
                    ParadiseTextButton(
                      label: 'تغییر',
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _customTo ?? DateTime.now(),
                          firstDate: DateTime(2000),
                          lastDate: DateTime.now(),
                        );
                        if (picked != null) {
                          setState(() => _customTo = picked);
                        }
                      },
                    ),
                  ],
                ),
              ] else if (_periodKind == 'custom') ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Month stepper (R-249): labelled text buttons
                    // instead of chevron icons — no arrow mark
                    // anywhere in the app. In RTL the first child
                    // sits on the right, so "next month" is first.
                    ParadiseTextButton(
                      label: 'ماه بعد',
                      onPressed: () => _shiftMonth(1),
                    ),
                    Text(
                      '${jalaliMonthNamesFa[_reportJm - 1]} ${toFaDigits('$_reportJy')}',
                      style: ParadiseTypography.title(palette),
                    ),
                    ParadiseTextButton(
                      label: 'ماه قبل',
                      onPressed: () => _shiftMonth(-1),
                    ),
                  ],
                ),
              ] else ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  range.label,
                  style: ParadiseTypography.title(palette),
                ),
              ],
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'گزارش جریان نقد برای همین دوره است؛ کمیسیون‌ها مجموع کل و سررسیدها وضعیت امروز است.',
                style: ParadiseTypography.caption(palette),
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        ParadiseSectionHeader(
          title: 'گزارش کمیسیون‌ها',
          actionLabel: 'اکسل',
          onAction: () => _exportReport('commissions'),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _moneyRow(
                context,
                'کمیسیون کل',
                ParadiseBalanceText(amountRial: commission.totalRial),
              ),
              _moneyRow(
                context,
                'دریافتی',
                ParadiseBalanceText(
                  amountRial: commission.receivedRial,
                  style: ParadiseTypography.body(palette).copyWith(
                    color: palette.success,
                  ),
                ),
              ),
              if (commission.overReceivedRial > 0)
                _moneyRow(
                  context,
                  'اضافه‌دریافتی',
                  ParadiseBalanceText(
                    amountRial: commission.overReceivedRial,
                    style: ParadiseTypography.body(palette).copyWith(
                      color: palette.warning,
                    ),
                  ),
                ),
              if (commission.paidRial > 0)
                _moneyRow(
                  context,
                  'پرداخت‌شده به همکار',
                  ParadiseBalanceText(amountRial: commission.paidRial),
                ),
              _moneyRow(
                context,
                'مانده',
                ParadiseBalanceText(
                  amountRial: commission.remainingRial,
                  style: ParadiseTypography.body(palette).copyWith(
                    color: commission.remainingRial > 0
                        ? palette.warning
                        : palette.success,
                  ),
                ),
              ),
              const Divider(),
              for (final deal in _deals)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          'فایل ${toFaDigits(deal.propertyCode)}',
                          style: ParadiseTypography.label(palette),
                        ),
                      ),
                      // Two money figures as a Wrap, not a Row: they
                      // do not fit in the remaining width beside the
                      // 110 px file label on a narrow phone — the
                      // second figure drops to its own line instead
                      // of overflowing (see docs/SCREENSHOT_REVIEW.md).
                      // P-6: each figure is glued to its word
                      // ("دریافتی X" / "از Y") inside one Row, so a
                      // wrap breaks between two complete phrases,
                      // never mid-phrase.
                      Expanded(
                        child: Wrap(
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'دریافتی ',
                                  style: ParadiseTypography.body(palette),
                                ),
                                ParadiseBalanceText(
                                  amountRial: deal.receivedCommissionRial,
                                  style: ParadiseTypography.body(palette),
                                ),
                              ],
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  ' از ',
                                  style: ParadiseTypography.body(palette),
                                ),
                                ParadiseBalanceText(
                                  amountRial: deal.totalCommissionRial,
                                  style: ParadiseTypography.body(palette),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        ParadiseSectionHeader(
          title: 'گزارش جریان نقد',
          actionLabel: 'اکسل',
          onAction: () => _exportReport('cashflow'),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _moneyRow(
                context,
                'درآمد',
                ParadiseBalanceText(
                  amountRial: flow.incomeRial,
                  style: ParadiseTypography.body(palette).copyWith(
                    color: palette.success,
                  ),
                ),
              ),
              _moneyRow(
                context,
                'هزینه',
                ParadiseBalanceText(
                  amountRial: flow.expenseRial,
                  style: ParadiseTypography.body(palette).copyWith(
                    color: palette.danger,
                  ),
                ),
              ),
              _moneyRow(
                context,
                'خالص',
                ParadiseMoneyText(
                  amountRial: flow.netRial,
                  withUnit: true,
                ),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'انتقال بین حساب‌های خودم در درآمد و هزینه حساب نمی‌شود.',
                style: ParadiseTypography.caption(palette),
              ),
              if (flowByAccount.isNotEmpty) ...[
                const Divider(),
                Text(
                  'به تفکیک حساب',
                  style: ParadiseTypography.label(palette),
                ),
                const SizedBox(height: ParadiseSpacing.xs),
                for (final account
                    in flowByAccount.entries.toList()
                      ..sort((a, b) => a.key.compareTo(b.key)))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 110,
                          child: Text(
                            account.key,
                            style: ParadiseTypography.label(palette),
                          ),
                        ),
                        // Income / expense / net as a Wrap, not a
                        // Row: three money figures do not fit beside
                        // the 110 px account label on a narrow phone.
                        Expanded(
                          child: Wrap(
                            children: [
                              Text(
                                'درآمد ',
                                style: ParadiseTypography.body(palette),
                              ),
                              ParadiseBalanceText(
                                amountRial: account.value.incomeRial,
                                style:
                                    ParadiseTypography.body(palette).copyWith(
                                  color: palette.success,
                                ),
                              ),
                              Text(
                                ' • هزینه ',
                                style: ParadiseTypography.body(palette),
                              ),
                              ParadiseBalanceText(
                                amountRial: account.value.expenseRial,
                                style:
                                    ParadiseTypography.body(palette).copyWith(
                                  color: palette.danger,
                                ),
                              ),
                              Text(
                                ' • خالص ',
                                style: ParadiseTypography.body(palette),
                              ),
                              ParadiseMoneyText(
                                amountRial: account.value.netRial,
                                withUnit: true,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        // Journal ↔ bank reconciliation (audit F-28): the two
        // books checked against each other for this period.
        Builder(builder: (context) {
          final recon = journalReconciliation(
            _entries,
            _documents,
            range.startMillis,
            range.endMillis,
          );
          final matched = recon.incomeDifferenceRial == 0 &&
              recon.expenseDifferenceRial == 0 &&
              recon.mismatchedLinkCount == 0;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const ParadiseSectionHeader(
                title: 'مطابقت دفتر روزنامه با تراکنش‌های بانکی',
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _moneyRow(
                      context,
                      'درآمد بانکی',
                      ParadiseBalanceText(amountRial: recon.ledgerIncomeRial),
                    ),
                    _moneyRow(
                      context,
                      'هزینهٔ بانکی',
                      ParadiseBalanceText(amountRial: recon.ledgerExpenseRial),
                    ),
                    _moneyRow(
                      context,
                      'اختلاف درآمد',
                      ParadiseMoneyText(
                        amountRial: recon.incomeDifferenceRial,
                        withUnit: true,
                      ),
                    ),
                    _moneyRow(
                      context,
                      'اختلاف هزینه',
                      ParadiseMoneyText(
                        amountRial: recon.expenseDifferenceRial,
                        withUnit: true,
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      matched
                          ? 'دفتر روزنامه با تراکنش‌های بانکی این دوره مطابق است.'
                          : 'دفتر روزنامه با تراکنش‌های بانکی این دوره اختلاف دارد؛ '
                              '${toFaDigits('${recon.unlinkedCount}')} ثبت بدون اتصال بانکی و '
                              '${toFaDigits('${recon.mismatchedLinkCount}')} اتصال ناسازگار است.',
                      style: ParadiseTypography.caption(palette),
                    ),
                  ],
                ),
              ),
            ],
          );
        }),
        const SizedBox(height: ParadiseSpacing.cardGap),
        ParadiseSectionHeader(
          title: 'گزارش سررسیدها',
          actionLabel: 'اکسل',
          onAction: () => _exportReport('dues'),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (dues.isEmpty)
                Text(
                  'تعهد بازی نیست.',
                  style: ParadiseTypography.body(palette),
                )
              else
                for (final due in dues.take(20))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                due.title,
                                style: ParadiseTypography.body(palette),
                              ),
                              Text(
                                phase5Date(due.dueDateMillis),
                                style: ParadiseTypography.caption(palette),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: ParadiseSpacing.sm),
                        ParadiseBalanceText(
                          amountRial: due.remainingRial,
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Label + value row matching the [phase5InfoRow] label width.
Widget _moneyRow(BuildContext context, String label, Widget value) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: ParadiseTypography.label(context.paradisePalette),
          ),
        ),
        Expanded(child: value),
      ],
    ),
  );
}
