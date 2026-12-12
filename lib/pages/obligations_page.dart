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
import 'package:paradise/notifications/due_alerts.dart';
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

  /// Clock for the hero, the filters and the overdue marks
  /// (screenshot review V2, clock drift): defaults to the real
  /// clock. Tests pass a fixed "today" so the seeded due dates
  /// never shift the goldens when the real day rolls over. Write
  /// paths (settlement timestamps) still use the real clock.
  final DateTime Function()? now;

  /// Opens the «<kind> جدید» dialog for the visible tab right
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
  /// One scroll controller for the whole page (R-273): the page is
  /// a single scrolling list — summary, tabs, filters and cards —
  /// so the summary scrolls away and the list gets the full height
  /// (the Bank Accounts page pattern). Tabs switch by tap; the
  /// switch scrolls back to the top.
  final ScrollController _scrollController = ScrollController();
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
  /// field): the hero, the filters and the overdue marks all read
  /// this, never the real clock directly.
  int get _nowMillis => (widget.now ?? DateTime.now)().millisecondsSinceEpoch;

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
    final bankController = TextEditingController(text: widget.initialBankName);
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
    final items = _visible(_currentKind);
    return Scaffold(
      appBar: const ParadiseAppBar(
        title: 'تعهدات',
      ),
      body: _loading
          ? const Padding(
              padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
              child: ParadiseSkeletonList(itemCount: 5),
            )
          : ListView(
              controller: _scrollController,
              // Bottom padding clears the floating bottom nav
              // (R-242 safe-zone contract): the R-329 empty state
              // is taller, and the last control must stay tappable
              // above the nav.
              padding: const EdgeInsetsDirectional.only(
                start: ParadiseSpacing.pagePadding,
                end: ParadiseSpacing.pagePadding,
                top: ParadiseSpacing.pagePadding,
                bottom: ParadiseSpacing.fabClearance,
              ),
              children: [
                // The three sections, switched from the top with
                // the premium segmented control (R-273): the same
                // control the Assets page uses, with a per-kind
                // icon. The + beside it adds to the visible tab
                // (old R-213: no full-width add button anywhere).
                Row(
                  children: [
                    Expanded(
                      child: ParadiseSegmentedTabs(
                        tabs: const [
                          ParadiseSegmentedTab(
                            label: 'چک‌ها',
                            icon: Icons.receipt_outlined,
                          ),
                          ParadiseSegmentedTab(
                            label: 'اقساط',
                            icon: Icons.event_repeat_outlined,
                          ),
                          ParadiseSegmentedTab(
                            label: 'بدهی‌ها',
                            icon: Icons.request_quote_outlined,
                          ),
                        ],
                        selectedIndex: _tabIndex,
                        onChanged: _switchTab,
                      ),
                    ),
                    const SizedBox(width: ParadiseSpacing.sm),
                    ParadiseIconButton(
                      icon: Icons.add,
                      tooltip: '${_kindLabels[_currentKind]} جدید',
                      onPressed: _addObligation,
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                // Shared upcoming-dues overview (old R-165, R-178):
                // one primary number, the nearest due at a glance,
                // and the counts as chips. It scrolls with the
                // list, so the cards get the full height.
                _summaryHero(),
                const SizedBox(height: ParadiseSpacing.section),
                ParadiseSearchField(
                  controller: _searchController,
                  hint: 'جستجو…',
                  semanticLabel: 'جستجو در تعهدات',
                  onChanged: (v) => setState(() => _query = v),
                ),
                // R-329: ONE horizontal scrolling filter bar — the
                // due-range group (old R-178), a divider, then the
                // status group, with the sort button at the end.
                // A peeking chip is the scroll affordance; it
                // replaces the stacked wrapping rows.
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseFilterBar(
                  groups: [
                    [
                      for (final range in [
                        ('all', 'همه سررسیدها'),
                        ('today', 'امروز'),
                        ('week', 'این هفته'),
                        ('month', 'این ماه'),
                        ('custom', 'بازهٔ دلخواه'),
                      ])
                        ParadiseChip(
                          label: range.$2,
                          selected: _dueRange == range.$1,
                          onSelected: (_) =>
                              setState(() => _dueRange = range.$1),
                        ),
                    ],
                    [
                      for (final status in [
                        ('all', 'همه'),
                        ('open', 'باز'),
                        ('overdue', 'سررسیدگذشته'),
                        ('settled', 'تسویه‌شده'),
                      ])
                        ParadiseChip(
                          label: status.$2,
                          selected: _statusFilter == status.$1,
                          onSelected: (_) => setState(
                            () => _statusFilter = status.$1,
                          ),
                        ),
                    ],
                  ],
                ),
                if (_dueRange == 'custom') ...[
                  const SizedBox(height: ParadiseSpacing.sm),
                  _customRangeCard(),
                ],
                // Sort (old R-178): the button names the active
                // order and opens a sheet to change it.
                const SizedBox(height: ParadiseSpacing.sm),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _sortButton(),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                if (items.isEmpty)
                  Padding(
                    // R-242: compact vertical padding keeps the
                    // empty state's CTA clear of the bottom nav at
                    // both phone sizes.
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
                        child: _obligationCard(items[i]),
                      ),
                    ),
              ],
            ),
    );
  }

  /// Shared upcoming-dues overview (old R-165, R-178, R-104):
  /// the one primary number (total remaining), the nearest due
  /// with what it is, how much is left and when (Toman,
  /// truncated), and the counts as chips — including the
  /// needs-attention count, the obligations half of the bell badge
  /// (overdue, cheques within 3 days, the rest within 7 days).
  Widget _summaryHero() {
    final palette = context.paradisePalette;
    final now = _nowMillis;
    final upcoming = upcomingDues(_obligations, now);
    final overdueCount =
        _obligations.where((o) => !o.isSettled && o.dueDateMillis < now).length;
    final dueTodayCount = _obligations.where((o) {
      if (o.isSettled) return false;
      final due = DateTime.fromMillisecondsSinceEpoch(o.dueDateMillis);
      final today = (widget.now ?? DateTime.now)();
      return due.year == today.year &&
          due.month == today.month &&
          due.day == today.day;
    }).length;
    final totalRemaining = upcoming.fold(0, (s, o) => s + o.remainingRial);
    final settledCount = _obligations.where((o) => o.isSettled).length;
    final monthlyRemaining = monthlyObligationsRemaining(_obligations, now);
    final attentionCount = dueAlertCandidates(_obligations, now).length;
    // P-10: the nearest due belongs to the tab that is showing —
    // the installments tab must not headline a cheque.
    final tabUpcoming = upcomingDues(
      _obligations.where((o) => o.kind == _currentKind).toList(),
      now,
    );
    final nearest = tabUpcoming.isEmpty ? null : tabUpcoming.first;
    return ParadiseHeroCard(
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
            style: ParadiseTypography.moneyLarge(palette).copyWith(
              color: ParadiseColors.onPrimary,
            ),
            withUnit: true,
          ),
          if (nearest != null) ...[
            const SizedBox(height: ParadiseSpacing.md),
            Text(
              'نزدیک‌ترین سررسید',
              style: ParadiseTypography.caption(palette).copyWith(
                color: ParadiseColors.onPrimary,
              ),
            ),
            const SizedBox(height: ParadiseSpacing.xs),
            Row(
              children: [
                Expanded(
                  child: Text(
                    nearest.title,
                    style: ParadiseTypography.body(palette).copyWith(
                      color: ParadiseColors.onPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: ParadiseSpacing.sm),
                // Plain text, not ParadiseBalanceText: that widget
                // forces the palette text colour, which is unreadable
                // on the dark hero; the amount here is display-only.
                Text(
                  formatTomanWithUnit(nearest.remainingRial),
                  style: ParadiseTypography.body(palette).copyWith(
                    color: ParadiseColors.onPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.xs),
            Text(
              '${phase5Date(nearest.dueDateMillis)} • ${_dueRelative(nearest.dueDateMillis, now)}'
              '${nearest.personName.isNotEmpty ? ' • ${nearest.personName}' : ''}',
              style: ParadiseTypography.caption(palette).copyWith(
                color: ParadiseColors.onPrimary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: ParadiseSpacing.md),
          Wrap(
            spacing: ParadiseSpacing.sm,
            runSpacing: ParadiseSpacing.sm,
            children: [
              // P-3/P-10: a zero count reads as a lone dot ("امروز
              // ۰") and adds no information — zero chips are
              // hidden. The month's remaining balance always shows:
              // it is money with its unit, not a bare count.
              if (attentionCount > 0)
                ParadiseStatChip(
                  label: 'نیازمند توجه',
                  value: toFaDigits('$attentionCount'),
                  icon: Icons.notifications_outlined,
                  danger: attentionCount > 0,
                ),
              if (dueTodayCount > 0)
                ParadiseStatChip(
                  label: 'امروز',
                  value: toFaDigits('$dueTodayCount'),
                ),
              if (overdueCount > 0)
                ParadiseStatChip(
                  label: 'سررسیدگذشته',
                  value: toFaDigits('$overdueCount'),
                  danger: overdueCount > 0,
                ),
              if (upcoming.isNotEmpty)
                ParadiseStatChip(
                  label: 'در راه',
                  value: toFaDigits('${upcoming.length}'),
                ),
              if (settledCount > 0)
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
    );
  }

  /// Sort control: a pill button naming the active order; tapping
  /// it opens the sort sheet. The active order is never colour
  /// alone — the button names it.
  Widget _sortButton() {
    final palette = context.paradisePalette;
    return InkWell(
      onTap: _openSortSheet,
      borderRadius: const BorderRadius.all(
        Radius.circular(ParadiseRadii.full),
      ),
      child: Container(
        height: ParadiseTargets.min,
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: ParadiseSpacing.md,
        ),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.full),
          ),
          border: Border.fromBorderSide(
            BorderSide(color: palette.border),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.sort,
              size: ParadiseIconSizes.sm,
              color: palette.primary,
            ),
            const SizedBox(width: ParadiseSpacing.xs),
            Text(
              _sortLabels[_sort] ?? _sortLabels['dueSoon']!,
              style: ParadiseTypography.label(
                palette,
              ).copyWith(color: palette.primary),
            ),
          ],
        ),
      ),
    );
  }

  /// Sort picker (old R-178): the four orders in a bottom sheet,
  /// the active one checked. Returns the picked order.
  Future<void> _openSortSheet() async {
    final picked = await showParadiseSheet<String>(
      context: context,
      title: 'مرتب‌سازی',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final entry in _sortLabels.entries)
            InkWell(
              onTap: () => Navigator.of(context).pop(entry.key),
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.card),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: ParadiseSpacing.sm,
                  horizontal: ParadiseSpacing.sm,
                ),
                child: Row(
                  children: [
                    if (_sort == entry.key)
                      Icon(
                        Icons.check,
                        size: ParadiseIconSizes.md,
                        color: context.paradisePalette.primary,
                      )
                    else
                      const SizedBox(width: ParadiseIconSizes.md),
                    const SizedBox(width: ParadiseSpacing.sm),
                    Text(
                      entry.value,
                      style: ParadiseTypography.body(
                        context.paradisePalette,
                      ).copyWith(
                        fontWeight: _sort == entry.key
                            ? FontWeight.w700
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (picked != null && picked != _sort) {
      setState(() => _sort = picked);
    }
  }

  /// Custom due-range pickers (old R-178): two tappable date
  /// cells in one card. The dates and bounds are exactly as
  /// before; only the presentation changed.
  Widget _customRangeCard() {
    return ParadiseCard(
      child: Row(
        children: [
          Expanded(
            child: _customDateCell(
              'از',
              _customFrom,
              () => _pickCustomDate(true),
            ),
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: _customDateCell(
              'تا',
              _customTo,
              () => _pickCustomDate(false),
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

  Future<void> _pickCustomDate(bool isFrom) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: (isFrom ? _customFrom : _customTo) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        _customFrom = picked;
      } else {
        _customTo = picked;
      }
    });
  }

  /// Empty state for one tab (R-273): the icon, title and guidance
  /// belong to that tab's kind, and the action creates exactly
  /// that kind. When filters hide every item of a tab that does
  /// have items, the state instead offers to clear the filters.
  Widget _emptyStateFor(String kind) {
    final hasAnyOfKind = _obligations.any((o) => o.kind == kind);
    final filtersActive =
        _query.isNotEmpty || _dueRange != 'all' || _statusFilter != 'all';
    if (hasAnyOfKind && filtersActive) {
      return ParadiseEmptyState(
        icon: Icons.search_off_outlined,
        title: 'با این فیلترها موردی نیست',
        message: 'فیلتر یا جستجو را تغییر دهید، یا فیلترها را پاک کنید.',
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

  /// One obligation card (R-273): the kind tile opens the card,
  /// the title and status tag sit on top, the remaining balance
  /// is the one prominent number (with the full amount beside it
  /// only when part is already paid), and the due line names the
  /// Jalali date, how far away it is, and the person. Per-kind
  /// fields, the settlement history and the actions are exactly
  /// as before — only the hierarchy changed.
  Widget _obligationCard(Obligation obligation) {
    final kind = obligation.kind;
    final now = _nowMillis;
    final overdue = !obligation.isSettled && obligation.dueDateMillis < now;
    final palette = context.paradisePalette;
    final partiallyPaid = obligation.paidRial > 0 && !obligation.isSettled;
    final (tagLabel, tagRole) = _statusTag(obligation, overdue);
    return ParadiseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The shared tile motif opens the card.
              ParadiseIconTile(
                icon: _kindTiles[kind]?.$1 ?? Icons.receipt_long_outlined,
                tone: _kindTiles[kind]?.$2 ?? ParadiseTileTone.primary,
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      obligation.title,
                      style: ParadiseTypography.cardTitle(palette),
                    ),
                    const SizedBox(height: ParadiseSpacing.xs),
                    Text(
                      'سررسید: ${phase5Date(obligation.dueDateMillis)} • ${_dueRelative(obligation.dueDateMillis, now)}'
                      '${obligation.personName.isNotEmpty ? ' • ${obligation.personName}' : ''}',
                      style: ParadiseTypography.caption(palette),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: ParadiseSpacing.sm),
              ParadiseTag(label: tagLabel, role: tagRole),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          Row(
            children: [
              Text(
                'مانده: ',
                style: ParadiseTypography.caption(palette),
              ),
              ParadiseBalanceText(
                amountRial: obligation.remainingRial,
                // No colour here: ParadiseBalanceText forces the
                // palette text colour; overdue reads from the
                // status tag above, as before.
                style: ParadiseTypography.body(
                  palette,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
              if (partiallyPaid) ...[
                Text(
                  ' از ',
                  style: ParadiseTypography.caption(palette),
                ),
                ParadiseBalanceText(
                  amountRial: obligation.amountRial,
                  style: ParadiseTypography.body(palette),
                ),
              ],
            ],
          ),
          // Per-kind fields (old R-152).
          if (obligation.kind == 'cheque' && obligation.chequeNumber.isNotEmpty)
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
          // Settlement history (old R-178): every payment with
          // its date and amount.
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
                        updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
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
                  final confirmed = await confirmDelete(context, 'حذف تعهد');
                  if (!confirmed) return;
                  await widget.store.deleteObligation(obligation, '');
                  await _load();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Status tag for one card: settled, bounced, overdue or open.
  /// A bounced cheque reads as bounced (old R-152 wrote the
  /// status but the tag still said "باز"); nothing else about the
  /// status logic changed.
  (String, ParadiseTagRole) _statusTag(Obligation obligation, bool overdue) {
    if (obligation.isSettled) {
      return ('تسویه‌شده', ParadiseTagRole.success);
    }
    if (obligation.status == 'bounced') {
      return ('برگشت خورده', ParadiseTagRole.warning);
    }
    if (overdue) {
      return ('سررسیدگذشته', ParadiseTagRole.danger);
    }
    return ('باز', ParadiseTagRole.primary);
  }

  /// How far away a due date is, in whole days (presentation
  /// only): today, tomorrow, yesterday, or "N روز دیگر/گذشته".
  String _dueRelative(int dueMillis, int nowMillis) {
    const dayMillis = 24 * 60 * 60 * 1000;
    final now = DateTime.fromMillisecondsSinceEpoch(nowMillis);
    final todayStart =
        DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final due = DateTime.fromMillisecondsSinceEpoch(dueMillis);
    final dueStart =
        DateTime(due.year, due.month, due.day).millisecondsSinceEpoch;
    final diff = (dueStart - todayStart) ~/ dayMillis;
    if (diff == 0) return 'امروز';
    if (diff == 1) return 'فردا';
    if (diff == -1) return 'دیروز';
    if (diff > 1) return '${toFaDigits('$diff')} روز دیگر';
    return '${toFaDigits('${-diff}')} روز گذشته';
  }
}

/// Sort orders (old R-178) with their button/sheet labels.
const Map<String, String> _sortLabels = {
  'dueSoon': 'نزدیک‌ترین سررسید',
  'dueLate': 'دورترین سررسید',
  'amountHigh': 'مانده بیشتر',
  'amountLow': 'مانده کمتر',
};

/// Per-tab empty state (R-273): icon, title and guidance for the
/// tab's kind. The action label is "${kind} جدید" (built by the
/// caller from [_kindLabels]).
const Map<String, (IconData, String, String)> _emptyContent = {
  'cheque': (
    Icons.receipt_outlined,
    'چکی ثبت نشده است',
    'چک‌های خود را اینجا ثبت کنید تا سررسیدشان را از دست ندهید.',
  ),
  'installment': (
    Icons.event_repeat_outlined,
    'قسطی ثبت نشده است',
    'اقساط خود را اینجا ثبت کنید تا سررسید هر قسط را از دست ندهید.',
  ),
  'debt': (
    Icons.request_quote_outlined,
    'بدهی ثبت نشده است',
    'بدهی‌های خود را اینجا ثبت کنید تا مانده و سررسیدشان همیشه جلو چشمتان باشد.',
  ),
};
