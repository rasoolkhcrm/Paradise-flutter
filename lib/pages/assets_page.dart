// Assets page (R-015, R-016; old R-004, R-035, R-065..R-067,
// R-036, R-119, R-064, R-066, R-182, R-238; R-332 stage 4).
//
// R-332 stage 4 redesign, matching the approved prototype
// (03-assets.png) exactly: «دارایی‌ها» title with the
// «به‌روزرسانی لحظه‌ای» live pill — NO manual SMS-scan or
// refresh button anywhere on the page — then the segmented
// switcher «حساب‌های بانکی» / «دارایی‌های شخصی» (R-252: one
// section at a time, never stacked).
//
// Bank tab: «کارت‌های بانکی», the swipeable bank-card deck (each
// card its own bank colour, Persian name only, complete number,
// live balance, «مشخصات کارت» pill, a peek of the next card at
// the edge, dots under the deck), then the MERGED recent
// transactions of ALL accounts (R-336, newest 30, day-grouped
// امروز، دیروز، Jalali dates — each row carrying its own bank
// colours and label, one-tap reason recording) and the monthly
// in/out summary bar across all accounts. Tapping a card opens
// that account's FULL history, which loads gradually while
// scrolling (AccountHistoryPage).
//
// Account discovery without a button (R-246): opening this page
// sweeps the inbox through the same confirm-first path the Bank
// Accounts page and the background engine use
// (applyOrDiscover). A message for an unknown account becomes a
// discovered candidate, surfaced inline here with confirm/skip;
// nothing is created until the owner confirms, and a skipped
// candidate stays remembered and is never re-offered here.
//
// Personal tab: the total personal-asset value, the allocation
// donut, the SAME daily-rate card as Home (ParadiseRateCard
// under a «نرخ روز» header), the price history and the asset
// list — gold, coins, dollars, cash and other, live TGJU prices
// with the purchase-price fallback offline (old R-036, R-073).
library;

import 'dart:async';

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
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sms/sms_sweep.dart';
import 'package:paradise/ui/paradise_ui.dart';

const Map<String, String> _kindLabels = {
  'gold': 'طلا',
  'coin': 'سکه',
  'dollar': 'دلار',
  'cash': 'نقد',
  'other': 'سایر',
};

/// How many merged transactions the Assets bank tab shows under
/// the deck (R-336, the owner's «مثلاً ۳۰ تای اخیر»): the newest
/// 30 across ALL accounts; one card tap opens that account's
/// full, lazily loaded history.
const int _recentTransactionLimit = 30;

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

/// Fixed unit per asset kind (R-368): the form never asks the
/// owner what the unit is — gold is grams, a coin is a count,
/// dollars are dollars, cash is Toman. Only 'other' keeps a
/// free-text unit, because nothing else can name it.
const Map<String, String> _fixedUnits = {
  'gold': 'گرم',
  'coin': 'عدد',
  'dollar': 'دلار',
  'cash': 'تومان',
};

/// Quantity without a trailing '.0' (26 dollars, not 26.0),
/// Persian digits with the ٬ thousand separator (audit A-10:
/// the separator the comment always promised), ٫ for the
/// fraction. parseQuantityInput accepts this exact form back,
/// so an untouched edit field re-saves the same quantity.
String _formatQuantity(double amount) {
  if (!amount.isFinite) return toFaDigits('$amount');
  if (amount == amount.truncateToDouble()) {
    return formatWholeNumberFa(amount.toInt());
  }
  final parts = amount.toString().split('.');
  final whole = formatWholeNumberFa(int.parse(parts[0]));
  return '$whole٫${toFaDigits(parts[1])}';
}

/// Share percent in Persian digits, one decimal. A share is a
/// ratio, not money, so it rounds to the nearest tenth and the
/// legend sums to ~100 instead of visibly falling short.
String _formatSharePercent(double share) {
  final truncated = (share * 1000).round() / 10;
  final text = truncated == truncated.truncateToDouble()
      ? '${truncated.toInt()}'
      : truncated.toStringAsFixed(1);
  return '${toFaDigits(text).replaceAll('.', '٫')}٪';
}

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
    this.smsService,
    this.now,
  });

  final Phase5Store store;

  /// Injectable so tests can force the Android SMS behaviour
  /// (SmsService.forAndroidOverride) with a canned inbox, the
  /// same hook BankAccountsPage exposes. Production uses the
  /// real service; on Windows it reports no SMS support and the
  /// discovery sweep simply does not run.
  final SmsService? smsService;

  /// Clock for the day grouping and the monthly summary.
  /// Injectable so tests and goldens can pin "today" (the same
  /// pattern as the dashboard and obligations pages).
  final DateTime Function()? now;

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

  /// Bank card deck (R-253, R-332 stage 4): the index of the
  /// shown card, and the pager controller. The approved
  /// prototype deck shows a peek of the next card at the edge —
  /// viewportFraction 0.93 with the card inset inside its page,
  /// so the neighbour reads as a clean colour edge (its text is
  /// never sliced mid-glyph: the peek is narrower than the
  /// card's own padding). This supersedes the M-5/P-1 no-peek
  /// call for THIS page, on the owner's approved design. In RTL
  /// the first card sits on the right and swiping moves
  /// right-to-left (R-212b, settled).
  ///
  /// R-336 smoothness: the index lives in a ValueNotifier, not a
  /// setState field — a swipe rebuilds ONLY the deck's selected
  /// card and the dots. The merged transaction list and the
  /// summary below are index-independent, so nothing else in the
  /// tab rebuilds while the pager settles (the whole-list rebuild
  /// on every page change was the jank the owner reported).
  final ValueNotifier<int> _bankPage = ValueNotifier<int>(0);
  late final PageController _bankPageController = PageController(
    viewportFraction: 0.93,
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
  String? _loadError;
  bool _refreshingPrices = false;

  /// Retrying rate fetch (R-271): owned by this page, cancelled
  /// in dispose so no backoff timer can outlive the page.
  final _ratesRefresher = TgjuPriceRefresher();

  /// Bank section (R-246/R-247): the ledger is read directly
  /// (same JsonStore backend as BankAccountsPage), so this page
  /// shows the real accounts and the real unified transaction
  /// list — not a navigation row that hides them.
  final LedgerStore _ledger = LedgerStore(backend: JsonStore());
  late final SmsService _sms = widget.smsService ?? SmsService();
  final AccountDiscoveryStore _discovery = AccountDiscoveryStore();
  List<BankAccount> _bankAccounts = [];

  /// Discovered accounts still waiting for the owner's decision
  /// (R-246), surfaced inline on the bank tab with confirm/skip.
  /// Skipped candidates are never listed here — no nagging; they
  /// stay on the discovery review page.
  List<DiscoveredAccount> _candidates = [];
  bool _discoveryWorking = false;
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
    _bankPage.dispose();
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
    final assets = await widget.store.loadAssets();
    final history = await loadPriceHistory();
    if (!mounted) return;
    setState(() {
      _assets = assets;
      _priceHistory = history;
      _loading = false;
    });
    await _loadBankData();
    // R-332 stage 4: no scan button — discovery runs on its own
    // when the page opens (and on SMS arrival / in the
    // background engine, as before).
    await _discoverOnOpen();
    await _refreshPrices();
  }

  /// Automatic confirm-first discovery on page open (R-246,
  /// R-332): sweeps the inbox through the shared
  /// [applyOrDiscover] path — the exact sweep the Bank Accounts
  /// page runs on open, checkpoint and all — so a bank account
  /// the app has never seen is detected from the message body
  /// alone and surfaced below for the owner's confirmation,
  /// with no button pressed. Nothing is created here: an
  /// unknown account only becomes a candidate. Runs only on
  /// Android with the SMS permission already granted (the
  /// permission gate owns asking; this page never requests).
  /// Best-effort throughout: any failure leaves the page as it
  /// was and the next open (or the background engine) retries.
  Future<void> _discoverOnOpen() async {
    try {
      // Candidates the background engine already found surface
      // even when this device cannot sweep (Windows).
      await _loadCandidates();
      if (!_sms.supportsSms) return;
      final granted = await _sms.isPermissionGranted;
      if (!granted) return;
      // The native channel can hang (R-028): the same 8-second
      // bound the Bank Accounts page puts on its re-scan.
      await _sweepInbox().timeout(const Duration(seconds: 8));
      await _loadBankData();
      await _loadCandidates();
    } catch (_) {
      // Discovery is best-effort; the page still shows the real
      // accounts and any candidates already stored.
    }
  }

  /// One checkpoint-driven inbox sweep (R-123), oldest first,
  /// every message through the confirm-first apply path.
  /// Checkpoint-after-apply (audit F-03): the batch applies
  /// inside the sweep; a message that cannot be applied does
  /// not abort the rest, but it holds the checkpoint so the
  /// next sweep re-delivers it instead of skipping it forever.
  Future<void> _sweepInbox() async {
    final sweep = SmsSweep(
      readPage: ({required int limit, int? beforeDateMillis}) =>
          _sms.readInbox(limit: limit, beforeDateMillis: beforeDateMillis),
      store: SharedPreferencesSmsCheckpointStore(),
    );
    try {
      await sweep.run(
        apply: (inbox) async {
          inbox.sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
          var failures = 0;
          for (final message in inbox) {
            try {
              await applyOrDiscover(
                ledger: _ledger,
                discovery: _discovery,
                message: message,
              );
            } catch (_) {
              failures++;
              continue;
            }
          }
          if (failures > 0) {
            throw StateError(
              'assets sweep: $failures message(s) failed to apply; '
              'checkpoint must not advance',
            );
          }
        },
      );
    } catch (_) {
      // The checkpoint was held; the next open (or the
      // background engine) re-delivers the batch. Discovery on
      // this page stays best-effort.
    }
  }

  /// Loads the pending candidates for the inline section.
  /// Candidates whose account now exists are dropped first, the
  /// same cleanup the review page runs.
  Future<void> _loadCandidates() async {
    try {
      await _discovery.removeForAccounts(_bankAccounts);
      final candidates = await _discovery.load();
      if (!mounted) return;
      setState(() {
        _candidates = candidates
            .where((c) => c.status == DiscoveryStatus.pending)
            .toList();
      });
    } catch (_) {
      // No inline section; the review page still shows them.
    }
  }

  /// Confirms one inline candidate (R-246): the shared confirm
  /// path creates the account and books its stored messages.
  Future<void> _confirmCandidate(DiscoveredAccount candidate) async {
    if (_discoveryWorking) return;
    setState(() => _discoveryWorking = true);
    try {
      await confirmDiscoveredAccount(
        ledger: _ledger,
        discovery: _discovery,
        candidate: candidate,
      );
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'حساب ${bankDisplayName(candidate.bankName, 'fa')} اضافه شد.',
      );
      await _loadBankData();
      await _loadCandidates();
    } catch (_) {
      if (mounted) {
        showParadiseSnackBar(
          context,
          'افزودن حساب ناموفق بود؛ دوباره تلاش کنید.',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _discoveryWorking = false);
    }
  }

  /// Skips one inline candidate: remembered as skipped, never
  /// re-offered here, still addable later from the review page.
  Future<void> _skipCandidate(DiscoveredAccount candidate) async {
    if (_discoveryWorking) return;
    setState(() => _discoveryWorking = true);
    try {
      await _discovery.upsert(candidate.withStatus(DiscoveryStatus.skipped));
      await _loadCandidates();
    } finally {
      if (mounted) setState(() => _discoveryWorking = false);
    }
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
      final accounts = await _ledger.reconcileCachedBalances();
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
        if (_bankPage.value >= _bankAccounts.length) {
          _bankPage.value = 0;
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

  /// Short bank label for one merged transaction row (R-336): the
  /// Persian bank name only («بانک بلو»). The digits the row used
  /// to carry pushed the date off the row on a phone; the cards
  /// above show the complete number (R-353). Empty for a deleted
  /// account, so the row shows just its date.
  String _rowAccountLabel(BankAccount? account) {
    if (account == null) return '';
    return bankDisplayName(account.bankName, 'fa');
  }

  /// Per-row bank brand gradient (R-336 merged list): with the
  /// accounts mixed, the leading square carries each row's own
  /// bank colours, so the bank reads at a glance without the
  /// label. Null only when the account is gone.
  (Color, Color)? _rowBankGradient(BankAccount? account) {
    if (account == null) return null;
    return bankCardGradient(account.bankName);
  }

  Future<void> _refreshPrices() async {
    if (_refreshingPrices) return;
    setState(() => _refreshingPrices = true);
    final prices = await _ratesRefresher.fetch();
    if (prices != null) {
      await recordPriceHistory(prices);
      // Real trailing-30-day trend (R-354), same merge the
      // dashboard runs; best-effort, offline keeps the cache.
      final daily = await fetchTgjuDailyHistory();
      if (daily.isNotEmpty) {
        await mergeAndSaveDailyPriceHistory(daily);
      }
    }
    final history = prices == null ? _priceHistory : await loadPriceHistory();
    if (!mounted) return;
    setState(() {
      // A failed refresh keeps the last known prices (old R-073):
      // wiping them would hide the live values and their time.
      if (prices != null) {
        _prices = prices;
      }
      _priceHistory = history;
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
      text: existing == null ? '' : _formatQuantity(existing.amount),
    );
    final unitController = TextEditingController(
      text: _fixedUnits[kind] ?? existing?.unit ?? '',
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
    String? error;
    final initialKind = kind;
    final initialCoinKey = coinKey;
    final initialPropertyKind = propertyKind;
    final initialPurchaseAt = purchaseAt;
    bool extraDirty() =>
        kind != initialKind ||
        coinKey != initialCoinKey ||
        propertyKind != initialPropertyKind ||
        purchaseAt != initialPurchaseAt;
    final saved = await showParadiseSheet<bool>(
      context: context,
      title: existing == null ? 'دارایی جدید' : 'ویرایش دارایی',
      isDismissible: false,
      enableDrag: false,
      child: StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDirtyGuard(
          controllers: [
            nameController,
            amountController,
            unitController,
            priceController,
            reasonController,
            descriptionController,
            salePriceController,
          ],
          extraDirty: extraDirty,
          resultOnDiscard: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'نوع دارایی',
                style: ParadiseTypography.label(context.paradisePalette),
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseChipRow(
                children: [
                  for (final entry in _kindLabels.entries)
                    ParadiseChip(
                      label: entry.value,
                      selected: kind == entry.key,
                      onSelected: (_) => setDialogState(() {
                        kind = entry.key;
                        final fixed = _fixedUnits[kind];
                        if (fixed != null) unitController.text = fixed;
                      }),
                    ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.md),
              if (kind == 'coin') ...[
                Text(
                  'نوع سکه',
                  style: ParadiseTypography.label(context.paradisePalette),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseChipRow(
                  children: [
                    for (final entry in _coinLabels.entries)
                      ParadiseChip(
                        label: entry.value,
                        selected: coinKey == entry.key,
                        onSelected: (_) =>
                            setDialogState(() => coinKey = entry.key),
                      ),
                  ],
                ),
              ],
              if (kind == 'coin') const SizedBox(height: ParadiseSpacing.md),
              ParadiseTextField(
                controller: nameController,
                label: 'نام',
                helperText: 'اختیاری؛ خالی بماند، نام نوع دارایی ثبت می‌شود.',
              ),
              const SizedBox(height: ParadiseSpacing.md),
              ParadiseTextField(
                controller: amountController,
                label: kind == 'gold'
                    ? 'مقدار طلا (گرم)'
                    : kind == 'coin'
                        ? 'تعداد سکه'
                        : kind == 'dollar'
                            ? 'مقدار دلار'
                            : kind == 'cash'
                                ? 'مبلغ نقد (تومان)'
                                : 'مقدار',
                helperText: kind == 'gold'
                    ? 'چند گرم طلا دارید؟ مثلاً ۱۰'
                    : kind == 'coin'
                        ? 'چند سکه دارید؟ مثلاً ۲'
                        : kind == 'dollar'
                            ? 'چند دلار دارید؟ مثلاً ۱۰۰'
                            : kind == 'cash'
                                ? 'مبلغ پول نقد به تومان؛ مثلاً ۵۰۰۰۰۰۰'
                                : 'مقدار دارایی را وارد کنید.',
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                normalizeDigits: true,
                onChanged: (_) => setDialogState(() {}),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              // R-368: the unit is fixed per kind and shown, never
              // asked. Only 'other' can name its own unit.
              if (kind == 'other')
                ParadiseTextField(
                  controller: unitController,
                  label: 'واحد',
                  helperText: 'مثلاً عدد، متر یا دستگاه.',
                )
              else
                Row(
                  children: [
                    Icon(
                      Icons.straighten_outlined,
                      size: ParadiseIconSizes.sm,
                      color: context.paradisePalette.textTertiary,
                    ),
                    const SizedBox(width: ParadiseSpacing.sm),
                    Text(
                      'واحد: ${_fixedUnits[kind]}',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                  ],
                ),
              if (kind != 'cash') ...[
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseTextField(
                  controller: priceController,
                  label: kind == 'gold'
                      ? 'قیمت خرید هر گرم (تومان)'
                      : kind == 'coin'
                          ? 'قیمت خرید هر سکه (تومان)'
                          : kind == 'dollar'
                              ? 'قیمت خرید هر دلار (تومان)'
                              : 'قیمت خرید هر واحد (تومان)',
                  helperText: 'اختیاری؛ برای حساب سود و زیان نسبت به قیمت روز.',
                  keyboardType: TextInputType.number,
                  normalizeDigits: true,
                  onChanged: (_) => setDialogState(() {}),
                ),
              ],
              _assetFormPreview(
                context,
                kind: kind,
                amountText: amountController.text,
                priceText: priceController.text,
                livePriceRial: _prices?.priceRialFor(
                  kind == 'gold'
                      ? 'geram18'
                      : kind == 'coin'
                          ? coinKey
                          : kind == 'dollar'
                              ? 'price_dollar_rl'
                              : '',
                ),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              ParadiseCard(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: ParadiseSpacing.md,
                  vertical: ParadiseSpacing.sm,
                ),
                child: Row(
                  children: [
                    const ParadiseIconTile(
                      icon: Icons.calendar_month_outlined,
                    ),
                    const SizedBox(width: ParadiseSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'تاریخ خرید',
                            style: ParadiseTypography.caption(
                              context.paradisePalette,
                            ),
                          ),
                          Text(
                            phase5Date(purchaseAt.millisecondsSinceEpoch),
                            style: ParadiseTypography.cardTitle(
                              context.paradisePalette,
                            ),
                          ),
                        ],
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
              ),
              const SizedBox(height: ParadiseSpacing.md),
              ParadiseTextField(
                controller: descriptionController,
                label: 'توضیحات',
                maxLines: 3,
              ),
              // A personal real-estate asset asks for the owner's
              // intended sale price in addition to the purchase price,
              // informational only, feeding no totals (old R-119).
              if (kind == 'other') ...[
                const SizedBox(height: ParadiseSpacing.md),
                Text(
                  'نوع ملک',
                  style: ParadiseTypography.label(context.paradisePalette),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseChipRow(
                  children: [
                    for (final entry in _propertyKindLabels.entries)
                      ParadiseChip(
                        label: entry.value,
                        selected: propertyKind == entry.key,
                        onSelected: (_) =>
                            setDialogState(() => propertyKind = entry.key),
                      ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseTextField(
                  controller: salePriceController,
                  label: 'قیمت فروش موردنظر (تومان، اختیاری)',
                  keyboardType: TextInputType.number,
                  normalizeDigits: true,
                ),
              ],
              // A quantity change requires a stated reason
              // (old R-066) — but only when the quantity really
              // changed (old R-238).
              if (existing != null &&
                  amountController.text.trim() !=
                      _formatQuantity(existing.amount)) ...[
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseTextField(
                  controller: reasonController,
                  label: 'دلیل تغییر مقدار (الزامی)',
                ),
              ],
              if (error != null) ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  error!,
                  style: ParadiseTypography.caption(context.paradisePalette)
                      .copyWith(color: context.paradisePalette.danger),
                ),
              ],
              const SizedBox(height: ParadiseSpacing.lg),
              ParadiseButton(
                label: 'ذخیره',
                icon: Icons.check,
                fullWidth: true,
                onPressed: () {
                  // Validate inside the sheet (audit F-20): the
                  // form and every field survive a bad value.
                  final amount = parseQuantityInput(amountController.text);
                  if (amount == null) {
                    setDialogState(
                        () => error = 'مقدار را وارد کنید؛ فقط عدد، مثلاً ۱۰.');
                    return;
                  }
                  if (existing != null &&
                      amount != existing.amount &&
                      reasonController.text.trim().isEmpty) {
                    setDialogState(
                        () => error = 'تغییر مقدار نیازمند ذکر دلیل است.');
                    return;
                  }
                  if (priceController.text.trim().isNotEmpty &&
                      parseTomanInput(priceController.text) == null) {
                    setDialogState(() => error =
                        'قیمت خرید را فقط با عدد وارد کنید؛ مثلاً ۵۰۰۰۰۰۰.');
                    return;
                  }
                  if (salePriceController.text.trim().isNotEmpty &&
                      parseTomanInput(salePriceController.text) == null) {
                    setDialogState(() => error =
                        'قیمت فروش موردنظر معتبر نیست؛ فقط عدد وارد کنید.');
                    return;
                  }
                  Navigator.of(context).pop(true);
                },
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              ParadiseTextButton(
                label: 'انصراف',
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: extraDirty() ||
                      nameController.text != (existing?.name ?? '') ||
                      amountController.text !=
                          (existing == null
                              ? ''
                              : _formatQuantity(existing.amount)) ||
                      unitController.text != (existing?.unit ?? '') ||
                      priceController.text !=
                          (existing?.purchasePriceRial == null
                              ? ''
                              : (existing!.purchasePriceRial! ~/ 10)
                                  .toString()) ||
                      reasonController.text.isNotEmpty ||
                      descriptionController.text !=
                          (existing?.description ?? '') ||
                      salePriceController.text !=
                          (existing?.estimatedSalePriceRial == null
                              ? ''
                              : (existing!.estimatedSalePriceRial! ~/ 10)
                                  .toString()),
                  result: false,
                ),
              ),
            ],
          ),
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
    // An untouched money field re-saves the exact stored Rial:
    // the field shows Toman truncated for display, and parsing
    // that text back would multiply by 10 and drop the Rial
    // remainder. Only a real edit parses the typed Toman.
    final purchasePrice = kind == 'cash'
        // Cash is entered in Toman: one unit is one Toman, worth
        // 10 Rial, so the value is amount x 10 Rial.
        ? 10
        : priceController.text.trim().isEmpty
            ? null
            : moneyFieldUnchanged(
                priceController.text,
                existing?.purchasePriceRial == null
                    ? ''
                    : (existing!.purchasePriceRial! ~/ 10).toString(),
              )
                ? existing!.purchasePriceRial
                : parseTomanInput(priceController.text);
    final estimatedSalePrice =
        kind == 'other' && salePriceController.text.trim().isNotEmpty
            ? moneyFieldUnchanged(
                salePriceController.text,
                existing?.estimatedSalePriceRial == null
                    ? ''
                    : (existing!.estimatedSalePriceRial! ~/ 10).toString(),
              )
                ? existing!.estimatedSalePriceRial
                : parseTomanInput(salePriceController.text)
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
        unit: _fixedUnits[kind] ?? unitController.text.trim(),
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

  /// Live totals inside the asset form (R-368): as the owner
  /// types quantity and purchase price, the sheet shows the
  /// purchase total (مقدار × قیمت خرید) and, when a live rate
  /// exists, today's value — so the two fields explain
  /// themselves by their result. Display only; the stored
  /// values are untouched. Cash is its own total.
  Widget _assetFormPreview(
    BuildContext context, {
    required String kind,
    required String amountText,
    required String priceText,
    required int? livePriceRial,
  }) {
    final amount = parseQuantityInput(amountText);
    if (amount == null || amount <= 0) return const SizedBox.shrink();
    final palette = context.paradisePalette;
    final purchaseUnitRial = kind == 'cash' ? 10 : parseTomanInput(priceText);
    final rows = <(String, int)>[
      if (purchaseUnitRial != null)
        (
          kind == 'cash' ? 'مبلغ نقد' : 'مجموع خرید',
          (amount * purchaseUnitRial).truncate(),
        ),
      if (kind != 'cash' && livePriceRial != null)
        ('ارزش روز با نرخ فعلی', (amount * livePriceRial).truncate()),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: ParadiseSpacing.md),
      child: ParadiseCard(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: ParadiseSpacing.md,
          vertical: ParadiseSpacing.sm,
        ),
        child: Column(
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const SizedBox(height: ParadiseSpacing.xs),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      rows[i].$1,
                      style: ParadiseTypography.caption(palette),
                    ),
                  ),
                  Text(
                    formatTomanWithUnit(rows[i].$2),
                    style: ParadiseTypography.label(palette).copyWith(
                      fontWeight: FontWeight.w800,
                      color: palette.textHeading,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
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
    // R-332 stage 4: the prototype page head — «دارایی‌ها» with
    // the live pill — inside the body, no app bar and NO manual
    // SMS-scan or refresh button anywhere on the page. Balances
    // and prices update on their own; the pill says so.
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              ParadiseSpacing.pagePadding,
              ParadiseSpacing.pagePadding + MediaQuery.paddingOf(context).top,
              ParadiseSpacing.pagePadding,
              0,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'دارایی‌ها',
                            style: ParadiseTypography.title(palette),
                          ),
                        ),
                        // The ONE connection light (R-336): green
                        // while online, amber while offline, no
                        // text — it replaces the two text-carrying
                        // green marks this page used to have.
                        const ParadiseConnectivityDot(),
                      ],
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    // The tab switcher is pinned at the top
                    // (R-252): it never scrolls away, and only
                    // the selected section's content scrolls
                    // below it.
                    ParadiseSegmentedTabs(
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
                  ],
                ),
              ),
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
      // R-368: no floating add button on this page. The pill FAB
      // floated over the daily-rate chart while scrolling (owner
      // screenshot 2026-12-16); the personal tab's add action
      // lives in its section header and under its list instead,
      // and the bank tab adds accounts through confirm-first
      // discovery, never here.
    );
  }

  /// One centred, width-capped, page-padded section of the bank
  /// tab (the deck itself bleeds wider so the next card peeks).
  Widget _bankSection(Widget child) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: ParadiseSpacing.pagePadding,
          ),
          child: child,
        ),
      ),
    );
  }

  /// Bank accounts tab (R-332 stage 4, R-336): «کارت‌های بانکی»
  /// head, the swipeable card deck with dots, then the MERGED
  /// recent transactions of ALL accounts (newest 30, day-grouped,
  /// each row carrying its own bank), then the monthly in/out
  /// summary across all accounts. Discovered candidates awaiting
  /// confirmation sit above the deck (R-246) — or above the empty
  /// state when no account exists yet. One scroll for the whole
  /// tab, like the prototype page.
  Widget _buildBankTab(ParadisePalette palette) {
    final bottomInset = ParadiseSafeZone.pageInsets(context).bottom;
    if (_bankAccounts.isEmpty) {
      return ListView(
        key: const ValueKey('assets-bank-tab'),
        controller: _bankScroll,
        padding: EdgeInsets.only(top: ParadiseSpacing.md, bottom: bottomInset),
        children: [
          if (_candidates.isNotEmpty) ...[
            _bankSection(_candidatesSection(palette)),
            const SizedBox(height: ParadiseSpacing.section),
          ],
          _bankSection(
            ParadiseEmptyState(
              icon: Icons.account_balance,
              title: 'حساب بانکی ثبت نشده است',
              message:
                  'حساب‌ها از روی پیامک بانکی گوشی به‌صورت خودکار پیدا می‌شوند و فقط پس از تایید شما اضافه می‌شوند.',
              actionLabel: 'رفتن به حساب‌های بانکی',
              onAction: _openBankAccounts,
            ),
          ),
        ],
      );
    }
    // R-336 merged list: every account's transactions together,
    // newest first, capped at the newest 30 — the deck no longer
    // filters it. Tapping a card opens that account's full
    // history instead.
    final recent = _transactions.take(_recentTransactionLimit).toList();
    final accountsById = {
      for (final account in _bankAccounts) account.id: account,
    };
    // Canonical pending count over ALL transactions (audit
    // F-19), from the same derived set the banner/notification
    // count — never recomputed over only the newest 30 with a
    // broader definition.
    final pendingCount = _pendingReasonIds.length;
    final scopeLabel = _bankAccounts.length > 1 ? ' · همه حساب‌ها' : '';
    return ListView(
      key: const ValueKey('assets-bank-tab'),
      controller: _bankScroll,
      padding: EdgeInsets.only(bottom: bottomInset),
      children: [
        if (_candidates.isNotEmpty) ...[
          const SizedBox(height: ParadiseSpacing.md),
          _bankSection(_candidatesSection(palette)),
        ],
        const SizedBox(height: ParadiseSpacing.lg),
        _bankSection(
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  'کارت‌های بانکی',
                  style: ParadiseTypography.body(palette).copyWith(
                    fontWeight: FontWeight.w700,
                    color: palette.textHeading,
                  ),
                ),
              ),
              // R-368: the all-accounts total at a glance, so the
              // deck never has to be swiped card by card to know
              // the whole balance. Display truncation as always.
              Text(
                'مجموع موجودی: ${formatTomanWithUnit(_bankAccounts.fold<int>(0, (sum, a) => sum + a.balanceRial))}',
                style: ParadiseTypography.caption(palette),
                maxLines: 1,
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        // The deck: capped and centred on a wide window so the
        // card never stretches across it; the peek of the next
        // card shows at the edge (viewportFraction 0.93).
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SizedBox(
              height: 232,
              child: PageView.builder(
                controller: _bankPageController,
                // R-336 smoothness: pre-build the neighbouring
                // cards so a drag never stops mid-gesture to build
                // the next card, and give every card its own
                // repaint boundary so a dragging repaint stays
                // inside the deck.
                allowImplicitScrolling: true,
                // RTL swipe (R-212b, settled): no `reverse` —
                // the first card sits on the right, the next
                // peeks at the left edge, dragging right
                // advances.
                padEnds: false,
                itemCount: _bankAccounts.length,
                onPageChanged: (i) => _bankPage.value = i,
                itemBuilder: (context, i) {
                  final cardAccount = _bankAccounts[i];
                  return RepaintBoundary(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.sm,
                        ParadiseSpacing.sm,
                        ParadiseSpacing.sm,
                      ),
                      child: ValueListenableBuilder<int>(
                        valueListenable: _bankPage,
                        builder: (context, current, _) => ParadiseBankCard(
                          account: cardAccount,
                          locale: 'fa',
                          selected: i == current,
                          // Tapping a card opens that account's
                          // FULL history (R-336) — it loads more
                          // rows while scrolling, never all at
                          // once. The details pill opens the same
                          // account flow.
                          onTap: () => _openHistory(cardAccount),
                          onDetails: () => _openHistory(cardAccount),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        if (_bankAccounts.length > 1) _bankDots(),
        const SizedBox(height: ParadiseSpacing.section),
        _bankSection(
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  'تراکنش‌های اخیر',
                  style: ParadiseTypography.heading(palette),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Text(
                '${toFaDigits('${recent.length}')} تراکنش$scopeLabel'
                '${pendingCount > 0 ? ' · ${toFaDigits('$pendingCount')} در انتظار دلیل' : ''}',
                style: ParadiseTypography.secondary(palette).copyWith(
                  fontSize: 12,
                ),
                maxLines: 1,
              ),
            ],
          ),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        // The merged list (R-336): it does not follow the pager
        // anymore, so no switch animation — it renders once per
        // data load and stays put while the deck swipes.
        _bankSection(
          KeyedSubtree(
            key: const ValueKey('assets-bank-tx-recent'),
            child: _recentTransactions(palette, recent, accountsById),
          ),
        ),
        const SizedBox(height: ParadiseSpacing.lg),
        _bankSection(_monthlySummary(palette, _transactions)),
        const SizedBox(height: ParadiseSpacing.md),
        // The full account-management page stays reachable
        // (edit/delete, skipped candidates, monthly report):
        // a quiet entry under the summary, never a scan button.
        _bankSection(
          Align(
            alignment: AlignmentDirectional.center,
            child: ParadiseTextButton(
              label: 'مدیریت حساب‌های بانکی',
              onPressed: _openBankAccounts,
            ),
          ),
        ),
      ],
    );
  }

  /// Jumps the deck to one card (dot tap): the pager animates to
  /// it and onPageChanged updates the selected card. The merged
  /// list below no longer follows the pager (R-336).
  void _selectBankCard(int index) {
    if (index == _bankPage.value) return;
    _bankPageController.animateToPage(
      index,
      duration: paradiseAnimationsEnabled(context)
          ? ParadiseMotion.standard
          : Duration.zero,
      curve: ParadiseMotion.easeOut,
    );
  }

  /// Opens the full bank-accounts management page and reloads
  /// on return, so a confirmed/edited account shows at once.
  Future<void> _openBankAccounts() async {
    await Navigator.of(context).push(
      paradisePageRoute(
        (_) => BankAccountsPage(phase5Store: widget.store),
      ),
    );
    if (!mounted) return;
    await _loadBankData();
    await _loadCandidates();
  }

  /// Deck dots (prototype .bank-dots): the active dot is an
  /// elongated dark-green pill. No counter — dots only. Listening
  /// to the page notifier (R-336): a swipe repaints the dots
  /// alone, never the whole tab.
  Widget _bankDots() {
    return ValueListenableBuilder<int>(
      valueListenable: _bankPage,
      builder: (context, current, _) => ParadisePagerIndicator(
        total: _bankAccounts.length,
        currentIndex: current.clamp(0, _bankAccounts.length - 1),
        dotKeyPrefix: 'assets-carousel-dot',
        onDotTap: _selectBankCard,
      ),
    );
  }

  /// The MERGED recent transactions of every account (R-336),
  /// day-grouped (امروز، دیروز, then Jalali dates), each day one
  /// grouped surface of compact rows. Each row carries its OWN
  /// bank's brand gradient and Persian name, so a mixed list
  /// still reads at a glance. Empty: the design-language empty
  /// state. The full history of ONE account is one card tap away.
  Widget _recentTransactions(
    ParadisePalette palette,
    List<LedgerDocument> recent,
    Map<String, BankAccount> accountsById,
  ) {
    if (recent.isEmpty) {
      return const ParadiseEmptyState(
        icon: Icons.receipt_long_outlined,
        title: 'تراکنشی نیست',
        message: 'هنوز برای هیچ حسابی تراکنشی ثبت نشده است.',
      );
    }
    final groups = <String, List<LedgerDocument>>{};
    for (final doc in recent) {
      groups.putIfAbsent(_dayLabel(doc), () => []).add(doc);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(2, 10, 2, 8),
            child: Text(
              entry.key,
              style: ParadiseTypography.label(palette).copyWith(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ParadiseListGroup(
            children: [
              for (final doc in entry.value)
                ParadiseTransactionRow(
                  doc: doc,
                  // Per-row bank identity (R-336): the accounts are
                  // mixed now, so every row names and colours its
                  // own bank — the Persian name only, so the date
                  // always fits beside it.
                  accountLabel: _rowAccountLabel(accountsById[doc.accountId]),
                  bankGradient: _rowBankGradient(accountsById[doc.accountId]),
                  locale: 'fa',
                  shortDate: true,
                  isNew: _pendingReasonIds.contains(doc.id),
                  framed: false,
                  onTap: () => _openReasonSheet(doc),
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// Day-group label for one transaction: امروز / دیروز by the
  /// local calendar day, else the Jalali date (with the year
  /// when it is not the current Jalali year).
  String _dayLabel(LedgerDocument doc) {
    final millis = doc.smsDateMillis ?? doc.createdAtMillis;
    final day = DateTime.fromMillisecondsSinceEpoch(millis);
    final now = (widget.now ?? DateTime.now)();
    final today = DateTime(now.year, now.month, now.day);
    final thatDay = DateTime(day.year, day.month, day.day);
    final diff = today.difference(thatDay).inDays;
    if (diff == 0) return 'امروز';
    if (diff == 1) return 'دیروز';
    final j = jalaliFromMillis(millis);
    final nowJalali = jalaliFromMillis(now.millisecondsSinceEpoch);
    final base = '${j.jd} ${jalaliMonthNamesFa[j.jm - 1]}';
    return toFaDigits(j.jy == nowJalali.jy ? base : '$base ${j.jy}');
  }

  /// Monthly in/out summary bar across ALL accounts (R-336;
  /// prototype .tx-summary): «واریز آذر» / «برداشت آذر» for the
  /// current Jalali month, signed totals and counts, direction
  /// icons, a divider between the halves. Real data only.
  Widget _monthlySummary(
    ParadisePalette palette,
    List<LedgerDocument> transactions,
  ) {
    final now = (widget.now ?? DateTime.now)();
    final nowJalali = jalaliFromMillis(now.millisecondsSinceEpoch);
    final range = jalaliMonthRange(nowJalali.jy, nowJalali.jm);
    final monthName = jalaliMonthNamesFa[nowJalali.jm - 1];
    var sumIn = 0;
    var sumOut = 0;
    var countIn = 0;
    var countOut = 0;
    for (final doc in transactions) {
      // Shared countable-money definition (audit F-09):
      // rejected and own-transfer legs never count as monthly
      // in/out, in sum or in count.
      if (!countsAsIncomeExpense(doc)) continue;
      final millis = doc.smsDateMillis ?? doc.createdAtMillis;
      if (millis < range.startMillis || millis >= range.endMillis) {
        continue;
      }
      if (doc.amountRial > 0) {
        sumIn += doc.amountRial;
        countIn++;
      } else if (doc.amountRial < 0) {
        sumOut += doc.amountRial;
        countOut++;
      }
    }
    return ParadiseCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _summaryHalf(
                palette,
                label: 'واریز $monthName',
                amountRial: sumIn,
                countLabel: '${toFaDigits('$countIn')} واریز',
                incoming: true,
              ),
            ),
            VerticalDivider(
              width: 33,
              thickness: 1,
              color: palette.borderSoft,
            ),
            Expanded(
              child: _summaryHalf(
                palette,
                label: 'برداشت $monthName',
                amountRial: sumOut,
                countLabel: '${toFaDigits('$countOut')} برداشت',
                incoming: false,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One half of the monthly summary: direction tile + label,
  /// the signed total, the count line.
  Widget _summaryHalf(
    ParadisePalette palette, {
    required String label,
    required int amountRial,
    required String countLabel,
    required bool incoming,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: incoming ? palette.primarySoft : palette.dangerSoft,
                borderRadius: const BorderRadius.all(Radius.circular(9)),
              ),
              alignment: Alignment.center,
              child: Icon(
                incoming
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded,
                size: 15,
                color: incoming ? palette.success : palette.danger,
              ),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                style: ParadiseTypography.label(palette).copyWith(
                  fontSize: 12.5,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        ParadiseMoneyText(
          amountRial: amountRial,
          withUnit: true,
          style: ParadiseTypography.money(palette).copyWith(fontSize: 15.5),
        ),
        const SizedBox(height: 3),
        Text(
          countLabel,
          style: ParadiseTypography.caption(palette),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  /// Inline discovered-candidates section (R-246): each pending
  /// candidate with confirm/skip, in the design language. The
  /// owner decides; nothing here creates an account by itself.
  Widget _candidatesSection(ParadisePalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ParadiseSectionHeader(
          title: 'حساب پیدا شده',
          subtitle:
              'از روی پیامک بانکی پیدا شده است؛ فقط با تایید شما اضافه می‌شود.',
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        for (var i = 0; i < _candidates.length; i++) ...[
          if (i > 0) const SizedBox(height: ParadiseSpacing.cardGap),
          _candidateCard(palette, _candidates[i]),
        ],
      ],
    );
  }

  /// One candidate card: Persian bank name + complete number
  /// (R-353, never masked when known), the stated balance when a
  /// message gave one, the message count, and «افزودن حساب» /
  /// «نادیده گرفتن».
  Widget _candidateCard(ParadisePalette palette, DiscoveredAccount candidate) {
    final name = bankDisplayName(candidate.bankName, 'fa');
    final number = candidate.cardNumber.isNotEmpty
        ? candidate.cardNumber
        : candidate.accountNumber;
    final shownNumber =
        number.isEmpty ? '' : formatBankIdentifier(number, 'fa');
    // Duplicate warning (audit F-18): this candidate may be an
    // account that already exists under its other number form.
    final possibleDuplicate = _bankAccounts.any(
      (account) =>
          account.bankName == candidate.bankName &&
          (LedgerStore.accountMatchesClue(account, candidate.clue) ||
              (candidate.cardNumber.isNotEmpty &&
                  LedgerStore.accountMatchesClue(
                      account, candidate.cardNumber)) ||
              (candidate.accountNumber.isNotEmpty &&
                  LedgerStore.accountMatchesClue(
                      account, candidate.accountNumber))),
    );
    return ParadiseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      bankCardGradient(candidate.bankName).$1,
                      bankCardGradient(candidate.bankName).$2,
                    ],
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                  ),
                  borderRadius: const BorderRadius.all(
                    Radius.circular(ParadiseRadii.control),
                  ),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.account_balance,
                  color: Colors.white,
                  size: ParadiseIconSizes.md,
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: ParadiseTypography.cardTitle(palette),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (shownNumber.isNotEmpty)
                      Text(
                        shownNumber,
                        style: ParadiseTypography.caption(palette),
                        maxLines: 2,
                        textDirection: TextDirection.ltr,
                        textAlign: TextAlign.left,
                      ),
                    Text(
                      '${toFaDigits('${candidate.messageCount}')} پیامک • آخرین پیامک ${formatJalaliDateMillis(candidate.lastSmsDateMillis)}',
                      style: ParadiseTypography.caption(palette),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (candidate.lastBalanceRial != null)
                ParadiseBalanceText(
                  amountRial: candidate.lastBalanceRial!,
                  style: ParadiseTypography.money(palette),
                ),
            ],
          ),
          if (possibleDuplicate) ...[
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              'ممکن است همین حساب موجود باشد؛ با تایید، تراکنش‌ها روی همان حساب ثبت می‌شود و حساب تکراری ساخته نمی‌شود.',
              style: ParadiseTypography.caption(palette),
            ),
          ],
          const SizedBox(height: ParadiseSpacing.md),
          Row(
            children: [
              Expanded(
                child: ParadiseButton(
                  label: 'افزودن حساب',
                  icon: Icons.add,
                  loading: _discoveryWorking,
                  onPressed: _discoveryWorking
                      ? null
                      : () => _confirmCandidate(candidate),
                ),
              ),
              const SizedBox(width: ParadiseSpacing.sm),
              ParadiseTextButton(
                label: 'نادیده گرفتن',
                onPressed:
                    _discoveryWorking ? null : () => _skipCandidate(candidate),
              ),
            ],
          ),
        ],
      ),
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
      padding: EdgeInsets.only(
        top: ParadiseSpacing.md,
        bottom: ParadiseSafeZone.pageInsets(context).bottom,
      ),
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        Center(
          child: ConstrainedBox(
            // Phone-first design; on a wide window the column
            // stays a readable measure (the dashboard's 820).
            constraints: const BoxConstraints(maxWidth: 820),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: ParadiseSpacing.pagePadding,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _personalTabChildren(palette),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The personal tab's sections, top to bottom (R-368 order):
  /// total, allocation, the owner's own asset list with its add
  /// action, then the market (daily rate + price history). His
  /// assets come before the market card he only consults.
  List<Widget> _personalTabChildren(ParadisePalette palette) {
    return [
      // The one primary number of this section: the total
      // personal-asset value, live-priced when possible.
      ParadiseStaggeredEntrance(
        index: 0,
        child: ParadiseHeroCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'مجموع دارایی‌های شخصی',
                      style: ParadiseTypography.body(palette).copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
                  if (_assets.isNotEmpty)
                    Text(
                      '${toFaDigits('${_assets.length}')} دارایی',
                      style: ParadiseTypography.caption(palette).copyWith(
                        color: Colors.white.withValues(alpha: 0.8),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.sm),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    ParadiseCountUpMoney(
                      amountRial: _totalRial,
                      style: ParadiseTypography.heroNumber(
                        palette,
                      ).copyWith(color: Colors.white, fontSize: 30),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'تومان',
                      style: ParadiseTypography.body(palette).copyWith(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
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
      // Allocation (R-368): each kind's amount AND share of the
      // total, one proportional bar, tap a row to isolate it.
      if (_assets.isNotEmpty) ...[
        ParadiseStaggeredEntrance(
          index: 1,
          child: ParadiseCard(
            child: _AllocationCard(
              kindTotals: _kindTotals(),
              totalRial: _totalRial,
            ),
          ),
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
        ParadiseSectionHeader(
          title: 'دارایی‌های من',
          actionLabel: 'دارایی جدید',
          onAction: () => _editAsset(),
        ),
        const SizedBox(height: ParadiseSpacing.sm),
        // Asset rows in ONE grouped surface with hairline
        // dividers — the same list pattern as every other
        // repetitive list.
        ParadiseListGroup(
          children: [
            for (var i = 0; i < _assets.length; i++) _assetRow(_assets[i]),
          ],
        ),
        const SizedBox(height: 14),
        ParadiseButton(
          label: 'افزودن دارایی',
          icon: Icons.add,
          variant: ParadiseButtonVariant.secondary,
          fullWidth: true,
          onPressed: () => _editAsset(),
        ),
      ],
      const SizedBox(height: ParadiseSpacing.section),
      // Daily-rate card: the same ParadiseRateCard as on the
      // dashboard — live prices plus history already load here.
      const ParadiseSectionHeader(title: 'نرخ روز'),
      const SizedBox(height: 10),
      ParadiseStaggeredEntrance(
        index: 2,
        child: ParadiseRateCard(
          prices: _prices,
          history: _priceHistory,
        ),
      ),
      if (_priceHistory.length > 1) ...[
        const SizedBox(height: ParadiseSpacing.section),
        const ParadiseSectionHeader(title: 'سابقه قیمت‌ها'),
        const SizedBox(height: ParadiseSpacing.sm),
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
      ],
    ];
  }

  /// Live-priced (else purchase-priced) net value per asset
  /// kind, largest first — the allocation chart's data. Legend
  /// rows sum exactly to the hero total, zero/negative kinds
  /// included.
  Map<String, int> _kindTotals() {
    final totals = <String, int>{};
    for (final asset in _assets) {
      final value =
          asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
              asset.purchaseValueRial() ??
              0;
      totals[asset.kind] = (totals[asset.kind] ?? 0) + value;
    }
    final entries = totals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return {for (final e in entries) e.key: e.value};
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
                  asset.kind == 'cash'
                      ? 'نقد'
                      : '${_kindLabels[asset.kind] ?? asset.kind}${asset.kind == 'other' && asset.propertyKind.isNotEmpty ? ' • ${_propertyKindLabels[asset.propertyKind] ?? asset.propertyKind}' : ''} • ${_formatQuantity(asset.amount)} ${asset.unit}',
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
                // An asset with neither a live price nor a purchase
                // price is unpriced, not worth zero (audit L9): say
                // so instead of silently showing 0.
                if (asset.currentValueRial(
                            _prices?.priceRialFor(asset.rateKey)) ==
                        null &&
                    asset.purchaseValueRial() == null)
                  Text(
                    'بدون قیمت',
                    style: ParadiseTypography.caption(palette),
                  )
                else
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

/// Allocation chart (R-368, replacing the R-329 donut): one
/// proportional stacked bar over a legend that always shows
/// each kind's amount AND its share percent of the total —
/// the donut legend showed amounts only, and a single kind
/// rendered as an unexplained full ring. Tapping a legend row
/// isolates that kind (bar and rows dim the rest); tapping it
/// again restores all. Segment widths animate on data change.
/// The bar runs in the page's RTL direction (largest kind at
/// the reading start); it is a share bar, not a time axis.
class _AllocationCard extends StatefulWidget {
  const _AllocationCard({required this.kindTotals, required this.totalRial});

  /// Net value per kind in Rial, largest first.
  final Map<String, int> kindTotals;

  /// Hero total the shares are taken of.
  final int totalRial;

  @override
  State<_AllocationCard> createState() => _AllocationCardState();
}

class _AllocationCardState extends State<_AllocationCard> {
  String? _selectedKind;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final colors = <String, Color>{
      'gold': ParadiseColors.gold500,
      'coin': ParadiseColors.gold400,
      'dollar': ParadiseColors.pine500,
      'cash': ParadiseColors.pine600,
      'other': palette.textTertiary,
    };
    final entries = widget.kindTotals.entries.toList();
    final positiveTotal = entries
        .where((e) => e.value > 0)
        .fold<int>(0, (sum, e) => sum + e.value);
    final animate = paradiseAnimationsEnabled(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'ترکیب دارایی‌ها',
                style: ParadiseTypography.cardTitle(palette),
              ),
            ),
            Text(
              'سهم از مجموع',
              style: ParadiseTypography.caption(palette),
            ),
          ],
        ),
        const SizedBox(height: ParadiseSpacing.md),
        // The proportional bar: positive kinds only (a share bar
        // cannot draw a negative slice); the legend below still
        // lists every kind with its signed net.
        if (positiveTotal > 0)
          ClipRRect(
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.full),
            ),
            child: SizedBox(
              height: 18,
              child: Row(
                children: [
                  for (final entry in entries.where((e) => e.value > 0))
                    Expanded(
                      flex: entry.value,
                      child: AnimatedContainer(
                        duration:
                            animate ? ParadiseMotion.standard : Duration.zero,
                        curve: ParadiseMotion.easeOut,
                        margin: const EdgeInsetsDirectional.only(end: 2),
                        decoration: BoxDecoration(
                          color: (colors[entry.key] ?? palette.textTertiary)
                              .withValues(
                            alpha: _selectedKind == null ||
                                    _selectedKind == entry.key
                                ? 1
                                : 0.25,
                          ),
                          borderRadius: const BorderRadius.all(
                            Radius.circular(ParadiseRadii.full),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: ParadiseSpacing.sm),
        for (final entry in entries)
          Semantics(
            button: true,
            selected: _selectedKind == entry.key,
            label:
                '${_kindLabels[entry.key] ?? entry.key}، ${formatTomanWithUnit(entry.value)}',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: ValueKey('allocation-row-${entry.key}'),
                borderRadius: const BorderRadius.all(
                  Radius.circular(ParadiseRadii.control),
                ),
                onTap: () => setState(
                  () => _selectedKind =
                      _selectedKind == entry.key ? null : entry.key,
                ),
                child: AnimatedOpacity(
                  duration: animate ? ParadiseMotion.fast : Duration.zero,
                  opacity: _selectedKind == null || _selectedKind == entry.key
                      ? 1
                      : 0.45,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ParadiseSpacing.xs,
                      vertical: ParadiseSpacing.sm,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: colors[entry.key] ?? palette.textTertiary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: ParadiseSpacing.sm),
                        Expanded(
                          child: Text(
                            _kindLabels[entry.key] ?? entry.key,
                            style: ParadiseTypography.label(palette).copyWith(
                              fontWeight: FontWeight.w700,
                              color: palette.textHeading,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          formatToman(entry.value),
                          style: ParadiseTypography.label(palette).copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: ParadiseSpacing.xs),
                        Text(
                          'تومان',
                          style: ParadiseTypography.caption(palette),
                        ),
                        const SizedBox(width: ParadiseSpacing.md),
                        SizedBox(
                          width: 52,
                          child: Text(
                            widget.totalRial > 0
                                ? _formatSharePercent(
                                    entry.value / widget.totalRial,
                                  )
                                : '—',
                            textAlign: TextAlign.end,
                            style: ParadiseTypography.label(palette).copyWith(
                              fontWeight: FontWeight.w800,
                              color: palette.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
