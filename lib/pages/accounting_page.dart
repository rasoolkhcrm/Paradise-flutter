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
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/phase5_helpers.dart';

class AccountingPage extends StatefulWidget {
  const AccountingPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<AccountingPage> createState() => _AccountingPageState();
}

class _AccountingPageState extends State<AccountingPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  List<JournalEntry> _entries = [];
  List<Deal> _deals = [];
  List<Obligation> _obligations = [];
  bool _loading = true;
  // Selected Jalali month for the reports (old R-170).
  late int _reportJy;
  late int _reportJm;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    final now = jalaliFromMillis(DateTime.now().millisecondsSinceEpoch);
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
    final entries = await widget.store.loadJournal();
    final deals = await widget.store.loadDeals();
    final obligations = await widget.store.loadObligations();
    entries.sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _deals = deals;
      _obligations = obligations;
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
    final amountController = TextEditingController();
    final descriptionController = TextEditingController();
    final fromController = TextEditingController(text: 'بانک');
    final toController = TextEditingController(text: 'بانک');
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('تراکنش جدید'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: kind,
                  decoration: const InputDecoration(labelText: 'نوع'),
                  items: const [
                    DropdownMenuItem(value: 'income', child: Text('درآمد')),
                    DropdownMenuItem(value: 'expense', child: Text('هزینه')),
                    DropdownMenuItem(
                      value: 'transfer',
                      child: Text('انتقال بین حساب‌های خودم'),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => kind = v ?? 'income'),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                phase5Field(
                  label: 'مبلغ (تومان)',
                  controller: amountController,
                  keyboardType: TextInputType.number,
                ),
                phase5Field(label: 'شرح', controller: descriptionController),
                if (kind == 'transfer') ...[
                  phase5Field(label: 'از حساب', controller: fromController),
                  phase5Field(label: 'به حساب', controller: toController),
                ] else
                  phase5Field(
                    label: 'حساب',
                    controller: kind == 'income' ? toController : fromController,
                  ),
                if (kind == 'transfer')
                  const Text(
                    'انتقال بین حساب‌های خودم نه درآمد است و نه هزینه.',
                    style: ParadiseTypography.caption,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('ثبت'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final amount = readTomanField(context, amountController);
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
      );
    } else if (kind == 'expense') {
      entry = JournalEntry.expense(
        id: newPhase5Id('jrnl'),
        dateMillis: now,
        description: description,
        amountRial: amount,
        fromAccount: fromController.text.trim(),
      );
    } else {
      entry = JournalEntry.transfer(
        id: newPhase5Id('jrnl'),
        dateMillis: now,
        description: description,
        amountRial: amount,
        fromAccount: fromController.text.trim(),
        toAccount: toController.text.trim(),
      );
    }
    final ok = await widget.store.addJournalEntry(entry);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تراکنش نامتوازن است و ثبت نشد.')),
      );
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('حسابداری'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'تراکنش‌ها'),
            Tab(text: 'گزارش‌ها'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : TabBarView(
              controller: _tabs,
              children: [
                _journalList(),
                _reports(),
              ],
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: _addEntry,
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _journalList() {
    if (_entries.isEmpty) {
      return const Center(
        child: ParadiseEmptyState(
          icon: Icons.receipt_long_outlined,
          title: 'تراکنشی نیست',
          message: 'درآمد، هزینه یا انتقال را با دکمهٔ + ثبت کنید.',
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
      itemCount: _entries.length,
      itemBuilder: (context, index) {
        final entry = _entries[index];
        final amount = entry.totalDebits;
        return Padding(
          padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
          child: ParadiseCard(
            child: Row(
              children: [
                Icon(
                  entry.kind == 'income'
                      ? Icons.arrow_downward
                      : entry.kind == 'expense'
                          ? Icons.arrow_upward
                          : Icons.swap_horiz_outlined,
                  color: entry.kind == 'income'
                      ? ParadiseColors.success
                      : entry.kind == 'expense'
                          ? ParadiseColors.danger
                          : ParadiseColors.textSecondary,
                ),
                const SizedBox(width: ParadiseSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.description,
                          style: ParadiseTypography.cardTitle),
                      Text(
                        '${entry.kind == 'income' ? 'درآمد' : entry.kind == 'expense' ? 'هزینه' : 'انتقال'} • ${phase5Date(entry.dateMillis)}',
                        style: ParadiseTypography.caption,
                      ),
                    ],
                  ),
                ),
                Text(formatTomanWithUnit(amount)),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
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
        );
      },
    );
  }

  Widget _reports() {
    final range = jalaliMonthRange(_reportJy, _reportJm);
    final flow = cashFlowReport(_entries, range.startMillis, range.endMillis);
    final commission = commissionReport(_deals);
    final now = DateTime.now().millisecondsSinceEpoch;
    final dues = upcomingDues(_obligations, now);
    final monthName = jalaliMonthNamesFa[_reportJm - 1];
    return ListView(
      padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
      children: [
        // One shared changeable period (old R-180).
        ParadiseCard(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: () => _shiftMonth(1),
              ),
              Text(
                '$monthName ${toFaDigits('$_reportJy')}',
                style: ParadiseTypography.title,
              ),
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: () => _shiftMonth(-1),
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        const ParadiseSectionHeader(title: 'گزارش کمیسیون‌ها'),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              phase5InfoRow(
                'کمیسیون کل',
                formatTomanWithUnit(commission.totalRial),
              ),
              phase5InfoRow(
                'دریافتی',
                formatTomanWithUnit(commission.receivedRial),
              ),
              phase5InfoRow(
                'مانده',
                formatTomanWithUnit(commission.remainingRial),
              ),
              const Divider(),
              for (final deal in _deals)
                phase5InfoRow(
                  'فایل ${toFaDigits(deal.propertyCode)}',
                  'دریافتی ${formatToman(deal.receivedCommissionRial)} از ${formatToman(deal.totalCommissionRial)}',
                ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        const ParadiseSectionHeader(title: 'گزارش جریان نقد'),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              phase5InfoRow('درآمد', formatTomanWithUnit(flow.incomeRial)),
              phase5InfoRow('هزینه', formatTomanWithUnit(flow.expenseRial)),
              phase5InfoRow('خالص', formatTomanWithUnit(flow.netRial)),
              const Text(
                'انتقال بین حساب‌های خودم در درآمد و هزینه حساب نمی‌شود.',
                style: ParadiseTypography.caption,
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        const ParadiseSectionHeader(title: 'گزارش سررسیدها'),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (dues.isEmpty)
                const Text('تعهد بازی نیست.')
              else
                for (final due in dues.take(20))
                  phase5InfoRow(
                    due.title,
                    '${formatTomanWithUnit(due.remainingRial)} — ${phase5Date(due.dueDateMillis)}',
                  ),
            ],
          ),
        ),
      ],
    );
  }
}
