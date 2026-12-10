// Assets page (R-015, R-016; old R-004, R-035, R-065..R-067,
// R-036, R-119, R-064, R-066, R-182, R-238).
//
// Personal assets — gold, coins, dollars, cash and other — with
// amount, unit and purchase price. Live TGJU prices for coin,
// dollar and gold, with source and time (old R-036, R-073); the
// fetch is best-effort and the app falls back to the purchase price
// when offline. Cash counts in the totals like every other
// kind (old R-182).
//
// Two sections (R-247): bank accounts FIRST — the real per-bank
// gradient cards with ALL transactions below them (newest first,
// new ones marked "جدید", every row naming its bank) — and then
// the personal assets section. The bank accounts are no longer a
// navigation row that hides them.
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/pages/account_history_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_ui.dart';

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

/// Property kinds for a personal real-estate asset (old R-119).
const Map<String, String> _propertyKindLabels = {
  'apartment': 'آپارتمان',
  'house': 'خانه / ویلا',
  'land': 'زمین',
  'shop': 'مغازه',
  'office': 'دفتر',
  'garden': 'باغ',
  'other': 'سایر',
};

class AssetsPage extends StatefulWidget {
  const AssetsPage({super.key, required this.store, this.scrollToTopSignal});

  final Phase5Store store;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  @override
  State<AssetsPage> createState() => _AssetsPageState();
}

class _AssetsPageState extends State<AssetsPage> {
  final _scroll = ScrollController();
  List<PersonalAsset> _assets = [];
  TgjuPrices? _prices;

  /// Append-only price history (old R-005), newest first.
  List<TgjuPrices> _priceHistory = [];
  bool _loading = true;
  bool _refreshingPrices = false;

  /// Bank section (R-246/R-247): the ledger is read directly
  /// (same JsonStore backend as BankAccountsPage), so this page
  /// shows the real accounts and the real unified transaction
  /// list — not a navigation row that hides them.
  final LedgerStore _ledger = LedgerStore(backend: JsonStore());
  List<BankAccount> _bankAccounts = [];
  List<LedgerDocument> _transactions = [];

  /// Transactions still waiting for a reason (R-088): these are
  /// the NEW transactions, shown first and marked "جدید".
  Set<String> _pendingReasonIds = {};

  @override
  void initState() {
    super.initState();
    widget.scrollToTopSignal?.addListener(_scrollToTop);
    _load();
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls the page to the top (R-212f).
  void _scrollToTop() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: ParadiseMotion.fast,
      curve: ParadiseMotion.easeOut,
    );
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
    await _loadBankData();
    await _refreshPrices();
  }

  /// Loads the bank section: every account, the unified
  /// transaction list newest first (R-149), and the pending-reason
  /// set that marks the NEW transactions. A failure is silent:
  /// the bank section shows its empty state and the next load
  /// retries.
  Future<void> _loadBankData() async {
    try {
      final accounts = await _ledger.loadAccounts();
      final docs = await _ledger.loadDocuments();
      final txs = docs.where((d) => d.kind == 'transaction').toList();
      txs.sort((a, b) {
        final aTime = a.smsDateMillis ?? a.createdAtMillis;
        final bTime = b.smsDateMillis ?? b.createdAtMillis;
        return bTime.compareTo(aTime);
      });
      final pending = await _ledger.loadPendingReasons();
      if (!mounted) return;
      setState(() {
        _bankAccounts = accounts;
        _transactions = txs;
        _pendingReasonIds = pending.toSet();
      });
    } catch (_) {
      // The bank section stays as it was; personal assets below
      // are unaffected.
    }
  }

  /// Opens the account history for one bank card.
  void _openHistory(BankAccount account) {
    Navigator.of(context)
        .push(
      paradisePageRoute(
        (_) => AccountHistoryPage(account: account, locale: 'fa'),
      ),
    )
        .then((_) => _loadBankData());
  }

  /// Opens the shared reason sheet for one transaction (R-088,
  /// R-118): the exact same sheet BankAccountsPage uses — same
  /// reason chips, same classification links to deals and
  /// obligations, same rejection. Saving reloads the bank
  /// section, so a reasoned transaction loses its "جدید" mark.
  Future<void> _openReasonSheet(LedgerDocument doc) async {
    final changed = await showTransactionReasonSheet(
      context: context,
      ledger: _ledger,
      doc: doc,
      phase5Store: widget.store,
    );
    if (!changed || !mounted) {
      return;
    }
    await _loadBankData();
  }

  /// Compact bank + account label for one transaction row (R-149):
  /// the bank display name and the last four digits of the card
  /// (or the account number when there is no card), masked exactly
  /// like the BankAccountsPage rows.
  String _accountLabel(BankAccount? account) {
    if (account == null) {
      return '';
    }
    final name = bankDisplayName(account.bankName, 'fa');
    final number = account.cardNumber.isNotEmpty
        ? account.cardNumber
        : account.accountNumber;
    final digits = toLatinDigits(number).replaceAll(RegExp(r'\D'), '');
    final last4 = digits.isEmpty
        ? ''
        : digits.length <= 4
            ? digits
            : digits.substring(digits.length - 4);
    final masked = last4.isEmpty ? '' : '•••• ${toFaDigits(last4)}';
    if (name.isEmpty) {
      return masked;
    }
    if (masked.isEmpty) {
      return name;
    }
    return '$name • $masked';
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
      // A failed refresh keeps the last known prices (old R-073):
      // wiping them would hide the live values and their time.
      if (prices != null) {
        _prices = prices;
      }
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
    // An unset property kind shows as 'other' (سایر) in the
    // dropdown; '' matches no menu item and would throw.
    String propertyKind = existing?.propertyKind ?? '';
    if (propertyKind.isEmpty) propertyKind = 'other';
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
    final descriptionController = TextEditingController(
      text: existing?.description ?? '',
    );
    final salePriceController = TextEditingController(
      text: existing?.estimatedSalePriceRial == null
          ? ''
          : (existing!.estimatedSalePriceRial! ~/ 10).toString(),
    );
    // Purchase date (old R-004): editable, not always "now".
    DateTime purchaseAt = existing?.purchaseAtMillis == null
        ? DateTime.now()
        : DateTime.fromMillisecondsSinceEpoch(existing!.purchaseAtMillis!);
    final saved = await showParadiseSheet<bool>(
      context: context,
      title: existing == null ? 'دارایی جدید' : 'ویرایش دارایی',
      child: StatefulBuilder(
        builder: (context, setDialogState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                onChanged: (v) => setDialogState(() => coinKey = v ?? 'sekee'),
              ),
            if (kind == 'coin') const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              controller: nameController,
              label: 'نام',
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              controller: amountController,
              label: kind == 'gold'
                  ? 'مقدار (گرم)'
                  : kind == 'coin'
                      ? 'تعداد'
                      : kind == 'dollar'
                          ? 'مقدار (دلار)'
                          : kind == 'cash'
                              ? 'مبلغ (تومان)'
                              : 'مقدار',
              keyboardType: TextInputType.number,
              normalizeDigits: true,
              onChanged: (_) => setDialogState(() {}),
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              controller: unitController,
              label: 'واحد',
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              controller: priceController,
              label: 'قیمت خرید هر واحد (تومان)',
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'تاریخ خرید: ${phase5Date(purchaseAt.millisecondsSinceEpoch)}',
                  ),
                ),
                ParadiseTextButton(
                  label: 'تغییر',
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: purchaseAt,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                    );
                    if (picked != null) {
                      setDialogState(() => purchaseAt = picked);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              controller: descriptionController,
              label: 'توضیحات',
              maxLines: 3,
            ),
            // A personal real-estate asset asks for an estimated
            // sale price in addition to the purchase price,
            // informational only, feeding no totals (old R-119).
            if (kind == 'other') ...[
              const SizedBox(height: ParadiseSpacing.md),
              DropdownButtonFormField<String>(
                value: propertyKind,
                decoration: const InputDecoration(labelText: 'نوع ملک'),
                items: _propertyKindLabels.entries
                    .map(
                      (e) => DropdownMenuItem(
                        value: e.key,
                        child: Text(e.value),
                      ),
                    )
                    .toList(),
                onChanged: (v) =>
                    setDialogState(() => propertyKind = v ?? 'other'),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              ParadiseTextField(
                controller: salePriceController,
                label: 'قیمت فروش تخمینی (تومان، اختیاری)',
                keyboardType: TextInputType.number,
                normalizeDigits: true,
              ),
            ],
            // A quantity change requires a stated reason
            // (old R-066) — but only when the quantity really
            // changed (old R-238).
            if (existing != null &&
                amountController.text.trim() != existing.amount.toString()) ...[
              const SizedBox(height: ParadiseSpacing.md),
              ParadiseTextField(
                controller: reasonController,
                label: 'دلیل تغییر مقدار (الزامی)',
              ),
            ],
            const SizedBox(height: ParadiseSpacing.lg),
            ParadiseButton(
              label: 'ذخیره',
              icon: Icons.check,
              fullWidth: true,
              onPressed: () => Navigator.of(context).pop(true),
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseTextButton(
              label: 'انصراف',
              onPressed: () => Navigator.of(context).pop(false),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final amount = parseQuantityInput(amountController.text);
    if (amount == null) {
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'مقدار معتبر نیست.',
        isError: true,
      );
      return;
    }
    final quantityChanged = existing != null && amount != existing.amount;
    if (quantityChanged && reasonController.text.trim().isEmpty) {
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'تغییر مقدار نیازمند ذکر دلیل است.',
        isError: true,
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
    final estimatedSalePrice =
        kind == 'other' && salePriceController.text.trim().isNotEmpty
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
        purchaseAtMillis: purchaseAt.millisecondsSinceEpoch,
        description: descriptionController.text.trim(),
        rateKey: rateKey,
        lastQuantityChangeReason: quantityChanged
            ? reasonController.text.trim()
            : (existing?.lastQuantityChangeReason ?? ''),
        estimatedSalePriceRial: estimatedSalePrice,
        propertyKind: kind == 'other' ? propertyKind : '',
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
      showParadiseSnackBar(
        context,
        'حذف دارایی نیازمند ذکر دلیل است.',
        isError: true,
      );
      return;
    }
    await widget.store.deleteAsset(asset, reason);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'دارایی‌ها',
        actions: [
          if (_refreshingPrices)
            const Padding(
              padding: EdgeInsetsDirectional.all(ParadiseSpacing.md),
              child: SizedBox(
                width: ParadiseIconSizes.md,
                height: ParadiseIconSizes.md,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            ParadiseIconButton(
              icon: Icons.refresh_outlined,
              tooltip: 'به‌روزرسانی قیمت‌های زنده',
              onPressed: _refreshPrices,
            ),
        ],
      ),
      body: _loading
          ? ListView(
              controller: _scroll,
              padding: const EdgeInsetsDirectional.all(
                ParadiseSpacing.pagePadding,
              ),
              children: const [
                ParadiseSkeletonHero(),
                SizedBox(height: ParadiseSpacing.cardGap),
                ParadiseSkeletonList(),
              ],
            )
          : _buildList(palette),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editAsset(),
        tooltip: 'دارایی جدید',
        child: const Icon(Icons.add),
      ),
    );
  }

  /// Two-section layout (R-247): bank accounts FIRST, with their
  /// own per-bank gradient cards and ALL transactions below them
  /// (newest first, new ones marked "جدید"); then the personal
  /// assets section. A lazy list — the header (bank cards), then
  /// the transaction rows, then the footer (rate card, hero,
  /// history, personal assets) — so a long history never builds
  /// all its rows at once.
  Widget _buildList(ParadisePalette palette) {
    final accountsById = {for (final a in _bankAccounts) a.id: a};
    final header = <Widget>[
      const ParadiseSectionHeader(title: 'حساب‌های بانکی'),
      const SizedBox(height: ParadiseSpacing.sm),
      if (_bankAccounts.isEmpty)
        ParadiseEmptyState(
          icon: Icons.account_balance,
          title: 'حساب بانکی ثبت نشده است',
          message:
              'حساب‌ها فقط از راه پیامک بانکی شناسایی می‌شوند و فقط پس از تایید شما اضافه می‌شوند.',
          actionLabel: 'رفتن به حساب‌های بانکی',
          onAction: () {
            Navigator.of(context).push(
              paradisePageRoute(
                (_) => BankAccountsPage(phase5Store: widget.store),
              ),
            );
          },
        )
      else
        for (var i = 0; i < _bankAccounts.length; i++)
          ParadiseStaggeredEntrance(
            index: i > 8 ? 8 : i,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                bottom: ParadiseSpacing.sm,
              ),
              child: ParadiseBankCard(
                account: _bankAccounts[i],
                locale: 'fa',
                onTap: () => _openHistory(_bankAccounts[i]),
                onRefresh: _loadBankData,
              ),
            ),
          ),
      const SizedBox(height: ParadiseSpacing.md),
      const ParadiseSectionHeader(title: 'تراکنش‌ها'),
      const SizedBox(height: ParadiseSpacing.sm),
    ];
    // One empty-state item when there is no transaction yet, so
    // the section never reads as a missing list.
    final rowCount = _transactions.isEmpty ? 1 : _transactions.length;
    final footer = <Widget>[
      const SizedBox(height: ParadiseSpacing.lg),
      const ParadiseSectionHeader(title: 'دارایی‌های دیگر'),
      const SizedBox(height: ParadiseSpacing.sm),
      // The one primary number of this section: the total
      // personal-asset value, live-priced when possible.
      ParadiseStaggeredEntrance(
        index: 0,
        child: ParadiseHeroCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'مجموع دارایی‌های شخصی',
                style: ParadiseTypography.body(palette).copyWith(
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseCountUpMoney(
                amountRial: _totalRial,
                withUnit: true,
                style: ParadiseTypography.moneyLarge(
                  palette,
                ).copyWith(color: Colors.white),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              Text(
                _prices != null
                    ? 'قیمت‌های زنده: $tgjuSourceLabel — ${formatDateTimeMillis(_prices!.fetchedAtMillis, 'fa')}'
                    : 'قیمت زنده در دسترس نیست؛ ارزش‌ها با قیمت خرید محاسبه شده‌اند.',
                style: ParadiseTypography.caption(
                  palette,
                ).copyWith(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: ParadiseSpacing.cardGap),
      // Daily-rate card (R-212c): the same ParadiseRateCard
      // as on the dashboard — live prices plus history
      // already load on this page.
      const ParadiseSectionHeader(title: 'نرخ روز'),
      const SizedBox(height: ParadiseSpacing.sm),
      ParadiseStaggeredEntrance(
        index: 1,
        child: ParadiseRateCard(
          prices: _prices,
          history: _priceHistory,
        ),
      ),
      const SizedBox(height: ParadiseSpacing.cardGap),
      if (_priceHistory.length > 1) ...[
        const ParadiseSectionHeader(title: 'سابقه قیمت‌ها'),
        const SizedBox(height: ParadiseSpacing.sm),
        for (var i = 0; i < _priceHistory.take(5).length; i++)
          ParadiseStaggeredEntrance(
            index: i,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                bottom: ParadiseSpacing.sm,
              ),
              child: ParadiseCard(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      phase5Date(
                        _priceHistory[i].fetchedAtMillis,
                      ),
                    ),
                    Text(
                      [
                        if (_priceHistory[i].priceRialFor(
                              'price_dollar_rl',
                            ) !=
                            null)
                          'دلار ${formatToman(_priceHistory[i].priceRialFor('price_dollar_rl')!)}',
                        if (_priceHistory[i].priceRialFor(
                              'geram18',
                            ) !=
                            null)
                          'طلا ${formatToman(_priceHistory[i].priceRialFor('geram18')!)}',
                      ].join(' • '),
                      style: ParadiseTypography.caption(palette),
                    ),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: ParadiseSpacing.cardGap),
      ],
      const ParadiseSectionHeader(title: 'دارایی‌های شخصی'),
      const SizedBox(height: ParadiseSpacing.sm),
      if (_assets.isEmpty)
        ParadiseEmptyState(
          icon: Icons.account_balance_wallet_outlined,
          title: 'هنوز دارایی ثبت نشده است',
          message:
              'طلا، سکه، دلار، نقد و سایر دارایی‌ها را اینجا ثبت کنید.',
          actionLabel: 'دارایی جدید',
          onAction: () => _editAsset(),
        )
      else
        for (var i = 0; i < _assets.length; i++)
          ParadiseStaggeredEntrance(
            index: i > 8 ? 8 : i,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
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
                            _assets[i].name,
                            style: ParadiseTypography.cardTitle(
                              palette,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            '${_kindLabels[_assets[i].kind] ?? _assets[i].kind}${_assets[i].kind == 'other' && _assets[i].propertyKind.isNotEmpty ? ' • ${_propertyKindLabels[_assets[i].propertyKind] ?? _assets[i].propertyKind}' : ''} • ${toFaDigits('${_assets[i].amount}')} ${_assets[i].unit}',
                            style: ParadiseTypography.caption(
                              palette,
                            ),
                          ),
                          if (_assets[i].description.isNotEmpty)
                            Text(
                              _assets[i].description,
                              style: ParadiseTypography.caption(
                                palette,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          if (_assets[i].rateKey.isNotEmpty &&
                              _prices?.priceRialFor(
                                    _assets[i].rateKey,
                                  ) !=
                                  null)
                            Text(
                              'قیمت زندهٔ هر واحد: ${formatTomanWithUnit(_prices!.priceRialFor(_assets[i].rateKey)!)} ($tgjuSourceLabel)',
                              style: ParadiseTypography.caption(
                                palette,
                              ),
                            ),
                          const SizedBox(
                            height: ParadiseSpacing.hairline,
                          ),
                          // The value sits under the name,
                          // not beside it: side by side,
                          // the 20 px amount plus the edit
                          // and delete buttons left the
                          // name ~30 px, so it wrapped
                          // letter by letter ("ط / لا / ی
                          // …") on a 360 px phone
                          // (screenshot-pass finding
                          // F-015). Stacked, the name gets
                          // the full column and the value
                          // keeps its full size.
                          ParadiseBalanceText(
                            amountRial: _assets[i].currentValueRial(
                                  _prices?.priceRialFor(
                                    _assets[i].rateKey,
                                  ),
                                ) ??
                                _assets[i].purchaseValueRial() ??
                                0,
                          ),
                        ],
                      ),
                    ),
                    ParadiseIconButton(
                      icon: Icons.edit_outlined,
                      tooltip: 'ویرایش',
                      onPressed: () => _editAsset(_assets[i]),
                    ),
                    ParadiseIconButton(
                      icon: Icons.delete_outline,
                      tooltip: 'حذف',
                      onPressed: () => _deleteAsset(_assets[i]),
                    ),
                  ],
                ),
              ),
            ),
          ),
    ];
    return ListView.builder(
      controller: _scroll,
      // Bottom padding clears the floating action button
      // (R-209): the last asset must not slide under it.
      padding: const EdgeInsetsDirectional.fromSTEB(
        ParadiseSpacing.pagePadding,
        ParadiseSpacing.pagePadding,
        ParadiseSpacing.pagePadding,
        ParadiseSpacing.pagePadding + ParadiseSpacing.fabClearance,
      ),
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: header.length + rowCount + footer.length,
      itemBuilder: (context, index) {
        if (index < header.length) {
          return header[index];
        }
        final rowIndex = index - header.length;
        if (rowIndex < rowCount) {
          if (_transactions.isEmpty) {
            return Padding(
              padding: EdgeInsets.symmetric(vertical: ParadiseSpacing.lg),
              child: const ParadiseEmptyState(
                icon: Icons.receipt_long,
                title: 'هنوز تراکنشی ثبت نشده است',
              ),
            );
          }
          final doc = _transactions[rowIndex];
          final account = accountsById[doc.accountId];
          // Every transaction shows WHICH bank it belongs to
          // (R-247): the bank name in the row's label line and
          // the bank's own gradient on the leading circle.
          // Direction is green/red with an explicit +/- sign
          // (ParadiseMoneyText, fixed); the reason sheet opens
          // on tap, exactly like BankAccountsPage.
          return ParadiseStaggeredEntrance(
            // Capped so a long list never waits seconds for a
            // row scrolled into view to appear.
            index: rowIndex % 8,
            child: ParadiseTransactionRow(
              doc: doc,
              accountLabel: _accountLabel(account),
              locale: 'fa',
              bankGradient: account == null
                  ? null
                  : bankCardGradient(account.bankName),
              isNew: _pendingReasonIds.contains(doc.id),
              onTap: () => _openReasonSheet(doc),
            ),
          );
        }
        return footer[index - header.length - rowCount];
      },
    );
  }
}
