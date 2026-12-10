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
import 'package:paradise/reports/excel_export.dart';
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
  // Selected period for the reports (old R-170): this month, last
  // month, the current Jalali fiscal year (Farvardin 1 to Esfand
  // 29/30), or a custom month picked with the stepper. The cash
  // flow report follows the period; commissions are cumulative and
  // dues are a snapshot, as on screen.
  String _periodKind = 'month';
  // Selected Jalali month for the reports (old R-170).
  late int _reportJy;
  late int _reportJm;

  /// Start (inclusive) and end (exclusive) epoch millis of the
  /// selected period, plus its Persian label.
  ({int startMillis, int endMillis, String label}) get _reportRange {
    final now = jalaliFromMillis(DateTime.now().millisecondsSinceEpoch);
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
    final stamp = _periodKind == 'fiscalYear'
        ? 'fy-${now.jy}'
        : _periodKind == 'custom'
            ? '${_reportJy}-${_reportJm.toString().padLeft(2, '0')}'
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فایل اکسل ذخیره شد: ${file.path}')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ذخیرهٔ فایل اکسل ناموفق بود.')),
      );
    }
  }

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
          title: Text('تراکنش جدید'),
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
                  Text(
                    'انتقال بین حساب‌های خودم نه درآمد است و نه هزینه.',
                    style: ParadiseTypography.caption(context.paradisePalette),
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
              child: Text('ثبت'),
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
        title: Text('حسابداری'),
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
        child: Icon(Icons.add),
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
                      ? context.paradisePalette.success
                      : entry.kind == 'expense'
                          ? context.paradisePalette.danger
                          : context.paradisePalette.textSecondary,
                ),
                const SizedBox(width: ParadiseSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.description,
                          style: ParadiseTypography.cardTitle(context.paradisePalette)),
                      Text(
                        '${entry.kind == 'income' ? 'درآمد' : entry.kind == 'expense' ? 'هزینه' : 'انتقال'} • ${phase5Date(entry.dateMillis)}',
                        style: ParadiseTypography.caption(context.paradisePalette),
                      ),
                    ],
                  ),
                ),
                Text(formatTomanWithUnit(amount)),
                IconButton(
                  icon: Icon(Icons.delete_outline),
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
    final range = _reportRange;
    final flow = cashFlowReport(
      _entries,
      range.startMillis,
      range.endMillis,
    );
    final commission = commissionReport(_deals);
    final now = DateTime.now().millisecondsSinceEpoch;
    final dues = upcomingDues(_obligations, now);
    return ListView(
      padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
      children: [
        // One shared changeable period (old R-180): this month /
        // last month / fiscal year / a custom month.
        ParadiseCard(
          child: Column(
            children: [
              DropdownButtonFormField<String>(
                value: _periodKind,
                decoration: const InputDecoration(labelText: 'دورهٔ گزارش'),
                items: const [
                  DropdownMenuItem(value: 'month', child: Text('ماه جاری')),
                  DropdownMenuItem(
                    value: 'lastMonth',
                    child: Text('ماه گذشته'),
                  ),
                  DropdownMenuItem(
                    value: 'fiscalYear',
                    child: Text('سال مالی جاری'),
                  ),
                  DropdownMenuItem(
                    value: 'custom',
                    child: Text('ماه دلخواه'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _periodKind = v);
                },
              ),
              if (_periodKind == 'custom') ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      icon: Icon(Icons.chevron_right),
                      onPressed: () => _shiftMonth(1),
                    ),
                    Text(
                      '${jalaliMonthNamesFa[_reportJm - 1]} ${toFaDigits('$_reportJy')}',
                      style: ParadiseTypography.title(context.paradisePalette),
                    ),
                    IconButton(
                      icon: Icon(Icons.chevron_left),
                      onPressed: () => _shiftMonth(-1),
                    ),
                  ],
                ),
              ] else ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  range.label,
                  style: ParadiseTypography.title(context.paradisePalette),
                ),
              ],
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                'گزارش جریان نقد برای همین دوره است؛ کمیسیون‌ها مجموع کل و سررسیدها وضعیت امروز است.',
                style: ParadiseTypography.caption(context.paradisePalette),
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const ParadiseSectionHeader(title: 'گزارش کمیسیون‌ها'),
            TextButton.icon(
              icon: Icon(Icons.file_download_outlined),
              label: const Text('اکسل'),
              onPressed: () => _exportReport('commissions'),
            ),
          ],
        ),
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
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const ParadiseSectionHeader(title: 'گزارش جریان نقد'),
            TextButton.icon(
              icon: Icon(Icons.file_download_outlined),
              label: const Text('اکسل'),
              onPressed: () => _exportReport('cashflow'),
            ),
          ],
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              phase5InfoRow('درآمد', formatTomanWithUnit(flow.incomeRial)),
              phase5InfoRow('هزینه', formatTomanWithUnit(flow.expenseRial)),
              phase5InfoRow('خالص', formatTomanWithUnit(flow.netRial)),
              Text(
                'انتقال بین حساب‌های خودم در درآمد و هزینه حساب نمی‌شود.',
                style: ParadiseTypography.caption(context.paradisePalette),
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.cardGap),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const ParadiseSectionHeader(title: 'گزارش سررسیدها'),
            TextButton.icon(
              icon: Icon(Icons.file_download_outlined),
              label: const Text('اکسل'),
              onPressed: () => _exportReport('dues'),
            ),
          ],
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (dues.isEmpty)
                Text('تعهد بازی نیست.')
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
