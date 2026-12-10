// Deals module (R-015, R-016; old R-042..R-044, R-097..R-100,
// R-102, R-103, R-169, R-177).
//
// A simple book (old R-097): one form — file by code/title, kind,
// final price, total commission with the automatic half split,
// buyer/seller names as plain text, notes. No person records on
// the deal itself. List cards carry a commission donut showing
// received versus remaining (old R-098). A deal completes only
// when the commission is fully received and the file is archived
// (old R-169); cancelling returns the file to available (old
// R-100). Partial commission can be scheduled as a cheque or an
// installment plan for the remainder (old R-103).
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/phase5_helpers.dart';

const Map<String, String> _kindLabels = {
  'buy': 'خرید',
  'sell': 'فروش',
  'rent': 'اجاره',
};

class DealsPage extends StatefulWidget {
  const DealsPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<DealsPage> createState() => _DealsPageState();
}

class _DealsPageState extends State<DealsPage> {
  List<Deal> _deals = [];
  List<PropertyFile> _properties = [];
  bool _loading = true;

  /// List filters and sort (old R-177): kind and status narrow the
  /// list; sort orders it by date or commission.
  String _kindFilter = 'all';
  String _statusFilter = 'all';
  String _sort = 'newest';

  List<Deal> get _visibleDeals {
    final visible = _deals.where((deal) {
      if (_kindFilter != 'all' && deal.kind != _kindFilter) {
        return false;
      }
      if (_statusFilter != 'all' && deal.status != _statusFilter) {
        return false;
      }
      return true;
    }).toList();
    switch (_sort) {
      case 'oldest':
        visible.sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
      case 'commissionHigh':
        visible.sort(
          (a, b) => b.totalCommissionRial.compareTo(a.totalCommissionRial),
        );
      case 'commissionLow':
        visible.sort(
          (a, b) => a.totalCommissionRial.compareTo(b.totalCommissionRial),
        );
      case 'newest':
      default:
        visible.sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
    }
    return visible;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final deals = await widget.store.loadDeals();
    final properties = await widget.store.loadProperties();
    if (!mounted) return;
    setState(() {
      _deals = deals;
      _properties = properties;
      _loading = false;
    });
  }

  Future<void> _openForm() async {
    final available =
        _properties.where((p) => p.status == 'available').toList();
    if (available.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('اول یک فایل ملکی فعال بسازید.'),
        ),
      );
      return;
    }
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => DealFormPage(store: widget.store, properties: available),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _openDetail(Deal deal) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => DealDetailPage(store: widget.store, deal: deal),
      ),
    );
    if (changed == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleDeals;
    return Scaffold(
      appBar: AppBar(title: Text('معامله‌ها')),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ParadiseSpacing.pagePadding,
                    vertical: ParadiseSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: DropdownButton<String>(
                          value: _kindFilter,
                          isExpanded: true,
                          items: const [
                            DropdownMenuItem(value: 'all', child: Text('همه نوع‌ها')),
                            DropdownMenuItem(value: 'buy', child: Text('خرید')),
                            DropdownMenuItem(value: 'sell', child: Text('فروش')),
                            DropdownMenuItem(value: 'rent', child: Text('اجاره')),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => _kindFilter = value);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      Expanded(
                        child: DropdownButton<String>(
                          value: _statusFilter,
                          isExpanded: true,
                          items: const [
                            DropdownMenuItem(value: 'all', child: Text('همه وضعیت‌ها')),
                            DropdownMenuItem(value: 'draft', child: Text('پیش‌نویس')),
                            DropdownMenuItem(value: 'active', child: Text('فعال')),
                            DropdownMenuItem(value: 'completed', child: Text('تکمیل‌شده')),
                            DropdownMenuItem(value: 'cancelled', child: Text('لغوشده')),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => _statusFilter = value);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      Expanded(
                        child: DropdownButton<String>(
                          value: _sort,
                          isExpanded: true,
                          items: const [
                            DropdownMenuItem(value: 'newest', child: Text('جدیدترین')),
                            DropdownMenuItem(value: 'oldest', child: Text('قدیمی‌ترین')),
                            DropdownMenuItem(value: 'commissionHigh', child: Text('کمیسیون بیشتر')),
                            DropdownMenuItem(value: 'commissionLow', child: Text('کمیسیون کمتر')),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() => _sort = value);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: visible.isEmpty
                      ? Center(
                          child: ParadiseEmptyState(
                            icon: Icons.handshake_outlined,
                            title: _deals.isEmpty
                                ? 'معامله‌ای نیست'
                                : 'معامله‌ای با این فیلتر نیست',
                            message: _deals.isEmpty
                                ? 'با دکمهٔ + یک معاملهٔ جدید ثبت کنید.'
                                : null,
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(
                            ParadiseSpacing.pagePadding,
                          ),
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final deal = visible[index];
                    final received = deal.totalCommissionRial == 0
                        ? 1.0
                        : deal.receivedCommissionRial /
                            deal.totalCommissionRial;
                    return Padding(
                      padding: const EdgeInsets.only(
                        bottom: ParadiseSpacing.sm,
                      ),
                      child: ParadiseCard(
                        onTap: () => _openDetail(deal),
                        child: Row(
                          children: [
                            // Commission donut (old R-098).
                            SizedBox(
                              width: 56,
                              height: 56,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  CircularProgressIndicator(
                                    value: received.clamp(0, 1).toDouble(),
                                    color: context.paradisePalette.primary,
                                    backgroundColor:
                                        context.paradisePalette.surface2,
                                    strokeWidth: 6,
                                  ),
                                  Text(
                                    toFaDigits(
                                      '${(received.clamp(0, 1) * 100).round()}٪',
                                    ),
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: ParadiseSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${_kindLabels[deal.kind] ?? deal.kind} — فایل ${toFaDigits(deal.propertyCode)}',
                                    style: ParadiseTypography.cardTitle(context.paradisePalette),
                                  ),
                                  Text(
                                    'قیمت نهایی: ${formatTomanWithUnit(deal.finalPriceRial)}',
                                    style: ParadiseTypography.body(context.paradisePalette),
                                  ),
                                  Text(
                                    'کمیسیون: دریافتی ${formatTomanWithUnit(deal.receivedCommissionRial)} از ${formatTomanWithUnit(deal.totalCommissionRial)}',
                                    style: ParadiseTypography.caption(context.paradisePalette),
                                  ),
                                  Text(
                                    deal.status == 'completed'
                                        ? 'تکمیل‌شده'
                                        : deal.status == 'cancelled'
                                            ? 'لغوشده'
                                            : deal.status == 'draft'
                                                ? 'پیش‌نویس'
                                                : 'فعال',
                                    style: ParadiseTypography.caption(context.paradisePalette),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: _openForm,
        child: Icon(Icons.add),
      ),
    );
  }
}

/// Simple deal form (old R-097).
class DealFormPage extends StatefulWidget {
  const DealFormPage({
    super.key,
    required this.store,
    required this.properties,
  });

  final Phase5Store store;
  final List<PropertyFile> properties;

  @override
  State<DealFormPage> createState() => _DealFormPageState();
}

class _DealFormPageState extends State<DealFormPage> {
  late String _propertyId;
  String _kind = 'sell';
  final _finalPrice = TextEditingController();
  final _commission = TextEditingController();
  final _buyer = TextEditingController();
  final _seller = TextEditingController();
  final _notes = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _propertyId = widget.properties.first.id;
  }

  @override
  void dispose() {
    _finalPrice.dispose();
    _commission.dispose();
    _buyer.dispose();
    _seller.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final finalPrice = readTomanField(context, _finalPrice);
    if (finalPrice == null) return;
    final commission = readTomanField(context, _commission);
    if (commission == null) return;
    final property =
        widget.properties.firstWhere((p) => p.id == _propertyId);
    final now = DateTime.now().millisecondsSinceEpoch;
    setState(() => _saving = true);
    await widget.store.upsertDeal(
      Deal(
        id: newPhase5Id('deal'),
        propertyId: property.id,
        propertyCode: property.code,
        kind: _kind,
        finalPriceRial: finalPrice,
        totalCommissionRial: commission,
        buyerName: _buyer.text.trim(),
        sellerName: _seller.text.trim(),
        notes: _notes.text.trim(),
        status: 'active',
        createdAtMillis: now,
        updatedAtMillis: now,
      ),
    );
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final property =
        widget.properties.firstWhere((p) => p.id == _propertyId);
    final commission = parseTomanInput(_commission.text);
    final (firstHalf, secondHalf) = commission == null
        ? (0, 0)
        : Deal(
            id: '',
            propertyId: '',
            propertyCode: '',
            kind: _kind,
            finalPriceRial: 0,
            totalCommissionRial: commission,
          ).commissionSplit();
    return Scaffold(
      appBar: AppBar(title: Text('معاملهٔ جدید')),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          DropdownButtonFormField<String>(
            value: _propertyId,
            decoration: const InputDecoration(labelText: 'فایل ملکی'),
            items: widget.properties
                .map(
                  (p) => DropdownMenuItem(
                    value: p.id,
                    child: Text(
                      '${p.title.isEmpty ? p.type : p.title} — ${toFaDigits(p.code)}',
                    ),
                  ),
                )
                .toList(),
            onChanged: (v) => setState(() => _propertyId = v ?? _propertyId),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          DropdownButtonFormField<String>(
            value: _kind,
            decoration: const InputDecoration(labelText: 'نوع معامله'),
            items: _kindLabels.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) => setState(() => _kind = v ?? 'sell'),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          phase5Field(
            label: 'قیمت نهایی (تومان)',
            controller: _finalPrice,
            keyboardType: TextInputType.number,
          ),
          TextField(
            controller: _commission,
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'کمیسیون کل (تومان)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          // Automatic half split (old R-097), shown live.
          Text(
            commission == null
                ? 'سهم هر طرف پس از وارد کردن کمیسیون نمایش داده می‌شود.'
                : 'تقسیم خودکار: ${formatTomanWithUnit(firstHalf)} + ${formatTomanWithUnit(secondHalf)}',
            style: ParadiseTypography.caption(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          phase5Field(label: 'نام خریدار', controller: _buyer),
          phase5Field(label: 'نام فروشنده', controller: _seller),
          phase5Field(label: 'یادداشت', controller: _notes, maxLines: 3),
          Text(
            'فایل «${property.title.isEmpty ? property.type : property.title}» پس از تکمیل معامله بایگانی می‌شود.',
            style: ParadiseTypography.caption(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          ParadisePrimaryButton(
            label: _saving ? 'در حال ذخیره…' : 'ثبت معامله',
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}

/// Deal detail: receipts, the remaining commission as a cheque or
/// installment plan, complete and cancel (old R-099, R-100, R-103,
/// R-169).
class DealDetailPage extends StatefulWidget {
  const DealDetailPage({super.key, required this.store, required this.deal});

  final Phase5Store store;
  final Deal deal;

  @override
  State<DealDetailPage> createState() => _DealDetailPageState();
}

class _DealDetailPageState extends State<DealDetailPage> {
  late Deal _deal;

  @override
  void initState() {
    super.initState();
    _deal = widget.deal;
  }

  Future<void> _addReceipt() async {
    final amountController = TextEditingController();
    String kind = 'receipt';
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('ثبت دریافت کمیسیون'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              phase5Field(
                label: 'مبلغ دریافتی (تومان)',
                controller: amountController,
                keyboardType: TextInputType.number,
              ),
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'نوع دریافت'),
                items: const [
                  DropdownMenuItem(value: 'receipt', child: Text('نقد / رسید')),
                  DropdownMenuItem(value: 'bank', child: Text('بانکی')),
                  DropdownMenuItem(value: 'cheque', child: Text('چک')),
                  DropdownMenuItem(value: 'installment', child: Text('قسط')),
                ],
                onChanged: (v) => setDialogState(() => kind = v ?? 'receipt'),
              ),
              Text(
                'ماندهٔ کمیسیون: ${formatTomanWithUnit(_deal.remainingCommissionRial)}',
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
              child: Text('ثبت'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final amount = readTomanField(context, amountController);
    if (amount == null) return;
    if (!_deal.canAddReceipt(amount)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('مبلغ بیشتر از ماندهٔ کمیسیون است.'),
        ),
      );
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final updated = _deal.copyWith(
      receipts: [
        ..._deal.receipts,
        CommissionReceipt(
          id: newPhase5Id('rcpt'),
          amountRial: amount,
          dateMillis: now,
          kind: kind,
        ),
      ],
      updatedAtMillis: now,
    );
    await widget.store.upsertDeal(updated);
    setState(() => _deal = updated);
  }

  /// Schedules the remaining commission as a cheque or an
  /// installment plan (old R-103).
  Future<void> _scheduleRemainder() async {
    if (_deal.remainingCommissionRial <= 0) return;
    String kind = 'cheque';
    DateTime due = DateTime.now().add(const Duration(days: 30));
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('زمان‌بندی ماندهٔ کمیسیون'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'نوع'),
                items: const [
                  DropdownMenuItem(value: 'cheque', child: Text('چک')),
                  DropdownMenuItem(value: 'installment', child: Text('قسط')),
                ],
                onChanged: (v) => setDialogState(() => kind = v ?? 'cheque'),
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
    final now = DateTime.now().millisecondsSinceEpoch;
    await widget.store.upsertObligation(
      Obligation(
        id: newPhase5Id('obl'),
        kind: kind,
        title: 'ماندهٔ کمیسیون معاملهٔ فایل ${toFaDigits(_deal.propertyCode)}',
        amountRial: _deal.remainingCommissionRial,
        dueDateMillis: due.millisecondsSinceEpoch,
        dealId: _deal.id,
        createdAtMillis: now,
        updatedAtMillis: now,
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('در صفحهٔ تعهدات ثبت شد.')),
    );
  }

  Future<void> _complete() async {
    if (!_deal.canComplete) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final completed = _deal.copyWith(
      status: 'completed',
      updatedAtMillis: now,
      completedAtMillis: now,
    );
    await widget.store.upsertDeal(completed);
    // Completing archives the file (old R-100, R-169).
    final files = await widget.store.loadProperties();
    final file = files.where((f) => f.id == _deal.propertyId).firstOrNull;
    if (file != null) {
      await widget.store.upsertProperty(
        file.copyWith(status: 'archived', updatedAtMillis: now),
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _cancel() async {
    final confirmed = await confirmDelete(context, 'لغو معامله');
    if (!confirmed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cancelled = _deal.copyWith(status: 'cancelled', updatedAtMillis: now);
    await widget.store.upsertDeal(cancelled);
    // Cancelling returns the file to available (old R-100).
    final files = await widget.store.loadProperties();
    final file = files.where((f) => f.id == _deal.propertyId).firstOrNull;
    if (file != null) {
      await widget.store.upsertProperty(
        file.copyWith(status: 'available', updatedAtMillis: now),
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final (firstHalf, secondHalf) = _deal.commissionSplit();
    return Scaffold(
      appBar: AppBar(
        title: Text('${_kindLabels[_deal.kind] ?? _deal.kind} — فایل ${toFaDigits(_deal.propertyCode)}'),
        actions: [
          IconButton(
            icon: Icon(Icons.delete_outline),
            onPressed: () async {
              final confirmed = await confirmDelete(context, 'حذف معامله');
              if (!confirmed) return;
              await widget.store.deleteDeal(_deal, '');
              if (context.mounted) Navigator.of(context).pop(true);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                phase5InfoRow(
                  'قیمت نهایی',
                  formatTomanWithUnit(_deal.finalPriceRial),
                ),
                phase5InfoRow(
                  'کمیسیون کل',
                  formatTomanWithUnit(_deal.totalCommissionRial),
                ),
                phase5InfoRow(
                  'تقسیم خودکار',
                  '${formatTomanWithUnit(firstHalf)} + ${formatTomanWithUnit(secondHalf)}',
                ),
                phase5InfoRow(
                  'دریافتی',
                  formatTomanWithUnit(_deal.receivedCommissionRial),
                ),
                phase5InfoRow(
                  'مانده',
                  formatTomanWithUnit(_deal.remainingCommissionRial),
                ),
                if (_deal.buyerName.isNotEmpty)
                  phase5InfoRow('خریدار', _deal.buyerName),
                if (_deal.sellerName.isNotEmpty)
                  phase5InfoRow('فروشنده', _deal.sellerName),
                if (_deal.notes.isNotEmpty)
                  phase5InfoRow('یادداشت', _deal.notes),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          const ParadiseSectionHeader(title: 'رسیدها'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_deal.receipts.isEmpty)
            const ParadiseCard(child: Text('هنوز رسیدی ثبت نشده است.'))
          else
            for (final receipt in _deal.receipts)
              Padding(
                padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
                child: ParadiseCard(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${receipt.kind == 'cheque' ? 'چک' : receipt.kind == 'installment' ? 'قسط' : receipt.kind == 'bank' ? 'بانکی' : 'رسید'} — ${phase5Date(receipt.dateMillis)}',
                        ),
                      ),
                      Text(formatTomanWithUnit(receipt.amountRial)),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: ParadiseSpacing.lg),
          if (_deal.status == 'active') ...[
            ParadisePrimaryButton(
              label: 'ثبت دریافت کمیسیون',
              icon: Icons.receipt_long_outlined,
              onPressed: _addReceipt,
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            if (_deal.remainingCommissionRial > 0)
              OutlinedButton.icon(
                onPressed: _scheduleRemainder,
                icon: Icon(Icons.schedule_outlined),
                label: Text('مانده را به‌صورت چک / قسط زمان‌بندی کن'),
              ),
            const SizedBox(height: ParadiseSpacing.sm),
            FilledButton.icon(
              onPressed: _deal.canComplete ? _complete : null,
              icon: Icon(Icons.check_circle_outline),
              label: Text('تکمیل معامله و بایگانی فایل'),
            ),
            if (!_deal.canComplete)
              Padding(
                padding: EdgeInsets.only(top: ParadiseSpacing.sm),
                child: Text(
                  'تکمیل فقط وقتی ممکن است که کمیسیون کامل دریافت شده باشد.',
                  style: ParadiseTypography.caption(context.paradisePalette),
                ),
              ),
            const SizedBox(height: ParadiseSpacing.sm),
            TextButton(
              onPressed: _cancel,
              child: Text('لغو معامله (بازگرداندن فایل)'),
            ),
          ] else
            ParadiseBanner(
              message: _deal.status == 'completed'
                  ? 'این معامله تکمیل و فایل آن بایگانی شده است.'
                  : 'این معامله لغو شده و فایل آن به حالت فعال برگشته است.',
              isWarning: false,
            ),
        ],
      ),
    );
  }
}
