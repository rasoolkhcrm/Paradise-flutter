// Assets page (R-015, R-016; old R-004, R-035, R-065..R-067,
// R-036, R-119, R-064, R-066, R-182, R-238).
//
// Personal assets — gold, coins, dollars, cash and other — with
// amount, unit and purchase price. Live TGJU prices for coin,
// dollar and gold, with source and time (old R-036, R-073); the
// fetch is best-effort and the app falls back to the purchase price
// when offline. The bank accounts page stays reachable from here
// (the Assets tab). Cash counts in the totals like every other
// kind (old R-182).
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';

const Map<String, String> _kindLabels = {
  'gold': 'طلا',
  'coin': 'سکه',
  'dollar': 'دلار',
  'cash': 'نقد',
  'other': 'سایر',
};

const Map<String, String> _coinLabels = {
  'sekee': 'سکهٔ امامی',
  'sekeb': 'سکهٔ بهار آزادی',
  'nim': 'نیم‌سکه',
  'rob': 'ربع‌سکه',
};

class AssetsPage extends StatefulWidget {
  const AssetsPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<AssetsPage> createState() => _AssetsPageState();
}

class _AssetsPageState extends State<AssetsPage> {
  List<PersonalAsset> _assets = [];
  TgjuPrices? _prices;

  /// Append-only price history (old R-005), newest first.
  List<TgjuPrices> _priceHistory = [];
  bool _loading = true;
  bool _refreshingPrices = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final assets = await widget.store.loadAssets();
    final history = await loadPriceHistory();
    if (!mounted) return;
    setState(() {
      _assets = assets;
      _priceHistory = history;
      _loading = false;
    });
    await _refreshPrices();
  }

  Future<void> _refreshPrices() async {
    if (_refreshingPrices) return;
    setState(() => _refreshingPrices = true);
    final prices = await fetchTgjuPrices();
    if (prices != null) {
      await recordPriceHistory(prices);
    }
    if (!mounted) return;
    setState(() {
      _prices = prices;
      _priceHistory = prices == null
          ? _priceHistory
          : [prices, ..._priceHistory].take(tgjuHistoryMaxEntries).toList();
      _refreshingPrices = false;
    });
  }

  int get _totalRial {
    var total = 0;
    for (final asset in _assets) {
      total += asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
          asset.purchaseValueRial() ??
          0;
    }
    return total;
  }

  Future<void> _editAsset([PersonalAsset? existing]) async {
    String kind = existing?.kind ?? 'gold';
    String coinKey = existing?.rateKey ?? 'sekee';
    final nameController = TextEditingController(
      text: existing?.name ?? '',
    );
    final amountController = TextEditingController(
      text: existing == null ? '' : existing.amount.toString(),
    );
    final unitController = TextEditingController(
      text: existing?.unit ?? '',
    );
    final priceController = TextEditingController(
      text: existing?.purchasePriceRial == null
          ? ''
          : (existing!.purchasePriceRial! ~/ 10).toString(),
    );
    final reasonController = TextEditingController();
    final salePriceController = TextEditingController(
      text: existing?.estimatedSalePriceRial == null
          ? ''
          : (existing!.estimatedSalePriceRial! ~/ 10).toString(),
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'دارایی جدید' : 'ویرایش دارایی'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: kind,
                  decoration: const InputDecoration(labelText: 'نوع دارایی'),
                  items: _kindLabels.entries
                      .map(
                        (e) => DropdownMenuItem(
                          value: e.key,
                          child: Text(e.value),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setDialogState(() => kind = v ?? 'gold'),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                if (kind == 'coin')
                  DropdownButtonFormField<String>(
                    value: coinKey,
                    decoration: const InputDecoration(labelText: 'نوع سکه'),
                    items: _coinLabels.entries
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.key,
                            child: Text(e.value),
                          ),
                        )
                        .toList(),
                    onChanged: (v) =>
                        setDialogState(() => coinKey = v ?? 'sekee'),
                  ),
                if (kind == 'coin') const SizedBox(height: ParadiseSpacing.md),
                phase5Field(label: 'نام', controller: nameController),
                phase5Field(
                  label: kind == 'gold'
                      ? 'مقدار (گرم)'
                      : kind == 'coin'
                          ? 'تعداد'
                          : kind == 'dollar'
                              ? 'مقدار (دلار)'
                              : kind == 'cash'
                                  ? 'مبلغ (تومان)'
                                  : 'مقدار',
                  controller: amountController,
                  keyboardType: TextInputType.number,
                ),
                phase5Field(label: 'واحد', controller: unitController),
                phase5Field(
                  label: 'قیمت خرید هر واحد (تومان)',
                  controller: priceController,
                  keyboardType: TextInputType.number,
                ),
                // A personal real-estate asset asks for an estimated
                // sale price in addition to the purchase price,
                // informational only, feeding no totals (old R-119).
                if (kind == 'other')
                  phase5Field(
                    label: 'قیمت فروش تخمینی (تومان، اختیاری)',
                    controller: salePriceController,
                    keyboardType: TextInputType.number,
                  ),
                // A quantity change requires a stated reason
                // (old R-066) — but only when the quantity really
                // changed (old R-238).
                if (existing != null &&
                    amountController.text.trim() !=
                        existing.amount.toString())
                  phase5Field(
                    label: 'دلیل تغییر مقدار (الزامی)',
                    controller: reasonController,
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
    final amount = parseQuantityInput(amountController.text);
    if (amount == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('مقدار معتبر نیست.')),
      );
      return;
    }
    final quantityChanged =
        existing != null && amount != existing.amount;
    if (quantityChanged && reasonController.text.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تغییر مقدار نیازمند ذکر دلیل است.'),
        ),
      );
      return;
    }
    final purchasePrice = kind == 'cash'
        // Cash is entered in Toman: one unit is one Toman, worth
        // 10 Rial, so the value is amount x 10 Rial.
        ? 10
        : priceController.text.trim().isEmpty
            ? null
            : parseTomanInput(priceController.text);
    final estimatedSalePrice = kind == 'other' &&
            salePriceController.text.trim().isNotEmpty
        ? parseTomanInput(salePriceController.text)
        : existing?.estimatedSalePriceRial;
    // Cash is entered in Toman and stored as Rial per unit of 1.
    final now = DateTime.now().millisecondsSinceEpoch;
    final rateKey = kind == 'gold'
        ? 'geram18'
        : kind == 'coin'
            ? coinKey
            : kind == 'dollar'
                ? 'price_dollar_rl'
                : '';
    await widget.store.upsertAsset(
      PersonalAsset(
        id: existing?.id ?? newPhase5Id('asset'),
        kind: kind,
        name: nameController.text.trim().isEmpty
            ? _kindLabels[kind]!
            : nameController.text.trim(),
        amount: amount,
        unit: unitController.text.trim().isEmpty
            ? (kind == 'gold'
                ? 'گرم'
                : kind == 'coin'
                    ? 'عدد'
                    : kind == 'dollar'
                        ? 'دلار'
                        : kind == 'cash'
                            ? 'تومان'
                            : '')
            : unitController.text.trim(),
        purchasePriceRial: purchasePrice,
        purchaseAtMillis: existing?.purchaseAtMillis ?? now,
        rateKey: rateKey,
        lastQuantityChangeReason: quantityChanged
            ? reasonController.text.trim()
            : (existing?.lastQuantityChangeReason ?? ''),
        estimatedSalePriceRial: estimatedSalePrice,
        createdAtMillis: existing?.createdAtMillis ?? now,
        updatedAtMillis: now,
      ),
    );
    await _load();
  }

  Future<void> _deleteAsset(PersonalAsset asset) async {
    // Deleting a personal asset requires a mandatory reason of up
    // to 500 characters (old R-064).
    final reason = await askDeleteReason(context);
    if (reason == null || reason.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('حذف دارایی نیازمند ذکر دلیل است.')),
      );
      return;
    }
    await widget.store.deleteAsset(asset, reason);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('دارایی‌ها'),
        actions: [
          IconButton(
            icon: _refreshingPrices
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(Icons.refresh_outlined),
            tooltip: 'به‌روزرسانی قیمت‌های زنده',
            onPressed: _refreshPrices,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : ListView(
              padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
              children: [
                ParadiseCard(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => BankAccountsPage(phase5Store: widget.store),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.account_balance_outlined),
                      const SizedBox(width: ParadiseSpacing.md),
                      Expanded(
                        child: Text(
                          'حساب‌های بانکی',
                          style: ParadiseTypography.cardTitle(context.paradisePalette),
                        ),
                      ),
                      Icon(Icons.chevron_left),
                    ],
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.cardGap),
                ParadiseCard(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          BankSmsPage(phase5Store: widget.store),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.sms_outlined),
                      const SizedBox(width: ParadiseSpacing.md),
                      Expanded(
                        child: Text(
                          'پیامک‌های بانکی',
                          style: ParadiseTypography.cardTitle(context.paradisePalette),
                        ),
                      ),
                      Icon(Icons.chevron_left),
                    ],
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.cardGap),
                ParadiseCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      phase5InfoRow(
                        'مجموع دارایی‌های شخصی',
                        formatTomanWithUnit(_totalRial),
                      ),
                      if (_prices != null)
                        Text(
                          'قیمت‌های زنده: $tgjuSourceLabel — ${phase5Date(_prices!.fetchedAtMillis)}',
                          style: ParadiseTypography.caption(context.paradisePalette),
                        )
                      else
                        Text(
                          'قیمت زنده در دسترس نیست؛ ارزش‌ها با قیمت خرید محاسبه شده‌اند.',
                          style: ParadiseTypography.caption(context.paradisePalette),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.cardGap),
                if (_priceHistory.length > 1) ...[
                  const ParadiseSectionHeader(title: 'سابقه قیمت‌ها'),
                  const SizedBox(height: ParadiseSpacing.sm),
                  for (final entry in _priceHistory.take(5))
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: ParadiseSpacing.sm,
                      ),
                      child: ParadiseCard(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(phase5Date(entry.fetchedAtMillis)),
                            Text(
                              [
                                if (entry.priceRialFor('price_dollar_rl') !=
                                    null)
                                  'دلار ${formatToman(entry.priceRialFor('price_dollar_rl')!)}',
                                if (entry.priceRialFor('geram18') != null)
                                  'طلا ${formatToman(entry.priceRialFor('geram18')!)}',
                              ].join(' • '),
                              style: ParadiseTypography.caption(
                                context.paradisePalette,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: ParadiseSpacing.cardGap),
                ],
                const ParadiseSectionHeader(title: 'دارایی‌های شخصی'),
                const SizedBox(height: ParadiseSpacing.sm),
                if (_assets.isEmpty)
                  const ParadiseCard(
                    child: Text(
                      'هنوز دارایی ثبت نشده است. طلا، سکه، دلار، نقد و سایر دارایی‌ها را اینجا ثبت کنید.',
                    ),
                  )
                else
                  for (final asset in _assets)
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: ParadiseSpacing.sm,
                      ),
                      child: ParadiseCard(
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    asset.name,
                                    style: ParadiseTypography.cardTitle(context.paradisePalette),
                                  ),
                                  Text(
                                    '${_kindLabels[asset.kind] ?? asset.kind} • ${toFaDigits('${asset.amount}')} ${asset.unit}',
                                    style: ParadiseTypography.caption(context.paradisePalette),
                                  ),
                                  if (asset.rateKey.isNotEmpty &&
                                      _prices?.priceRialFor(asset.rateKey) !=
                                          null)
                                    Text(
                                      'قیمت زندهٔ هر واحد: ${formatTomanWithUnit(_prices!.priceRialFor(asset.rateKey)!)} ($tgjuSourceLabel)',
                                      style: ParadiseTypography.caption(context.paradisePalette),
                                    ),
                                ],
                              ),
                            ),
                            Text(
                              formatTomanWithUnit(
                                asset.currentValueRial(
                                      _prices?.priceRialFor(asset.rateKey),
                                    ) ??
                                    asset.purchaseValueRial() ??
                                    0,
                              ),
                              style: ParadiseTypography.balanceSmall(context.paradisePalette),
                            ),
                            IconButton(
                              icon: Icon(Icons.edit_outlined),
                              onPressed: () => _editAsset(asset),
                            ),
                            IconButton(
                              icon: Icon(Icons.delete_outline),
                              onPressed: () => _deleteAsset(asset),
                            ),
                          ],
                        ),
                      ),
                    ),
              ],
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editAsset(),
        child: Icon(Icons.add),
      ),
    );
  }
}
