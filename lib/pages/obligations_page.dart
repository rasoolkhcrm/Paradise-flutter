// Obligations page (R-015, R-016; old R-105, R-152..R-154, R-165,
// R-178, R-104; R-332 stage 6 redesign).
//
// ONE page with three tabs (cheques / installments / debts),
// rebuilt to the owner-approved prototype (05-commitments.png):
// «تعهدات» header with a plus button, the pill search with live
// filtering, the segmented tabs, the two-half due-summary bar
// (overdue / due this week, real totals for the visible tab),
// and clean row cards whose circular tick on the right settles
// or reopens the obligation in place. Tapping a row opens its
// actions sheet: partial settlement, bounced, settlement
// history and delete — every existing flow kept, only the
// presentation changed. Filters (due range incl. custom,
// status) and sort live in the filter sheet, never a chip wall.
// Debts are first-class records: partial or full settlement with
// a live remaining balance (old R-153). Due alerts: 7 days,
// cheques 3 days (old R-104).
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/reason_sheet.dart';

const Map<String, String> _kindLabels = {
  'cheque': 'چک',
  'installment': 'قسط',
  'debt': 'بدهی',
};

const List<String> _kinds = ['cheque', 'installment', 'debt'];

class ObligationsPage extends StatefulWidget {
  const ObligationsPage(
      {super.key,
      required this.store,
      this.scrollToTopSignal,
      this.now,
      this.autoOpenAdd = false,
      this.initialBankName = ''});

  final Phase5Store store;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  /// Clock for the summary bar, the filters and the due badges
  /// (screenshot review V2, clock drift): defaults to the real
  /// clock. Tests pass a fixed "today" so the seeded due dates
  /// never shift the goldens when the real day rolls over. Write
  /// paths (settlement timestamps) still use the real clock.
  final DateTime Function()? now;

  /// Opens the «نوع جدید» dialog for the visible tab right
  /// after the first load (R-331/R-332: the dashboard quick
  /// action «چک جدید»). One-shot: a refresh or a later tab
  /// switch never re-opens it.
  final bool autoOpenAdd;

  /// Bank pre-filled in the auto-opened new-cheque dialog (the
  /// dashboard's bank-picker sheet choice). Empty leaves the
  /// bank field blank, exactly as before.
  final String initialBankName;

  @override
  State<ObligationsPage> createState() => _ObligationsPageState();
}

class _ObligationsPageState extends State<ObligationsPage> {
  final ScrollController _scrollController = ScrollController();
  int _tabIndex = 0;
  List<Obligation> _obligations = [];
  bool _loading = true;
  String? _loadError;
  String _statusFilter = 'all';
  String _query = '';
  final _searchController = TextEditingController();

  /// Sort order (old R-178): nearest due first, latest due first,
  /// or by remaining amount.
  String _sort = 'dueSoon';

  /// Due-range filter (old R-178): all / today / this week / this
  /// month / a custom from-to range.
  String _dueRange = 'all';
  DateTime? _customFrom;
  DateTime? _customTo;

  /// True once the [autoOpenAdd] dialog has fired — one-shot.
  bool _addAutoOpened = false;

  @override
  void initState() {
    super.initState();
    widget.scrollToTopSignal?.addListener(_scrollToTop);
    _load();
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// Pinned "now" for display logic (see the widget's `now`
  /// field): the summary, the filters and the due badges all read
  /// this, never the real clock directly.
  int get _nowMillis => (widget.now ?? DateTime.now)().millisecondsSinceEpoch;

  /// Whole calendar days from today to [dueMillis] (negative =
  /// overdue). The badge and the summary bar count days the way
  /// the prototype does — by calendar day, not by the hour.
  int _dayDiff(int dueMillis) {
    const dayMillis = 24 * 60 * 60 * 1000;
    final now = DateTime.fromMillisecondsSinceEpoch(_nowMillis);
    final todayStart =
        DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final due = DateTime.fromMillisecondsSinceEpoch(dueMillis);
    final dueStart =
        DateTime(due.year, due.month, due.day).millisecondsSinceEpoch;
    return (dueStart - todayStart) ~/ dayMillis;
  }

  /// «سررسید ۱۸ آذر» — the year is named only when the due date
  /// falls in a different Jalali year than today (prototype).
  String _dueDateLabel(int dueMillis) {
    final due = jalaliFromMillis(dueMillis);
    final today = jalaliFromMillis(_nowMillis);
    if (due.jy == today.jy) {
      return 'سررسید ${toFaDigits('${due.jd}')} '
          '${jalaliMonthNamesFa[due.jm - 1]}';
    }
    return 'سررسید ${phase5Date(dueMillis)}';
  }

  /// Scrolls the page to the top (R-212f).
  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: ParadiseMotion.fast,
      curve: ParadiseMotion.easeOut,
    );
  }

  /// Switches to tab [index] and back to the top of the list, so
  /// the new section always opens on its summary.
  void _switchTab(int index) {
    if (index == _tabIndex) return;
    setState(() => _tabIndex = index);
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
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
    final obligations = await widget.store.loadObligations();
    if (!mounted) return;
    setState(() {
      _obligations = obligations;
      _loading = false;
    });
    // The dashboard «چک جدید» shortcut (R-331/R-332): once the list
    // is on screen, open the add dialog for the visible tab.
    // Post-frame so the dialog lands on the fully built page.
    if (widget.autoOpenAdd && !_addAutoOpened) {
      _addAutoOpened = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _addObligation();
        }
      });
    }
  }

  String get _currentKind => _kinds[_tabIndex];

  /// Every obligation of the visible tab, before search/filters:
  /// the summary bar and the empty-state choice read this.
  List<Obligation> get _tabItems =>
      _obligations.where((o) => o.kind == _currentKind).toList();

  /// How many sheet filters differ from their defaults — the
  /// badge on the filter button.
  int get _activeFilterCount =>
      (_dueRange != 'all' ? 1 : 0) +
      (_statusFilter != 'all' ? 1 : 0) +
      (_sort != 'dueSoon' ? 1 : 0);

  List<Obligation> _visible(String kind) {
    final now = _nowMillis;
    final customStart = _customFrom == null
        ? null
        : DateTime(_customFrom!.year, _customFrom!.month, _customFrom!.day)
            .millisecondsSinceEpoch;
    final customEnd = _customTo == null
        ? null
        : DateTime(_customTo!.year, _customTo!.month, _customTo!.day)
                .millisecondsSinceEpoch +
            24 * 60 * 60 * 1000;
    final inRange = filterObligationsByDueRange(
      _obligations,
      _dueRange,
      now,
      customStartMillis: customStart,
      customEndMillis: customEnd,
    ).map((o) => o.id).toSet();
    return _obligations.where((o) {
      if (o.kind != kind) return false;
      if (!inRange.contains(o.id)) return false;
      if (_statusFilter == 'open' && o.isSettled) return false;
      if (_statusFilter == 'settled' && !o.isSettled) return false;
      if (_statusFilter == 'overdue' &&
          !(o.dueDateMillis < now && !o.isSettled)) {
        return false;
      }
      if (_query.isNotEmpty) {
        final q = normalizeDigits(_query);
        final hay = normalizeDigits(
          '${o.title} ${o.personName} ${o.bankName} ${o.chequeNumber}',
        );
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList()
      ..sort((a, b) {
        switch (_sort) {
          case 'dueLate':
            return b.dueDateMillis.compareTo(a.dueDateMillis);
          case 'amountHigh':
            return b.remainingRial.compareTo(a.remainingRial);
          case 'amountLow':
            return a.remainingRial.compareTo(b.remainingRial);
          case 'dueSoon':
          default:
            return a.dueDateMillis.compareTo(b.dueDateMillis);
        }
      });
  }

  Future<void> _addObligation() async {
    final kind = _currentKind;
    final titleController = TextEditingController();
    final personController = TextEditingController();
    final amountController = TextEditingController();
    // Per-kind fields (old R-152): cheque number + bank for
    // cheques, installment count for installments.
    final chequeNumberController = TextEditingController();
    final bankController = TextEditingController(text: widget.initialBankName);
    final installmentCountController = TextEditingController();
    DateTime due = DateTime.now().add(const Duration(days: 30));
    final initialDue = due;
    var direction = 'payable';
    String? error;
    bool dirty() => direction != 'payable' || due != initialDue;
    final saved = await showParadiseDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDirtyGuard(
          controllers: [
            titleController,
            personController,
            amountController,
            chequeNumberController,
            bankController,
            installmentCountController,
          ],
          extraDirty: dirty,
          resultOnDiscard: false,
          child: ParadiseDialog(
            title: '${_kindLabels[kind]} جدید',
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ParadiseChipRow(
                    children: [
                      ParadiseChip(
                        label: 'بدهی من',
                        selected: direction == 'payable',
                        onSelected: (_) =>
                            setDialogState(() => direction = 'payable'),
                      ),
                      ParadiseChip(
                        label: 'طلب من',
                        selected: direction == 'receivable',
                        onSelected: (_) =>
                            setDialogState(() => direction = 'receivable'),
                      ),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseTextField(
                    label: 'عنوان',
                    controller: titleController,
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseTextField(
                    label: 'طرف حساب',
                    controller: personController,
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseTextField(
                    label: 'مبلغ (تومان)',
                    controller: amountController,
                    keyboardType: TextInputType.number,
                    normalizeDigits: true,
                  ),
                  if (kind == 'cheque') ...[
                    const SizedBox(height: ParadiseSpacing.md),
                    ParadiseTextField(
                      label: 'شمارهٔ چک',
                      controller: chequeNumberController,
                      keyboardType: TextInputType.number,
                      normalizeDigits: true,
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    ParadiseTextField(
                      label: 'بانک',
                      controller: bankController,
                    ),
                  ],
                  if (kind == 'installment') ...[
                    const SizedBox(height: ParadiseSpacing.md),
                    ParadiseTextField(
                      label: 'تعداد اقساط',
                      controller: installmentCountController,
                      keyboardType: TextInputType.number,
                      normalizeDigits: true,
                    ),
                  ],
                  const SizedBox(height: ParadiseSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'سررسید: ${phase5Date(due.millisecondsSinceEpoch)}',
                        ),
                      ),
                      ParadiseTextButton(
                        label: 'تغییر',
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: due,
                            firstDate: DateTime.now(),
                            lastDate:
                                DateTime.now().add(const Duration(days: 3650)),
                          );
                          if (picked != null) {
                            setDialogState(() => due = picked);
                          }
                        },
                      ),
                    ],
                  ),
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
                  dirty: dirty() ||
                      titleController.text.isNotEmpty ||
                      personController.text.isNotEmpty ||
                      amountController.text.isNotEmpty ||
                      chequeNumberController.text.isNotEmpty ||
                      bankController.text != widget.initialBankName ||
                      installmentCountController.text.isNotEmpty,
                  result: false,
                ),
              ),
              ParadiseButton(
                label: 'ذخیره',
                onPressed: () {
                  final checked = validateTomanField(amountController);
                  if (checked.error != null) {
                    setDialogState(() => error = checked.error);
                    return;
                  }
                  if (kind == 'installment' &&
                      installmentCountController.text.trim().isNotEmpty) {
                    final count = int.tryParse(normalizeDigits(
                        installmentCountController.text.trim()));
                    if (count == null || count < 1) {
                      setDialogState(() => error = 'تعداد اقساط معتبر نیست.');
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
    final installmentCount =
        int.tryParse(normalizeDigits(installmentCountController.text.trim()));
    final now = DateTime.now().millisecondsSinceEpoch;
    await widget.store.upsertObligation(
      Obligation(
        id: newPhase5Id('obl'),
        kind: kind,
        title: titleController.text.trim().isEmpty
            ? _kindLabels[kind]!
            : titleController.text.trim(),
        amountRial: amount,
        dueDateMillis: due.millisecondsSinceEpoch,
        personName: personController.text.trim(),
        personId: personIdForName(personController.text.trim()),
        chequeNumber: normalizeDigits(chequeNumberController.text.trim()),
        bankName: bankController.text.trim(),
        installmentCount: installmentCount != null && installmentCount > 0
            ? installmentCount
            : 0,
        direction: direction,
        createdAtMillis: now,
        updatedAtMillis: now,
      ),
    );
    await _load();
  }

  /// The tick toggle (prototype .due-check): an open obligation
  /// settles its full remaining balance in place through the
  /// existing settle() rule (history record appended, old
  /// R-153/R-178); a settled one reopens by undoing its last
  /// settlement record, so the toggle is its own exact inverse.
  /// Partial settlement stays reachable from the row sheet.
  Future<void> _toggleSettled(Obligation obligation) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (obligation.isSettled) {
      await widget.store.upsertObligation(_reopened(obligation, now));
      await _load();
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        '${obligation.title} به حالت باز برگشت',
      );
    } else {
      await widget.store.upsertObligation(
        obligation.settle(obligation.remainingRial, now),
      );
      await _load();
      if (!mounted) return;
      showParadiseSnackBar(context, '${obligation.title} تسویه شد');
    }
  }

  /// The inverse of one settle() call: the last history record
  /// is removed and its amount returns to the remaining balance.
  /// A legacy settled record with no history reopens in full.
  Obligation _reopened(Obligation obligation, int nowMillis) {
    final settlements = [...obligation.settlements];
    var paid = obligation.paidRial;
    if (settlements.isNotEmpty) {
      paid -= settlements.removeLast().amountRial;
      if (paid < 0) paid = 0;
    } else {
      paid = 0;
    }
    return Obligation(
      id: obligation.id,
      kind: obligation.kind,
      title: obligation.title,
      amountRial: obligation.amountRial,
      paidRial: paid,
      dueDateMillis: obligation.dueDateMillis,
      personName: obligation.personName,
      personId: obligation.personId,
      dealId: obligation.dealId,
      propertyId: obligation.propertyId,
      sourceTransactionId: obligation.sourceTransactionId,
      status: paid > 0 ? 'partial' : 'pending',
      notes: obligation.notes,
      chequeNumber: obligation.chequeNumber,
      bankName: obligation.bankName,
      installmentCount: obligation.installmentCount,
      settlements: settlements,
      direction: obligation.direction,
      createdAtMillis: obligation.createdAtMillis,
      updatedAtMillis: nowMillis,
    );
  }

  /// Partial (or full) settlement dialog (old R-153), reached
  /// from the row sheet — unchanged semantics.
  Future<void> _settle(Obligation obligation) async {
    final seededAmountText = (obligation.remainingRial ~/ 10).toString();
    final amountController = TextEditingController(text: seededAmountText);
    String? error;
    final saved = await showParadiseDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDirtyGuard(
          controllers: [amountController],
          resultOnDiscard: false,
          child: ParadiseDialog(
            title: 'تسویه',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      'مانده: ',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                    ParadiseBalanceText(
                      amountRial: obligation.remainingRial,
                      style: ParadiseTypography.body(context.paradisePalette),
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseTextField(
                  label: 'مبلغ تسویه (تومان)',
                  controller: amountController,
                  keyboardType: TextInputType.number,
                  normalizeDigits: true,
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  'تسویهٔ کامل، تعهد را «تسویه‌شده» می‌کند؛ تسویهٔ جزئی مانده را زنده نگه می‌دارد.',
                  style: ParadiseTypography.caption(context.paradisePalette),
                ),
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
            actions: [
              ParadiseButton(
                label: 'انصراف',
                variant: ParadiseButtonVariant.secondary,
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: amountController.text != seededAmountText,
                  result: false,
                ),
              ),
              ParadiseButton(
                label: 'ثبت تسویه',
                onPressed: () {
                  // Validate inside (audit F-20): an invalid or
                  // over-remaining amount keeps the dialog and its
                  // field instead of closing then complaining.
                  final int? amount;
                  if (moneyFieldUnchanged(
                      amountController.text, seededAmountText)) {
                    amount = obligation.remainingRial;
                  } else {
                    final checked = validateTomanField(amountController);
                    if (checked.error != null) {
                      setDialogState(() => error = checked.error);
                      return;
                    }
                    amount = checked.rial;
                  }
                  if (amount == null || amount > obligation.remainingRial) {
                    setDialogState(
                        () => error = 'مبلغ تسویه بیشتر از مانده است.');
                    return;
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
    final amount = readTomanFieldPreserving(
      context,
      amountController,
      seededText: seededAmountText,
      seededRial: obligation.remainingRial,
    );
    if (amount == null) return;
    try {
      final settled = obligation.settle(
        amount,
        DateTime.now().millisecondsSinceEpoch,
      );
      await widget.store.upsertObligation(settled);
      await _load();
    } on ArgumentError {
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'مبلغ تسویه بیشتر از مانده است.',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final items = _visible(_currentKind);
    final tabHasItems = _tabItems.isNotEmpty;
    // Wide windows keep the prototype column centred (the stage
    // 4/5 pattern) instead of stretching row cards edge to edge.
    final double sidePadding = () {
      final width = MediaQuery.sizeOf(context).width;
      final extra = (width - 820) / 2;
      return extra > ParadiseSpacing.pagePadding
          ? extra
          : ParadiseSpacing.pagePadding;
    }();
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              sidePadding,
              ParadiseSpacing.pagePadding + MediaQuery.paddingOf(context).top,
              sidePadding,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Page head (prototype .page-head): the title at
                // the reading start, the plain plus at the far
                // corner opening the new-obligation flow for the
                // visible tab.
                Row(
                  children: [
                    Text(
                      'تعهدات',
                      style: ParadiseTypography.title(palette),
                    ),
                    const Spacer(),
                    Semantics(
                      button: true,
                      label: '${_kindLabels[_currentKind]} جدید',
                      child: IconButton(
                        icon: const Icon(Icons.add, size: 26),
                        color: palette.textHeading,
                        tooltip: '${_kindLabels[_currentKind]} جدید',
                        constraints: const BoxConstraints.tightFor(
                          width: ParadiseTargets.min,
                          height: ParadiseTargets.min,
                        ),
                        onPressed: _addObligation,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                // Pill search with live filtering (prototype
                // .due-search) beside the filter button — the
                // stage-5 pattern that keeps due-range, status
                // and sort in a sheet, never a chip wall.
                Row(
                  children: [
                    Expanded(
                      child: ParadiseSearchField(
                        controller: _searchController,
                        hint: 'جستجو در تعهدات...',
                        semanticLabel: 'جستجو در تعهدات',
                        pill: true,
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ParadiseFilterButton(
                      activeCount: _activeFilterCount,
                      onPressed: _openFilterSheet,
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseSegmentedTabs(
                  tabs: const [
                    ParadiseSegmentedTab(
                      label: 'چک‌ها',
                      icon: Icons.receipt_outlined,
                    ),
                    ParadiseSegmentedTab(
                      label: 'اقساط',
                      icon: Icons.calendar_month_outlined,
                    ),
                    ParadiseSegmentedTab(
                      label: 'بدهی‌ها',
                      icon: Icons.description_outlined,
                    ),
                  ],
                  selectedIndex: _tabIndex,
                  onChanged: _switchTab,
                ),
              ],
            ),
          ),
          Expanded(
            child: _loadError != null && !_loading
                ? Center(
                    child: Padding(
                      padding:
                          const EdgeInsets.all(ParadiseSpacing.pagePadding),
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
                    ? Padding(
                        padding: EdgeInsetsDirectional.fromSTEB(
                          sidePadding,
                          ParadiseSpacing.lg,
                          sidePadding,
                          0,
                        ),
                        child: const ParadiseSkeletonList(itemCount: 5),
                      )
                    : ListView(
                        controller: _scrollController,
                        // Bottom padding clears the floating bottom
                        // nav and the pill FAB (R-242 safe zone).
                        padding: EdgeInsetsDirectional.fromSTEB(
                          sidePadding,
                          14,
                          sidePadding,
                          ParadiseSpacing.fabClearance +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        children: [
                          // The due-summary bar tops the list whenever
                          // the tab holds anything — its totals are
                          // the tab's, independent of search/filters.
                          if (tabHasItems) ...[
                            _summaryBar(),
                            const SizedBox(height: ParadiseSpacing.md),
                          ],
                          if (items.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: ParadiseSpacing.lg,
                              ),
                              child: _emptyStateFor(_currentKind),
                            )
                          else
                            for (var i = 0; i < items.length; i++)
                              ParadiseStaggeredEntrance(
                                index: i,
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: ParadiseSpacing.cardGap,
                                  ),
                                  child: _obligationRow(items[i]),
                                ),
                              ),
                        ],
                      ),
          ),
        ],
      ),
      // The dark pill FAB (prototype .fab), labelled for the
      // visible tab. Hidden while the tab is genuinely empty —
      // the empty state already carries the one creation CTA.
      floatingActionButton: _loading || !tabHasItems
          ? null
          : ParadisePillFab(
              label: '${_kindLabels[_currentKind]} جدید',
              onPressed: _addObligation,
            ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }

  /// The two-half due-summary bar (prototype .due-summary):
  /// overdue on the reading-start side, due-this-week after the
  /// divider. Real remaining totals and counts for the visible
  /// tab; zeros render honestly when nothing is due.
  Widget _summaryBar() {
    final palette = context.paradisePalette;
    final open = _tabItems
        .where((o) => !o.isSettled && o.direction != 'receivable')
        .toList();
    // dueDateMillis == 0 means "no due date" (the model guard,
    // Obligation.isOverdue): never overdue, never due this
    // week (audit Low, batch 11 — the summary used to count
    // it as ~20000 days overdue while the model said not).
    final overdue = open
        .where((o) => o.dueDateMillis != 0 && _dayDiff(o.dueDateMillis) < 0)
        .toList();
    final week = open.where((o) {
      if (o.dueDateMillis == 0) return false;
      final diff = _dayDiff(o.dueDateMillis);
      return diff >= 0 && diff <= 7;
    }).toList();
    int total(List<Obligation> list) =>
        list.fold(0, (sum, o) => sum + o.remainingRial);
    // Receivables are not silently dropped (audit F-41): the
    // two halves are amounts to PAY; what others owe the owner
    // gets its own labelled line under them.
    final receivables = _tabItems
        .where((o) => !o.isSettled && o.direction == 'receivable')
        .toList();
    return ParadiseCard(
      padding: const EdgeInsets.symmetric(
        horizontal: ParadiseSpacing.lg,
        vertical: 15,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _summaryHalf(
                    icon: Icons.warning_amber_outlined,
                    iconBackground: palette.dangerSoft,
                    iconColor: palette.danger,
                    label: 'سررسیدگذشته',
                    amountRial: total(overdue),
                    amountColor: palette.danger,
                    countLine:
                        '${toFaDigits('${overdue.length}')} مورد تسویه‌نشده',
                  ),
                ),
                VerticalDivider(
                  width: ParadiseSpacing.xl,
                  thickness: 1,
                  color: palette.borderSoft,
                ),
                Expanded(
                  child: _summaryHalf(
                    icon: Icons.calendar_month_outlined,
                    iconBackground: palette.primarySoft,
                    iconColor: palette.primary,
                    label: 'سررسید این هفته',
                    amountRial: total(week),
                    amountColor: palette.text,
                    countLine:
                        '${toFaDigits('${week.length}')} مورد تا ۷ روز آینده',
                  ),
                ),
              ],
            ),
          ),
          if (receivables.isNotEmpty) ...[
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              'طلب شما از دیگران: ${formatTomanWithUnit(total(receivables))} (${toFaDigits('${receivables.length}')} مورد) — در دو عدد بالا حساب نشده است.',
              style: ParadiseTypography.caption(palette).copyWith(
                color: palette.success,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// One half of the summary bar: icon square + label, the total
  /// with its unit after it, and the count line under it.
  Widget _summaryHalf({
    required IconData icon,
    required Color iconBackground,
    required Color iconColor,
    required String label,
    required int amountRial,
    required Color amountColor,
    required String countLine,
  }) {
    final palette = context.paradisePalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: iconBackground,
                borderRadius: const BorderRadius.all(
                  Radius.circular(9),
                ),
              ),
              child: Icon(icon, size: 15, color: iconColor),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                style: ParadiseTypography.label(palette).copyWith(
                  color: palette.textSecondary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        // FittedBox: a nine-digit total plus its unit must never
        // ellipsize the unit away at 360 px (the stage-5 money
        // rule); it scales down a touch instead.
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: formatToman(amountRial),
                  style: TextStyle(
                    fontFamily: ParadiseTypography.fontFamily,
                    fontSize: 15.5,
                    height: 1.4,
                    fontWeight: FontWeight.w800,
                    color: amountColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(
                  text: ' تومان',
                  style: TextStyle(
                    fontFamily: ParadiseTypography.fontFamily,
                    fontSize: 11.5,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ),
            maxLines: 1,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          countLine,
          style: ParadiseTypography.caption(palette).copyWith(
            color: palette.textTertiary,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  /// The filter sheet (old R-178): due range (incl. the custom
  /// from/to pickers), status and sort — everything the old chip
  /// wall carried, in one sheet. Applies live as chips tap.
  Future<void> _openFilterSheet() async {
    await showParadiseSheet<void>(
      context: context,
      title: 'فیلتر تعهدات',
      child: StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          void apply(VoidCallback change) {
            setState(change);
            setSheetState(() {});
          }

          final palette = sheetContext.paradisePalette;
          Widget sectionTitle(String text) => Padding(
                padding: const EdgeInsets.only(
                  top: ParadiseSpacing.lg,
                  bottom: ParadiseSpacing.sm,
                ),
                child: Text(
                  text,
                  style: ParadiseTypography.label(palette).copyWith(
                    color: palette.text,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              sectionTitle('سررسید'),
              ParadiseChipRow(
                children: [
                  for (final range in const [
                    ('all', 'همه سررسیدها'),
                    ('today', 'امروز'),
                    ('week', 'این هفته'),
                    ('month', 'این ماه'),
                    ('custom', 'بازهٔ دلخواه'),
                  ])
                    ParadiseChip(
                      label: range.$2,
                      selected: _dueRange == range.$1,
                      onSelected: (_) => apply(() => _dueRange = range.$1),
                    ),
                ],
              ),
              if (_dueRange == 'custom') ...[
                const SizedBox(height: ParadiseSpacing.md),
                _customRangeCard(apply),
              ],
              sectionTitle('وضعیت'),
              ParadiseChipRow(
                children: [
                  for (final status in const [
                    ('all', 'همه'),
                    ('open', 'باز'),
                    ('overdue', 'سررسیدگذشته'),
                    ('settled', 'تسویه‌شده'),
                  ])
                    ParadiseChip(
                      label: status.$2,
                      selected: _statusFilter == status.$1,
                      onSelected: (_) => apply(() => _statusFilter = status.$1),
                    ),
                ],
              ),
              sectionTitle('مرتب‌سازی'),
              ParadiseChipRow(
                children: [
                  for (final entry in _sortLabels.entries)
                    ParadiseChip(
                      label: entry.value,
                      selected: _sort == entry.key,
                      onSelected: (_) => apply(() => _sort = entry.key),
                    ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.xl),
              Row(
                children: [
                  Expanded(
                    child: ParadiseButton(
                      label: 'حذف فیلترها',
                      variant: ParadiseButtonVariant.outline,
                      fullWidth: true,
                      onPressed: () => apply(() {
                        _dueRange = 'all';
                        _statusFilter = 'all';
                        _sort = 'dueSoon';
                        _customFrom = null;
                        _customTo = null;
                      }),
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: ParadiseButton(
                      label: 'نمایش نتایج',
                      fullWidth: true,
                      onPressed: () => Navigator.of(sheetContext).pop(),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  /// Custom due-range pickers (old R-178): two tappable date
  /// cells in one card, inside the filter sheet. The dates and
  /// bounds are exactly as before.
  Widget _customRangeCard(void Function(VoidCallback) apply) {
    return ParadiseCard(
      child: Row(
        children: [
          Expanded(
            child: _customDateCell(
              'از',
              _customFrom,
              () => _pickCustomDate(true, apply),
            ),
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: _customDateCell(
              'تا',
              _customTo,
              () => _pickCustomDate(false, apply),
            ),
          ),
        ],
      ),
    );
  }

  Widget _customDateCell(String label, DateTime? date, VoidCallback onTap) {
    final palette = context.paradisePalette;
    return InkWell(
      onTap: onTap,
      borderRadius: const BorderRadius.all(
        Radius.circular(ParadiseRadii.inner),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ParadiseSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: ParadiseTypography.caption(palette)),
            const SizedBox(height: ParadiseSpacing.xs),
            Text(
              date == null ? '—' : phase5Date(date.millisecondsSinceEpoch),
              style: ParadiseTypography.body(palette),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickCustomDate(
    bool isFrom,
    void Function(VoidCallback) apply,
  ) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: (isFrom ? _customFrom : _customTo) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (picked == null) return;
    apply(() {
      if (isFrom) {
        _customFrom = picked;
      } else {
        _customTo = picked;
      }
    });
  }

  /// Empty states, three distinct kinds: the tab holds nothing
  /// at all (its own guidance + creation action), a search found
  /// nothing (names the query, clears the search), or sheet
  /// filters hide everything (clears the filters).
  Widget _emptyStateFor(String kind) {
    final hasAnyOfKind = _obligations.any((o) => o.kind == kind);
    if (hasAnyOfKind && _query.isNotEmpty) {
      return ParadiseEmptyState(
        icon: Icons.search_off_outlined,
        title: 'تعهدی پیدا نشد',
        message: 'برای «$_query» موردی در ${_kindLabels[kind]}ها نیست.',
        actionLabel: 'پاک کردن جستجو',
        onAction: () {
          _searchController.clear();
          setState(() => _query = '');
        },
      );
    }
    final filtersActive = _dueRange != 'all' || _statusFilter != 'all';
    if (hasAnyOfKind && filtersActive) {
      return ParadiseEmptyState(
        icon: Icons.filter_alt_off_outlined,
        title: 'با این فیلترها موردی نیست',
        message: 'فیلترها را تغییر دهید، یا همه را پاک کنید.',
        actionLabel: 'پاک کردن فیلترها',
        onAction: _clearFilters,
      );
    }
    final empty = _emptyContent[kind]!;
    return ParadiseEmptyState(
      icon: empty.$1,
      title: empty.$2,
      message: empty.$3,
      actionLabel: '${_kindLabels[kind]} جدید',
      onAction: _addObligation,
    );
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _dueRange = 'all';
      _statusFilter = 'all';
      _customFrom = null;
      _customTo = null;
    });
  }

  /// One obligation row card (prototype .due-row): the circular
  /// tick at the reading start, bold title with the bank/person
  /// line under it, the remaining amount at the far side with
  /// تومان under it, and the due badge beside the due date on
  /// the second line. A settled row dims and strikes its title.
  /// Tapping the row (not the tick) opens the actions sheet.
  Widget _obligationRow(Obligation obligation) {
    final palette = context.paradisePalette;
    final settled = obligation.isSettled;
    final partiallyPaid = obligation.paidRial > 0 && !settled;
    final subtitle = _subtitle(obligation);
    final animate = paradiseAnimationsEnabled(context);
    return ParadiseCard(
      padding: EdgeInsets.zero,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openRowSheet(obligation),
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.card),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 15,
              vertical: ParadiseSpacing.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _tickButton(obligation),
                    const SizedBox(width: ParadiseSpacing.md),
                    Expanded(
                      child: AnimatedOpacity(
                        opacity: settled ? 0.55 : 1,
                        duration:
                            animate ? ParadiseMotion.standard : Duration.zero,
                        curve: ParadiseMotion.easeOut,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              obligation.title,
                              style: TextStyle(
                                fontFamily: ParadiseTypography.fontFamily,
                                fontSize: 14.5,
                                height: 1.55,
                                fontWeight: FontWeight.w800,
                                color: settled
                                    ? palette.textSecondary
                                    : palette.text,
                                decoration:
                                    settled ? TextDecoration.lineThrough : null,
                                decorationThickness: 1.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (subtitle.isNotEmpty) ...[
                              const SizedBox(height: 1),
                              Text(
                                subtitle,
                                style: ParadiseTypography.secondary(palette)
                                    .copyWith(fontSize: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: ParadiseSpacing.md),
                    AnimatedOpacity(
                      opacity: settled ? 0.55 : 1,
                      duration:
                          animate ? ParadiseMotion.standard : Duration.zero,
                      curve: ParadiseMotion.easeOut,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatToman(
                              settled
                                  ? obligation.amountRial
                                  : obligation.remainingRial,
                            ),
                            style: TextStyle(
                              fontFamily: ParadiseTypography.fontFamily,
                              fontSize: 15.5,
                              height: 1.4,
                              fontWeight: FontWeight.w800,
                              color: palette.text,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                            maxLines: 1,
                          ),
                          Text(
                            'تومان',
                            style: TextStyle(
                              fontFamily: ParadiseTypography.fontFamily,
                              fontSize: 11,
                              height: 1.4,
                              color: palette.textSecondary,
                            ),
                          ),
                          // Partial settlement (old R-153): the
                          // amount above is the live remaining
                          // balance; the full amount stays named.
                          if (partiallyPaid)
                            Text(
                              'از ${formatCompactToman(obligation.amountRial)}',
                              style: ParadiseTypography.caption(palette),
                              maxLines: 1,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                // The meta line starts under the title (past the
                // tick) and spans the card: due badge, then the
                // Jalali due date.
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 54),
                  child: AnimatedOpacity(
                    opacity: settled ? 0.55 : 1,
                    duration: animate ? ParadiseMotion.standard : Duration.zero,
                    curve: ParadiseMotion.easeOut,
                    child: Wrap(
                      spacing: ParadiseSpacing.sm,
                      runSpacing: ParadiseSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _dueBadge(obligation),
                        Text(
                          _dueDateLabel(obligation.dueDateMillis),
                          style: ParadiseTypography.secondary(palette).copyWith(
                            fontSize: 12,
                            color: palette.textTertiary,
                          ),
                        ),
                      ],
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

  /// The circular settle tick (prototype .due-check): 42 dp
  /// circle inside a 44+ dp touch target. Settled fills green
  /// with the white tick scaling in; open is the empty grey ring.
  Widget _tickButton(Obligation obligation) {
    final palette = context.paradisePalette;
    final settled = obligation.isSettled;
    final animate = paradiseAnimationsEnabled(context);
    return Semantics(
      button: true,
      toggled: settled,
      label: settled
          ? 'بازگرداندن ${obligation.title}'
          : 'تسویهٔ ${obligation.title}',
      child: InkWell(
        onTap: () => _toggleSettled(obligation),
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: ParadiseTargets.min,
          height: ParadiseTargets.min,
          child: Center(
            child: AnimatedContainer(
              duration: animate ? ParadiseMotion.fast : Duration.zero,
              curve: ParadiseMotion.easeOut,
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: settled ? palette.success : palette.surface,
                border: Border.all(
                  color: settled
                      ? palette.success
                      : palette.borderStrong.withValues(alpha: 0.55),
                  width: 2,
                ),
              ),
              child: AnimatedScale(
                scale: settled ? 1 : 0.4,
                duration: animate ? ParadiseMotion.fast : Duration.zero,
                curve: ParadiseMotion.easeOut,
                child: Icon(
                  Icons.check,
                  size: 20,
                  color: settled ? Colors.white : Colors.transparent,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The due badge (prototype .due-badge): settled green,
  /// overdue pink with the day count, upcoming light green,
  /// bounced amber — semantic colours only here.
  Widget _dueBadge(Obligation obligation) {
    final palette = context.paradisePalette;
    final (IconData icon, String label, Color background, Color foreground) =
        switch (obligation) {
      _ when obligation.isSettled => (
          Icons.check,
          'تسویه‌شده',
          palette.successSoft,
          palette.success,
        ),
      _ when obligation.dueDateMillis == 0 => (
          Icons.schedule_outlined,
          'بدون سررسید',
          palette.surface2,
          palette.textSecondary,
        ),
      _ when obligation.status == 'bounced' => (
          Icons.assignment_return_outlined,
          'برگشت خورده',
          palette.warningSoft,
          palette.warning,
        ),
      _ when _dayDiff(obligation.dueDateMillis) < 0 => (
          Icons.schedule_outlined,
          '${toFaDigits('${-_dayDiff(obligation.dueDateMillis)}')}'
              ' روز سررسید گذشته',
          palette.dangerSoft,
          palette.danger,
        ),
      _ when _dayDiff(obligation.dueDateMillis) == 0 => (
          Icons.schedule_outlined,
          'امروز',
          palette.primarySoft,
          palette.primary,
        ),
      _ when _dayDiff(obligation.dueDateMillis) == 1 => (
          Icons.schedule_outlined,
          'فردا',
          palette.primarySoft,
          palette.primary,
        ),
      _ => (
          Icons.schedule_outlined,
          '${toFaDigits('${_dayDiff(obligation.dueDateMillis)}')} روز دیگر',
          palette.primarySoft,
          palette.primary,
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: foreground),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontFamily: ParadiseTypography.fontFamily,
              fontSize: 11.5,
              height: 1.6,
              fontWeight: FontWeight.w700,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }

  /// The small grey line under the title: bank and cheque number
  /// for cheques, the installment count for plans, and the
  /// counterparty whenever the title does not already name them.
  String _subtitle(Obligation obligation) {
    final parts = <String>[
      if (obligation.direction == 'receivable') 'طلب',
      if (obligation.kind == 'cheque' && obligation.bankName.isNotEmpty)
        obligation.bankName,
      if (obligation.kind == 'cheque' && obligation.chequeNumber.isNotEmpty)
        'شمارهٔ چک ${toFaDigits(obligation.chequeNumber)}',
      if (obligation.kind == 'installment' && obligation.installmentCount > 0)
        'تعداد اقساط: ${toFaDigits('${obligation.installmentCount}')}',
      if (obligation.personName.isNotEmpty &&
          !obligation.title.contains(obligation.personName))
        obligation.personName,
    ];
    return parts.join(' • ');
  }

  /// The row actions sheet: partial settlement, reopen, bounced
  /// (cheques), the settlement history (old R-178) and delete —
  /// everything the old card carried, one tap away.
  Future<void> _openRowSheet(Obligation obligation) async {
    final palette = context.paradisePalette;
    final ledger = LedgerStore(backend: JsonStore());
    final documents = await ledger.loadDocuments();
    if (!mounted) return;
    final linked = transactionsForObligation(documents, obligation.id);
    final action = await showParadiseSheet<String>(
      context: context,
      title: obligation.title,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _dueBadge(obligation),
              const SizedBox(width: ParadiseSpacing.sm),
              Expanded(
                child: Text(
                  _dueDateLabel(obligation.dueDateMillis),
                  style: ParadiseTypography.secondary(palette),
                ),
              ),
              ParadiseBalanceText(
                amountRial: obligation.remainingRial,
                style: ParadiseTypography.body(palette).copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (obligation.overpaidRial > 0) ...[
            const SizedBox(height: ParadiseSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'اضافه‌پرداخت (طلب شما)',
                    style: ParadiseTypography.caption(palette),
                  ),
                ),
                ParadiseBalanceText(
                  amountRial: obligation.overpaidRial,
                  style: ParadiseTypography.body(palette).copyWith(
                    color: palette.warning,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ],
          if (obligation.settlements.isNotEmpty) ...[
            const SizedBox(height: ParadiseSpacing.lg),
            Text(
              'سابقهٔ تسویه',
              style: ParadiseTypography.label(palette).copyWith(
                color: palette.text,
                fontWeight: FontWeight.w700,
              ),
            ),
            for (final record in obligation.settlements)
              Padding(
                padding: const EdgeInsets.only(top: ParadiseSpacing.xs),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        phase5Date(record.dateMillis),
                        style: ParadiseTypography.caption(palette),
                      ),
                    ),
                    ParadiseBalanceText(
                      amountRial: record.amountRial,
                      style: ParadiseTypography.body(palette),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: ParadiseSpacing.lg),
          LinkedTransactionsSection(
            transactions: linked,
            ledger: ledger,
            phase5Store: widget.store,
            onChanged: _load,
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          if (!obligation.isSettled)
            _sheetAction(
              icon: Icons.payments_outlined,
              label: 'ثبت تسویهٔ جزئی',
              value: 'settle',
            ),
          if (obligation.isSettled)
            _sheetAction(
              icon: Icons.undo_outlined,
              label: 'بازگرداندن به حالت باز',
              value: 'reopen',
            ),
          if (!obligation.isSettled &&
              obligation.kind == 'cheque' &&
              obligation.status != 'bounced')
            _sheetAction(
              icon: Icons.assignment_return_outlined,
              label: 'برگشت خورد',
              value: 'bounced',
            ),
          _sheetAction(
            icon: Icons.delete_outline,
            label: 'حذف تعهد',
            value: 'delete',
            danger: true,
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'settle':
        await _settle(obligation);
      case 'reopen':
        await _toggleSettled(obligation);
      case 'bounced':
        await widget.store.upsertObligation(
          obligation.copyWith(
            status: 'bounced',
            updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        await _load();
      case 'delete':
        final confirmed = await confirmDelete(context, 'حذف تعهد');
        if (!confirmed) return;
        // The store delete clears transaction links itself
        // (link-only: reason, person and isOwnTransfer survive,
        // audit F-28). The old loop here rewrote each reason
        // with defaults and flipped own-transfer legs.
        await widget.store.deleteObligation(obligation, '');
        await _load();
    }
  }

  /// One action row inside the row sheet (44+ dp target).
  Widget _sheetAction({
    required IconData icon,
    required String label,
    required String value,
    bool danger = false,
  }) {
    final palette = context.paradisePalette;
    final color = danger ? palette.danger : palette.text;
    return InkWell(
      onTap: () => Navigator.of(context).pop(value),
      borderRadius: const BorderRadius.all(
        Radius.circular(ParadiseRadii.control),
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: ParadiseTargets.min),
        padding: const EdgeInsets.symmetric(
          horizontal: ParadiseSpacing.sm,
          vertical: ParadiseSpacing.sm,
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: ParadiseIconSizes.md,
              color: danger ? palette.danger : palette.primary,
            ),
            const SizedBox(width: ParadiseSpacing.md),
            Text(
              label,
              style: ParadiseTypography.body(palette).copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Sort orders (old R-178) with their filter-sheet labels.
const Map<String, String> _sortLabels = {
  'dueSoon': 'نزدیک‌ترین سررسید',
  'dueLate': 'دورترین سررسید',
  'amountHigh': 'مانده بیشتر',
  'amountLow': 'مانده کمتر',
};

/// Per-tab empty state: icon, title and guidance for the tab's
/// kind. The action label is "${kind} جدید" (built by the caller
/// from [_kindLabels]).
const Map<String, (IconData, String, String)> _emptyContent = {
  'cheque': (
    Icons.receipt_outlined,
    'چکی ثبت نشده است',
    'چک‌های خود را اینجا ثبت کنید تا سررسیدشان را از دست ندهید.',
  ),
  'installment': (
    Icons.calendar_month_outlined,
    'قسطی ثبت نشده است',
    'اقساط خود را اینجا ثبت کنید تا سررسید هر قسط را از دست ندهید.',
  ),
  'debt': (
    Icons.description_outlined,
    'بدهی ثبت نشده است',
    'بدهی‌های خود را اینجا ثبت کنید تا مانده و سررسیدشان همیشه جلو چشمتان باشد.',
  ),
};

/// The filter button beside the search field (the stage-5
/// pattern): a 48 dp surface square with the filter glyph and,
/// while sheet filters are active, a small brand count badge.
