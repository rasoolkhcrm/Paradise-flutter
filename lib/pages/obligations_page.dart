// Obligations page (R-015, R-016; old R-105, R-152..R-154, R-165,
// R-178, R-104).
//
// ONE page with three tabs (cheques / installments / debts) and a
// shared upcoming-dues overview on top: all dues sorted by date,
// with month totals and overdue rows (old R-165). Direct creation
// of each kind (old R-152). Debts are first-class records: partial
// or full settlement with a live remaining balance (old R-153).
// Due alerts: 7 days, cheques 3 days (old R-104).
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/phase5_helpers.dart';

const Map<String, String> _kindLabels = {
  'cheque': 'چک',
  'installment': 'قسط',
  'debt': 'بدهی',
};

/// Per-kind leading tile for an obligation card (Trigen visual
/// structure): the kind reads by colour and shape before the tag.
const Map<String, (IconData, ParadiseTileTone)> _kindTiles = {
  'cheque': (Icons.receipt_outlined, ParadiseTileTone.primary),
  'installment': (Icons.event_repeat_outlined, ParadiseTileTone.info),
  'debt': (Icons.request_quote_outlined, ParadiseTileTone.warning),
};

const List<String> _kinds = ['cheque', 'installment', 'debt'];

class ObligationsPage extends StatefulWidget {
  const ObligationsPage(
      {super.key, required this.store, this.scrollToTopSignal});

  final Phase5Store store;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  @override
  State<ObligationsPage> createState() => _ObligationsPageState();
}

class _ObligationsPageState extends State<ObligationsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  /// One scroll controller per tab: the TabBarView keeps all
  /// three lists mounted, so they cannot share one controller.
  late final Map<String, ScrollController> _scrollControllers = {
    for (final kind in _kinds) kind: ScrollController(),
  };
  int _tabIndex = 0;
  List<Obligation> _obligations = [];
  bool _loading = true;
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

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    widget.scrollToTopSignal?.addListener(_scrollToTop);
    _tabs.addListener(() {
      // The tabs-row add action follows the visible tab;
      // TabBarView swipes settle the index, taps animate to it.
      if (_tabs.index != _tabIndex) {
        setState(() => _tabIndex = _tabs.index);
      }
    });
    _load();
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    _tabs.dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  /// Scrolls the visible tab's list to the top (R-212f).
  void _scrollToTop() {
    final controller = _scrollControllers[_currentKind];
    if (controller == null || !controller.hasClients) return;
    controller.animateTo(
      0,
      duration: ParadiseMotion.fast,
      curve: ParadiseMotion.easeOut,
    );
  }

  Future<void> _load() async {
    final obligations = await widget.store.loadObligations();
    if (!mounted) return;
    setState(() {
      _obligations = obligations;
      _loading = false;
    });
  }

  String get _currentKind => _kinds[_tabIndex];

  List<Obligation> _visible(String kind) {
    final now = DateTime.now().millisecondsSinceEpoch;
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
        final hay = normalizeDigits('${o.title} ${o.personName}');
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
    final bankController = TextEditingController();
    final installmentCountController = TextEditingController();
    DateTime due = DateTime.now().add(const Duration(days: 30));
    final saved = await showParadiseDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDialog(
          title: '${_kindLabels[kind]} جدید',
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                        if (picked != null) setDialogState(() => due = picked);
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            ParadiseButton(
              label: 'انصراف',
              variant: ParadiseButtonVariant.secondary,
              onPressed: () => Navigator.of(context).pop(false),
            ),
            ParadiseButton(
              label: 'ذخیره',
              onPressed: () => Navigator.of(context).pop(true),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    if (!mounted) return;
    final amount = readTomanField(context, amountController);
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
        chequeNumber: normalizeDigits(chequeNumberController.text.trim()),
        bankName: bankController.text.trim(),
        installmentCount: installmentCount != null && installmentCount > 0
            ? installmentCount
            : 0,
        createdAtMillis: now,
        updatedAtMillis: now,
      ),
    );
    await _load();
  }

  Future<void> _settle(Obligation obligation) async {
    final amountController = TextEditingController(
      text: (obligation.remainingRial ~/ 10).toString(),
    );
    final saved = await showParadiseDialog<bool>(
      context: context,
      builder: (context) => ParadiseDialog(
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
          ],
        ),
        actions: [
          ParadiseButton(
            label: 'انصراف',
            variant: ParadiseButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          ParadiseButton(
            label: 'ثبت تسویه',
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (saved != true) return;
    if (!mounted) return;
    final amount = readTomanField(context, amountController);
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
    final now = DateTime.now().millisecondsSinceEpoch;
    final upcoming = upcomingDues(_obligations, now);
    final overdueCount =
        _obligations.where((o) => !o.isSettled && o.dueDateMillis < now).length;
    final dueTodayCount = _obligations.where((o) {
      if (o.isSettled) return false;
      final due = DateTime.fromMillisecondsSinceEpoch(o.dueDateMillis);
      final today = DateTime.now();
      return due.year == today.year &&
          due.month == today.month &&
          due.day == today.day;
    }).length;
    final totalRemaining = upcoming.fold(0, (s, o) => s + o.remainingRial);
    // Settled count (old R-178) and the monthly total (old R-165):
    // the remaining balance of open obligations due this Jalali
    // month.
    final settledCount = _obligations.where((o) => o.isSettled).length;
    final monthlyRemaining = monthlyObligationsRemaining(_obligations, now);
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'تعهدات',
        // The add button lives in the tabs row (old R-213), next
        // to the tabs it acts on; it creates an obligation of the
        // current tab's kind. It is not pinned full-width at the
        // bottom.
        bottom: PreferredSize(
          // TabBar height (kTabHeight): the Row keeps the tabs'
          // own height so the bar does not grow.
          preferredSize: const Size.fromHeight(46),
          child: Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: _tabs,
                  tabs: const [
                    Tab(text: 'چک‌ها'),
                    Tab(text: 'اقساط'),
                    Tab(text: 'بدهی‌ها'),
                  ],
                ),
              ),
              ParadiseIconButton(
                icon: Icons.add,
                tooltip: '${_kindLabels[_currentKind]} جدید',
                onPressed: _addObligation,
              ),
            ],
          ),
        ),
      ),
      body: _loading
          ? const Padding(
              padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
              child: ParadiseSkeletonList(itemCount: 5),
            )
          : Column(
              children: [
                // Shared upcoming-dues overview (old R-165, R-178):
                // one primary number (total remaining) on the hero,
                // with the counts as chips below it.
                Padding(
                  padding: const EdgeInsets.all(
                    ParadiseSpacing.pagePadding,
                  ),
                  child: ParadiseHeroCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ماندهٔ کل سررسیدها',
                          style: ParadiseTypography.caption(palette).copyWith(
                            color: ParadiseColors.onPrimary,
                          ),
                        ),
                        const SizedBox(height: ParadiseSpacing.xs),
                        ParadiseCountUpMoney(
                          amountRial: totalRemaining,
                          style:
                              ParadiseTypography.moneyLarge(palette).copyWith(
                            color: ParadiseColors.onPrimary,
                          ),
                          withUnit: true,
                        ),
                        const SizedBox(height: ParadiseSpacing.md),
                        Wrap(
                          spacing: ParadiseSpacing.sm,
                          runSpacing: ParadiseSpacing.sm,
                          children: [
                            ParadiseStatChip(
                              label: 'امروز',
                              value: toFaDigits('$dueTodayCount'),
                            ),
                            ParadiseStatChip(
                              label: 'سررسیدگذشته',
                              value: toFaDigits('$overdueCount'),
                              danger: overdueCount > 0,
                            ),
                            ParadiseStatChip(
                              label: 'در راه',
                              value: toFaDigits('${upcoming.length}'),
                            ),
                            ParadiseStatChip(
                              label: 'تسویه‌شده',
                              value: toFaDigits('$settledCount'),
                              success: true,
                            ),
                            ParadiseStatChip(
                              label: 'ماندهٔ این ماه',
                              value: formatTomanWithUnit(monthlyRemaining),
                              isMoney: true,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: ParadiseSpacing.pagePadding,
                  ),
                  child: ParadiseSearchField(
                    controller: _searchController,
                    hint: 'جستجو…',
                    semanticLabel: 'جستجو در تعهدات',
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                // Due-range filter (old R-178): today / this week /
                // this month / a custom from-to range.
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    ParadiseSpacing.pagePadding,
                    ParadiseSpacing.sm,
                    ParadiseSpacing.pagePadding,
                    0,
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final range in [
                          ('all', 'همه سررسیدها'),
                          ('today', 'امروز'),
                          ('week', 'این هفته'),
                          ('month', 'این ماه'),
                          ('custom', 'بازهٔ دلخواه'),
                        ])
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              end: ParadiseSpacing.sm,
                            ),
                            child: ParadiseChip(
                              label: range.$2,
                              selected: _dueRange == range.$1,
                              onSelected: (_) =>
                                  setState(() => _dueRange = range.$1),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (_dueRange == 'custom')
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      ParadiseSpacing.pagePadding,
                      ParadiseSpacing.sm,
                      ParadiseSpacing.pagePadding,
                      0,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'از: ${_customFrom == null ? '—' : phase5Date(_customFrom!.millisecondsSinceEpoch)}',
                          ),
                        ),
                        ParadiseTextButton(
                          label: 'تغییر',
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: _customFrom ?? DateTime.now(),
                              firstDate: DateTime(2000),
                              lastDate: DateTime.now()
                                  .add(const Duration(days: 3650)),
                            );
                            if (picked != null) {
                              setState(() => _customFrom = picked);
                            }
                          },
                        ),
                        const SizedBox(width: ParadiseSpacing.sm),
                        Expanded(
                          child: Text(
                            'تا: ${_customTo == null ? '—' : phase5Date(_customTo!.millisecondsSinceEpoch)}',
                          ),
                        ),
                        ParadiseTextButton(
                          label: 'تغییر',
                          onPressed: () async {
                            final picked = await showDatePicker(
                              context: context,
                              initialDate: _customTo ?? DateTime.now(),
                              firstDate: DateTime(2000),
                              lastDate: DateTime.now()
                                  .add(const Duration(days: 3650)),
                            );
                            if (picked != null) {
                              setState(() => _customTo = picked);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: ParadiseSpacing.pagePadding,
                    vertical: ParadiseSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: DropdownButton<String>(
                          value: _sort,
                          isExpanded: true,
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(
                              value: 'dueSoon',
                              child: Text('نزدیک‌ترین سررسید'),
                            ),
                            DropdownMenuItem(
                              value: 'dueLate',
                              child: Text('دورترین سررسید'),
                            ),
                            DropdownMenuItem(
                              value: 'amountHigh',
                              child: Text('مانده بیشتر'),
                            ),
                            DropdownMenuItem(
                              value: 'amountLow',
                              child: Text('مانده کمتر'),
                            ),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _sort = v);
                          },
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      Expanded(
                        child: DropdownButton<String>(
                          value: _statusFilter,
                          isExpanded: true,
                          underline: const SizedBox.shrink(),
                          items: const [
                            DropdownMenuItem(value: 'all', child: Text('همه')),
                            DropdownMenuItem(value: 'open', child: Text('باز')),
                            DropdownMenuItem(
                              value: 'overdue',
                              child: Text('سررسیدگذشته'),
                            ),
                            DropdownMenuItem(
                              value: 'settled',
                              child: Text('تسویه‌شده'),
                            ),
                          ],
                          onChanged: (v) {
                            if (v != null) {
                              setState(() => _statusFilter = v);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: [
                      for (final kind in _kinds) _obligationList(kind),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _obligationList(String kind) {
    final items = _visible(kind);
    if (items.isEmpty) {
      return Center(
        child: ParadiseEmptyState(
          icon: Icons.receipt_long_outlined,
          title: 'موردی نیست',
          message: 'با دکمهٔ + یک ${_kindLabels[kind]} جدید بسازید.',
          actionLabel: '${_kindLabels[kind]} جدید',
          onAction: _addObligation,
        ),
      );
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    return ListView.builder(
      controller: _scrollControllers[kind],
      padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final obligation = items[index];
        final overdue = !obligation.isSettled && obligation.dueDateMillis < now;
        final palette = context.paradisePalette;
        return ParadiseStaggeredEntrance(
          index: index,
          child: Padding(
            padding: const EdgeInsets.only(
              bottom: ParadiseSpacing.cardGap,
            ),
            child: ParadiseCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // The shared tile motif opens the card.
                      ParadiseIconTile(
                        icon: _kindTiles[kind]?.$1 ??
                            Icons.receipt_long_outlined,
                        tone: _kindTiles[kind]?.$2 ??
                            ParadiseTileTone.primary,
                      ),
                      const SizedBox(width: ParadiseSpacing.md),
                      Expanded(
                        child: Text(
                          obligation.title,
                          style: ParadiseTypography.cardTitle(palette),
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      ParadiseTag(
                        label: obligation.isSettled
                            ? 'تسویه‌شده'
                            : overdue
                                ? 'سررسیدگذشته'
                                : 'باز',
                        role: obligation.isSettled
                            ? ParadiseTagRole.success
                            : overdue
                                ? ParadiseTagRole.danger
                                : ParadiseTagRole.primary,
                      ),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.xs),
                  Row(
                    children: [
                      Text(
                        'مبلغ: ',
                        style: ParadiseTypography.caption(palette),
                      ),
                      ParadiseBalanceText(
                        amountRial: obligation.amountRial,
                        style: ParadiseTypography.body(palette),
                      ),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.xs),
                  Text(
                    'سررسید: ${phase5Date(obligation.dueDateMillis)}'
                    '${obligation.personName.isNotEmpty ? ' • ${obligation.personName}' : ''}',
                    style: ParadiseTypography.caption(palette),
                  ),
                  const SizedBox(height: ParadiseSpacing.xs),
                  Row(
                    children: [
                      Text(
                        'مانده: ',
                        style: ParadiseTypography.caption(palette),
                      ),
                      ParadiseBalanceText(
                        amountRial: obligation.remainingRial,
                        style: ParadiseTypography.body(palette).copyWith(
                          color: overdue ? palette.danger : palette.text,
                        ),
                      ),
                    ],
                  ),
                  // Per-kind fields (old R-152).
                  if (obligation.kind == 'cheque' &&
                      obligation.chequeNumber.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(
                        top: ParadiseSpacing.xs,
                      ),
                      child: Text(
                        'شمارهٔ چک: ${toFaDigits(obligation.chequeNumber)}'
                        '${obligation.bankName.isNotEmpty ? ' • ${obligation.bankName}' : ''}',
                        style: ParadiseTypography.caption(palette),
                      ),
                    ),
                  if (obligation.kind == 'installment' &&
                      obligation.installmentCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(
                        top: ParadiseSpacing.xs,
                      ),
                      child: Text(
                        'تعداد اقساط: ${toFaDigits('${obligation.installmentCount}')}',
                        style: ParadiseTypography.caption(palette),
                      ),
                    ),
                  // Settlement history (old R-178): every payment
                  // with its date and amount.
                  if (obligation.settlements.isNotEmpty) ...[
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      'سابقهٔ تسویه',
                      style: ParadiseTypography.label(palette),
                    ),
                    for (final record in obligation.settlements)
                      Padding(
                        padding: const EdgeInsets.only(
                          top: ParadiseSpacing.xs,
                        ),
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
                  const SizedBox(height: ParadiseSpacing.md),
                  Row(
                    children: [
                      if (!obligation.isSettled)
                        ParadiseButton(
                          label: 'تسویه',
                          onPressed: () => _settle(obligation),
                        ),
                      if (!obligation.isSettled)
                        const SizedBox(width: ParadiseSpacing.sm),
                      if (!obligation.isSettled && obligation.kind == 'cheque')
                        ParadiseButton(
                          label: 'برگشت خورد',
                          variant: ParadiseButtonVariant.secondary,
                          onPressed: () async {
                            await widget.store.upsertObligation(
                              obligation.copyWith(
                                status: 'bounced',
                                updatedAtMillis:
                                    DateTime.now().millisecondsSinceEpoch,
                              ),
                            );
                            await _load();
                          },
                        ),
                      const Spacer(),
                      ParadiseIconButton(
                        icon: Icons.delete_outline,
                        tooltip: 'حذف تعهد',
                        onPressed: () async {
                          final confirmed =
                              await confirmDelete(context, 'حذف تعهد');
                          if (!confirmed) return;
                          await widget.store.deleteObligation(obligation, '');
                          await _load();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
