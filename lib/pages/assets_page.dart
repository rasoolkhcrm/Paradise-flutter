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
// Two separate sections (R-252, supersedes the stacked R-247
// layout): a premium segmented tab switcher at the top —
// "حساب‌های بانکی" / "دارایی‌های شخصی" — shows one section at
// a time. The bank tab has the real per-bank gradient cards with
// ALL transactions below them (newest first, new ones marked
// "جدید", every row naming its bank); the personal tab has the
// personal assets. The sections are never stacked in one scroll.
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
import 'package:paradise/ui/paradise_ui.dart';

const Map<String, String> _kindLabels = {
  'gold': 'طلا',
  'coin': 'سکه',
  'dollar': 'دلار',
  'cash': 'نقد',
  'other': 'سایر',
};

/// Per-kind leading tile for a personal-asset row (Trigen visual
/// structure): icon and semantic tone together, so the kind reads
/// by colour and shape before the label.
const Map<String, (IconData, ParadiseTileTone)> _kindIcons = {
  'gold': (Icons.workspace_premium_outlined, ParadiseTileTone.gold),
  'coin': (Icons.toll_outlined, ParadiseTileTone.gold),
  'dollar': (Icons.attach_money_outlined, ParadiseTileTone.success),
  'cash': (Icons.payments_outlined, ParadiseTileTone.primary),
  'other': (Icons.inventory_2_outlined, ParadiseTileTone.neutral),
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
  const AssetsPage({
    super.key,
    required this.store,
    this.scrollToTopSignal,
    this.initialTab = 0,
  });

  final Phase5Store store;

  /// Section shown first (R-332: the dashboard rate card's
  /// «جزئیات» link lands on the personal tab): 0 = bank
  /// accounts, 1 = personal assets. Changing it after mount
  /// switches the visible section.
  final int initialTab;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  @override
  State<AssetsPage> createState() => _AssetsPageState();
}

class _AssetsPageState extends State<AssetsPage> {
  /// Which section is showing (R-252): 0 = bank accounts,
  /// 1 = personal assets. One section at a time — never stacked.
  late int _tabIndex = widget.initialTab;

  /// Bank card carousel (R-253): the index of the card showing,
  /// and the pager controller. M-5/P-1 (screenshot review V2):
  /// viewportFraction is 1.0 — one full card, no peek of the next
  /// (the 0.92 peek cut the next card's white text mid-glyph on
  /// Windows and read as a stray smudge on phones; the dots +
  /// counter remain the swipe affordance). In RTL the first card
  /// sits on the right and swiping moves right-to-left (R-212b).
  int _bankPageIndex = 0;
  late final PageController _bankPageController = PageController(
    viewportFraction: 1.0,
  );

  /// One scroll controller per tab: switching tabs keeps each
  /// section's scroll position, and the home shell's tap-to-top
  /// scrolls the section that is showing.
  final _bankScroll = ScrollController();
  final _personalScroll = ScrollController();
  List<PersonalAsset> _assets = [];
  TgjuPrices? _prices;

  /// Append-only price history (old R-005), newest first.
  List<TgjuPrices> _priceHistory = [];
  bool _loading = true;
  bool _refreshingPrices = false;

  /// Retrying rate fetch (R-271): owned by this page, cancelled
  /// in dispose so no backoff timer can outlive the page.
  final _ratesRefresher = TgjuPriceRefresher();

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
  void didUpdateWidget(AssetsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != oldWidget.initialTab) {
      _tabIndex = widget.initialTab;
    }
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    _ratesRefresher.cancel();
    _bankScroll.dispose();
    _personalScroll.dispose();
    _bankPageController.dispose();
    super.dispose();
  }

  /// Scrolls the showing section to the top (R-212f).
  void _scrollToTop() {
    final controller = _tabIndex == 0 ? _bankScroll : _personalScroll;
    if (!controller.hasClients) return;
    controller.animateTo(
      0,
      duration: ParadiseMotion.fast,
      curve: ParadiseMotion.easeOut,
    );
  }

  /// Switches sections (R-252): the content swaps with a fade
  /// and a small rise; with animations disabled it swaps at once.
  void _selectTab(int index) {
    if (index == _tabIndex) return;
    setState(() => _tabIndex = index);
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
      // R-256: record the install moment once and prune historical
      // pending reasons BEFORE reading them, like the Dashboard
      // does. The "جدید" marks come from the resolved pending set
      // (R-283), and they used to mark all 81 historical entries
      // as new on every load.
      try {
        await _ledger.recordInstallMomentIfAbsent();
        await _ledger.pruneHistoricalPendingReasons();
      } catch (_) {
        // The marks below are then the unpruned set, as before.
      }
      final accounts = await _ledger.loadAccounts();
      final docs = await _ledger.loadDocuments();
      final txs = docs.where((d) => d.kind == 'transaction').toList();
      txs.sort((a, b) {
        final aTime = a.smsDateMillis ?? a.createdAtMillis;
        final bTime = b.smsDateMillis ?? b.createdAtMillis;
        return bTime.compareTo(aTime);
      });
      // R-283 (V3 audit): the "جدید" marks come from the RESOLVED
      // pending set (pendingReasonDocuments), the same source the
      // notification count uses — never from the raw pending id
      // list. The raw list can hold ids that no longer resolve to
      // a document (a deleted transaction) or to a non-SMS
      // document; those must never mark a row new, or the marks
      // would disagree with the notification number.
      final pending = await _ledger.pendingReasonDocuments();
      if (!mounted) return;
      setState(() {
        _bankAccounts = accounts;
        _transactions = txs;
        _pendingReasonIds = pending.map((d) => d.id).toSet();
        // A reload that drops accounts (or an empty list) must
        // never leave the carousel pointing past the last card.
        if (_bankPageIndex >= _bankAccounts.length) {
          _bankPageIndex = 0;
        }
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
    final prices = await _ratesRefresher.fetch();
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
      // The tab switcher is pinned at the top of the body (R-252):
      // it never scrolls away, and only the selected section's
      // content scrolls below it.
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              ParadiseSpacing.pagePadding,
              ParadiseSpacing.md,
              ParadiseSpacing.pagePadding,
              ParadiseSpacing.sm,
            ),
            child: ParadiseSegmentedTabs(
              tabs: const [
                ParadiseSegmentedTab(
                  label: 'حساب‌های بانکی',
                  icon: Icons.account_balance,
                ),
                ParadiseSegmentedTab(
                  label: 'دارایی‌های شخصی',
                  icon: Icons.account_balance_wallet_outlined,
                ),
              ],
              selectedIndex: _tabIndex,
              onChanged: _selectTab,
            ),
          ),
          Expanded(
            child: _loading
                ? ListView(
                    padding: ParadiseSafeZone.pageInsets(context),
                    children: const [
                      ParadiseSkeletonHero(),
                      SizedBox(height: ParadiseSpacing.cardGap),
                      ParadiseSkeletonList(),
                    ],
                  )
                : AnimatedSwitcher(
                    duration: paradiseAnimationsEnabled(context)
                        ? ParadiseMotion.standard
                        : Duration.zero,
                    switchInCurve: ParadiseMotion.easeOut,
                    transitionBuilder: (child, animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, 0.05),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      );
                    },
                    child: _tabIndex == 0
                        ? _buildBankTab(palette)
                        : _buildPersonalTab(palette),
                  ),
          ),
        ],
      ),
      // The add button belongs to the personal tab only: the bank
      // tab adds accounts through the discovery flow, never here.
      floatingActionButton: _tabIndex == 1
          ? FloatingActionButton(
              onPressed: () => _editAsset(),
              tooltip: 'دارایی جدید',
              child: const Icon(Icons.add),
            )
          : null,
    );
  }

  /// Bank accounts tab (R-252, R-253): the accounts are a
  /// horizontal swipeable carousel (PageView) — one full card at
  /// a time, no neighbour peek (M-5/P-1) — never a vertical stack.
  /// The transactions below belong to the card that is showing:
  /// swiping to another card switches the list to that account's
  /// transactions (newest first, new ones marked "جدید").
  Widget _buildBankTab(ParadisePalette palette) {
    if (_bankAccounts.isEmpty) {
      return ListView(
        controller: _bankScroll,
        padding: ParadiseSafeZone.pageInsets(context),
        children: [
          const SizedBox(height: ParadiseSpacing.sm),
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
          ),
        ],
      );
    }
    final index = _bankPageIndex.clamp(0, _bankAccounts.length - 1);
    final account = _bankAccounts[index];
    final accountTransactions =
        _transactions.where((d) => d.accountId == account.id).toList();
    return Column(
      children: [
        const SizedBox(height: ParadiseSpacing.sm),
        // The carousel: fixed height (the card content measures
        // ~210 dp; the slack keeps the gradient from clipping
        // when the holder name wraps). M-5: on a wide screen the
        // pager is capped at 560 dp and centred — like the Bank
        // Accounts page — so the card never stretches across the
        // whole window.
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SizedBox(
              height: 240,
              child: PageView.builder(
                controller: _bankPageController,
                itemCount: _bankAccounts.length,
                onPageChanged: (i) => setState(() => _bankPageIndex = i),
                itemBuilder: (context, i) {
                  final cardAccount = _bankAccounts[i];
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ParadiseSpacing.xs,
                    ),
                    child: ParadiseBankCard(
                      account: cardAccount,
                      locale: 'fa',
                      onTap: () => _openHistory(cardAccount),
                      onRefresh: _loadBankData,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        if (_bankAccounts.length > 1) _bankIndicator(),
        const SizedBox(height: ParadiseSpacing.md),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: ParadiseSpacing.pagePadding,
          ),
          child: ParadiseSectionHeader(
            title: 'تراکنش‌ها',
            subtitle: _accountLabel(account),
          ),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        Expanded(
          child: accountTransactions.isEmpty
              ? ListView(
                  controller: _bankScroll,
                  padding: ParadiseSafeZone.pageInsets(context),
                  children: const [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: ParadiseSpacing.lg,
                      ),
                      child: ParadiseEmptyState(
                        icon: Icons.receipt_long,
                        title: 'هنوز تراکنشی ثبت نشده است',
                      ),
                    ),
                  ],
                )
              : Padding(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: ParadiseSpacing.pagePadding,
                  ),
                  // R-329: ONE cream grouped surface — the rows
                  // scroll INSIDE the rounded container, separated
                  // by hairlines, never one card per row.
                  child: Container(
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(ParadiseRadii.card),
                      ),
                      border: Border.fromBorderSide(
                        BorderSide(color: palette.border),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListView.separated(
                      key: const ValueKey('assets-bank-transactions'),
                      controller: _bankScroll,
                      padding: EdgeInsets.only(
                        bottom: ParadiseSafeZone.pageInsets(context).bottom,
                      ),
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: accountTransactions.length,
                      separatorBuilder: (_, __) => Divider(
                        height: 1,
                        thickness: ParadiseBorders.hairline,
                        color: palette.border,
                      ),
                      itemBuilder: (context, rowIndex) {
                        final doc = accountTransactions[rowIndex];
                        // Every transaction shows WHICH bank it belongs
                        // to (R-247): the bank name in the row's label
                        // line and the bank's own gradient on the
                        // leading circle. Direction is green/red with
                        // an explicit +/- sign (ParadiseMoneyText,
                        // fixed); the reason sheet opens on tap,
                        // exactly like BankAccountsPage.
                        return ParadiseTransactionRow(
                          doc: doc,
                          accountLabel: _accountLabel(account),
                          locale: 'fa',
                          bankGradient: bankCardGradient(account.bankName),
                          isNew: _pendingReasonIds.contains(doc.id),
                          framed: false,
                          onTap: () => _openReasonSheet(doc),
                        );
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  /// Carousel indicator (R-253, R-272): the shared
  /// [ParadisePagerIndicator] — counter first in reading order
  /// beside the dots, fixed slots so the row never shifts. Tapping
  /// the counter opens the full account list (BankAccountsPage).
  Widget _bankIndicator() {
    final total = _bankAccounts.length;
    final pageLabel =
        '${toFaDigits('${_bankPageIndex + 1}')} از ${toFaDigits('$total')}';
    return ParadisePagerIndicator(
      total: total,
      currentIndex: _bankPageIndex,
      counterLabel: pageLabel,
      dotKeyPrefix: 'assets-carousel-dot',
      onDotTap: (index) => _bankPageController.animateToPage(
        index,
        duration: ParadiseMotion.standard,
        curve: ParadiseMotion.easeInOut,
      ),
      onCounterTap: () {
        Navigator.of(context).push(
          paradisePageRoute(
            (_) => BankAccountsPage(phase5Store: widget.store),
          ),
        );
      },
    );
  }

  /// Personal assets tab (R-252): the total personal-asset value,
  /// the daily-rate card, the price history and the asset list.
  /// Nothing is invented: with no registered asset the empty
  /// state shows.
  Widget _buildPersonalTab(ParadisePalette palette) {
    return ListView(
      key: const ValueKey('assets-personal-tab'),
      controller: _personalScroll,
      // Bottom padding clears the floating action button
      // (R-209): the last asset must not slide under it.
      padding: ParadiseSafeZone.pageInsets(context, underFab: true),
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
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
        const SizedBox(height: ParadiseSpacing.section),
        // Allocation donut (R-329): the personal portfolio at a
        // glance — the donut with the total in its heart and the
        // per-kind legend beside it, like the reference. Values are
        // live-priced when possible, else purchase price.
        if (_assets.isNotEmpty) ...[
          ParadiseStaggeredEntrance(
            index: 1,
            child: ParadiseCard(
              child: _allocationCard(palette),
            ),
          ),
          const SizedBox(height: ParadiseSpacing.section),
        ],
        // Daily-rate card (R-212c): the same ParadiseRateCard
        // as on the dashboard — live prices plus history
        // already load on this page.
        const ParadiseSectionHeader(title: 'نرخ روز'),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseStaggeredEntrance(
          index: 2,
          child: ParadiseRateCard(
            prices: _prices,
            history: _priceHistory,
          ),
        ),
        const SizedBox(height: ParadiseSpacing.section),
        if (_priceHistory.length > 1) ...[
          const ParadiseSectionHeader(title: 'سابقه قیمت‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
          // R-329: the history rows sit in ONE grouped surface with
          // hairline dividers — price rows are repetitive list
          // rows, not cards.
          ParadiseListGroup(
            children: [
              for (final entry in _priceHistory.take(5))
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    ParadiseSpacing.md,
                    ParadiseSpacing.sm,
                    ParadiseSpacing.md,
                    ParadiseSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          phase5Date(entry.fetchedAtMillis),
                          style: ParadiseTypography.label(palette).copyWith(
                            fontWeight: FontWeight.w700,
                            color: palette.textHeading,
                          ),
                        ),
                      ),
                      Text(
                        [
                          if (entry.priceRialFor('price_dollar_rl') != null)
                            'دلار ${formatToman(entry.priceRialFor('price_dollar_rl')!)}',
                          if (entry.priceRialFor('geram18') != null)
                            'طلا ${formatToman(entry.priceRialFor('geram18')!)}',
                        ].join(' • '),
                        style: ParadiseTypography.caption(palette),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.section),
        ],
        if (_assets.isEmpty)
          ParadiseEmptyState(
            icon: Icons.account_balance_wallet_outlined,
            title: 'هنوز دارایی ثبت نشده است',
            message: 'طلا، سکه، دلار، نقد و سایر دارایی‌ها را اینجا ثبت کنید.',
            actionLabel: 'دارایی جدید',
            onAction: () => _editAsset(),
          )
        else ...[
          const ParadiseSectionHeader(title: 'دارایی‌های من'),
          const SizedBox(height: ParadiseSpacing.sm),
          // R-329: the asset rows sit in ONE grouped surface with
          // hairline dividers — the same list pattern as every
          // other repetitive list.
          ParadiseListGroup(
            children: [
              for (var i = 0; i < _assets.length; i++) _assetRow(_assets[i]),
            ],
          ),
        ],
      ],
    );
  }

  /// The allocation donut card content (R-329): the donut with the
  /// live-priced total in its heart and the per-kind legend
  /// beside it. Segments only for kinds with a positive value.
  Widget _allocationCard(ParadisePalette palette) {
    final kindTotals = <String, int>{};
    for (final asset in _assets) {
      final value =
          asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
              asset.purchaseValueRial() ??
              0;
      if (value <= 0) continue;
      kindTotals[asset.kind] = (kindTotals[asset.kind] ?? 0) + value;
    }
    final segmentColor = {
      'gold': ParadiseColors.gold500,
      'coin': ParadiseColors.gold400,
      'dollar': ParadiseColors.pine500,
      'cash': ParadiseColors.pine600,
      'other': palette.textTertiary,
    };
    final segments = kindTotals.entries
        .map(
          (e) => ParadiseDonutSegment(
            label: _kindLabels[e.key] ?? e.key,
            valueRial: e.value,
            color: segmentColor[e.key] ?? palette.textTertiary,
          ),
        )
        .toList();
    return Row(
      children: [
        SizedBox(
          width: 136,
          height: 136,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ParadiseDonut(
                segments: segments,
                size: 136,
                thickness: 16,
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      formatToman(_totalRial),
                      style: ParadiseTypography.moneyLarge(
                        palette,
                      ).copyWith(fontSize: 18),
                      maxLines: 1,
                    ),
                  ),
                  Text(
                    'تومان',
                    style: ParadiseTypography.caption(palette),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: ParadiseSpacing.md),
        Expanded(
          child: Column(
            children: [
              for (final segment in segments)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: ParadiseSpacing.xs,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: segment.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: ParadiseSpacing.sm),
                      Expanded(
                        child: Text(
                          segment.label,
                          style: ParadiseTypography.label(palette).copyWith(
                            fontWeight: FontWeight.w700,
                            color: palette.textHeading,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        formatToman(segment.valueRial),
                        style: ParadiseTypography.label(palette).copyWith(
                          fontWeight: FontWeight.w800,
                        ),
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

  /// One asset row for the grouped list (R-329): the kind tile,
  /// name and details, the value, and the edit/delete actions —
  /// exactly the old content, one hairline-bounded row.
  Widget _assetRow(PersonalAsset asset) {
    final palette = context.paradisePalette;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        ParadiseSpacing.md,
        ParadiseSpacing.sm,
        ParadiseSpacing.xs,
        ParadiseSpacing.sm,
      ),
      child: Row(
        children: [
          ParadiseIconTile(
            icon: _kindIcons[asset.kind]?.$1 ?? Icons.inventory_2_outlined,
            tone: _kindIcons[asset.kind]?.$2 ?? ParadiseTileTone.neutral,
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  asset.name,
                  style: ParadiseTypography.cardTitle(palette),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${_kindLabels[asset.kind] ?? asset.kind}${asset.kind == 'other' && asset.propertyKind.isNotEmpty ? ' • ${_propertyKindLabels[asset.propertyKind] ?? asset.propertyKind}' : ''} • ${toFaDigits('${asset.amount}')} ${asset.unit}',
                  style: ParadiseTypography.caption(palette),
                ),
                if (asset.description.isNotEmpty)
                  Text(
                    asset.description,
                    style: ParadiseTypography.caption(palette),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (asset.rateKey.isNotEmpty &&
                    _prices?.priceRialFor(asset.rateKey) != null)
                  Text(
                    'قیمت زندهٔ هر واحد: ${formatTomanWithUnit(_prices!.priceRialFor(asset.rateKey)!)} ($tgjuSourceLabel)',
                    style: ParadiseTypography.caption(palette),
                  ),
                const SizedBox(height: ParadiseSpacing.hairline),
                // The value sits under the name, not beside it
                // (F-015: side by side wrapped the name letter by
                // letter on a 360 px phone).
                ParadiseBalanceText(
                  amountRial: asset.currentValueRial(
                          _prices?.priceRialFor(asset.rateKey)) ??
                      asset.purchaseValueRial() ??
                      0,
                ),
              ],
            ),
          ),
          ParadiseIconButton(
            icon: Icons.edit_outlined,
            tooltip: 'ویرایش',
            onPressed: () => _editAsset(asset),
          ),
          ParadiseIconButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف',
            onPressed: () => _deleteAsset(asset),
          ),
        ],
      ),
    );
  }
}
