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
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/phase5_helpers.dart';

const Map<String, String> _kindLabels = {
  'cheque': 'چک',
  'installment': 'قسط',
  'debt': 'بدهی',
};

class ObligationsPage extends StatefulWidget {
  const ObligationsPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<ObligationsPage> createState() => _ObligationsPageState();
}

class _ObligationsPageState extends State<ObligationsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  List<Obligation> _obligations = [];
  bool _loading = true;
  String _statusFilter = 'all';
  String _query = '';
  final _searchController = TextEditingController();

  /// Sort order (old R-178): nearest due first, latest due first,
  /// or by remaining amount.
  String _sort = 'dueSoon';

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final obligations = await widget.store.loadObligations();
    if (!mounted) return;
    setState(() {
      _obligations = obligations;
      _loading = false;
    });
  }

  String get _currentKind {
    return ['cheque', 'installment', 'debt'][_tabs.index];
  }

  List<Obligation> _visible(String kind) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return _obligations.where((o) {
      if (o.kind != kind) return false;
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
    DateTime due = DateTime.now().add(const Duration(days: 30));
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('${_kindLabels[kind]} جدید'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                phase5Field(label: 'عنوان', controller: titleController),
                phase5Field(label: 'طرف حساب', controller: personController),
                phase5Field(
                  label: 'مبلغ (تومان)',
                  controller: amountController,
                  keyboardType: TextInputType.number,
                ),
                Row(
                  children: [
                    Text('سررسید: ${phase5Date(due.millisecondsSinceEpoch)}'),
                    TextButton(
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
                      child: Text('تغییر'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text('ذخیره'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final amount = readTomanField(context, amountController);
    if (amount == null) return;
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
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('تسویه'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'مانده: ${formatTomanWithUnit(obligation.remainingRial)}',
            ),
            const SizedBox(height: ParadiseSpacing.md),
            phase5Field(
              label: 'مبلغ تسویه (تومان)',
              controller: amountController,
              keyboardType: TextInputType.number,
            ),
            Text(
              'تسویهٔ کامل، تعهد را «تسویه‌شده» می‌کند؛ تسویهٔ جزئی مانده را زنده نگه می‌دارد.',
              style: ParadiseTypography.caption(context.paradisePalette),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('ثبت تسویه'),
          ),
        ],
      ),
    );
    if (saved != true) return;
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('مبلغ تسویه بیشتر از مانده است.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final upcoming = upcomingDues(_obligations, now);
    final overdueCount = _obligations
        .where((o) => !o.isSettled && o.dueDateMillis < now)
        .length;
    final dueTodayCount = _obligations.where((o) {
      if (o.isSettled) return false;
      final due = DateTime.fromMillisecondsSinceEpoch(o.dueDateMillis);
      final today = DateTime.now();
      return due.year == today.year &&
          due.month == today.month &&
          due.day == today.day;
    }).length;
    return Scaffold(
      appBar: AppBar(
        title: Text('تعهدات'),
        actions: [
          // Add button in the tabs row (old R-213): creates an
          // obligation of the current tab's kind.
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'جدید',
            onPressed: _addObligation,
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          onTap: (_) => setState(() {}),
          tabs: const [
            Tab(text: 'چک‌ها'),
            Tab(text: 'اقساط'),
            Tab(text: 'بدهی‌ها'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : Column(
              children: [
                // Shared upcoming-dues overview (old R-165, R-178).
                Padding(
                  padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
                  child: ParadiseCard(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _summaryCell('امروز', toFaDigits('$dueTodayCount')),
                        _summaryCell('سررسیدگذشته', toFaDigits('$overdueCount')),
                        _summaryCell(
                          'در راه',
                          toFaDigits('${upcoming.length}'),
                        ),
                        _summaryCell(
                          'ماندهٔ کل',
                          formatToman(
                            upcoming.fold(
                              0,
                              (s, o) => s + o.remainingRial,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          onChanged: (v) => setState(() => _query = v),
                          decoration: const InputDecoration(
                            hintText: 'جستجو…',
                            prefixIcon: Icon(Icons.search),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.all(
                                Radius.circular(ParadiseRadii.small),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      DropdownButton<String>(
                        value: _sort,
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
                      const SizedBox(width: ParadiseSpacing.sm),
                      DropdownButton<String>(
                        value: _statusFilter,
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
                          if (v != null) setState(() => _statusFilter = v);
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: [
                      for (final kind in ['cheque', 'installment', 'debt'])
                        _obligationList(kind),
                    ],
                  ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: _addObligation,
        child: Icon(Icons.add),
      ),
    );
  }

  Widget _summaryCell(String label, String value) {
    return Column(
      children: [
        Text(value, style: ParadiseTypography.balanceSmall(context.paradisePalette)),
        Text(label, style: ParadiseTypography.caption(context.paradisePalette)),
      ],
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
        ),
      );
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    return ListView.builder(
      padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final obligation = items[index];
        final overdue = !obligation.isSettled && obligation.dueDateMillis < now;
        return Padding(
          padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
          child: ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        obligation.title,
                        style: ParadiseTypography.cardTitle(context.paradisePalette),
                      ),
                    ),
                    Text(
                      formatTomanWithUnit(obligation.amountRial),
                      style: ParadiseTypography.balanceSmall(context.paradisePalette),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'سررسید: ${phase5Date(obligation.dueDateMillis)}'
                  '${obligation.personName.isNotEmpty ? ' • ${obligation.personName}' : ''}',
                  style: ParadiseTypography.caption(context.paradisePalette),
                ),
                Text(
                  obligation.isSettled
                      ? 'تسویه‌شده'
                      : 'مانده: ${formatTomanWithUnit(obligation.remainingRial)}'
                          '${overdue ? ' • سررسیدگذشته' : ''}',
                  style: ParadiseTypography.body(context.paradisePalette).copyWith(
                    color: overdue
                        ? context.paradisePalette.danger
                        : context.paradisePalette.text,
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Row(
                  children: [
                    if (!obligation.isSettled)
                      FilledButton(
                        onPressed: () => _settle(obligation),
                        child: Text('تسویه'),
                      ),
                    const SizedBox(width: ParadiseSpacing.sm),
                    if (!obligation.isSettled &&
                        obligation.kind == 'cheque')
                      OutlinedButton(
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
                        child: Text('برگشت خورد'),
                      ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(Icons.delete_outline),
                      onPressed: () async {
                        final confirmed =
                            await confirmDelete(context, 'حذف تعهد');
                        if (!confirmed) return;
                        await widget.store
                            .deleteObligation(obligation, '');
                        await _load();
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
