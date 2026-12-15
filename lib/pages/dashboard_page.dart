// Dashboard / home (R-332 stage 3, owner-approved prototype).
//
// Order: header (title, Jalali date, due bell), the dark total-
// wealth hero with the cumulative 30-day cash-flow chart inside
// it, soft needs-action banners, four quick-access tiles, the
// daily-rate market card, recent activity, then the older extra
// sections (latest deposit/withdrawal, assets summary, reminders)
// restyled into the same language — nothing dropped.
//
// Bank accounts are NOT listed here (R-326): they live only in
// the Assets tab. There is no manual SMS scan or refresh button;
// the page updates itself from the local ledger and Phase 5 store
// and works fully offline.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/cash_flow.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/phase5/tgju_prices.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/ui/paradise_ui.dart';

/// One needs-action banner's content.
typedef _NeedsAction = ({
  String title,
  String subtitle,
  String actionLabel,
  IconData icon,
  bool opensSmsReview,
});

/// Dashboard tab of the home shell. [onOpenTab] switches the
/// shell's bottom-navigation tab (the bell and the needs-action
/// banners open Obligations, the new-file tile opens Properties).
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.store,
    required this.onOpenTab,
    this.onOpenRateDetails,
    this.scrollToTopSignal,
    this.now,
    this.active = true,
  });

  final Phase5Store store;
  final void Function(int tabIndex) onOpenTab;

  /// Opens the Assets personal tab from the rate card's
  /// «جزئیات» link. Falls back to the Assets tab when unset.
  final VoidCallback? onOpenRateDetails;

  /// Bumped by the home shell whenever its tab is tapped
  /// (R-212f): the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  /// Whether the Home tab is the visible one (R-365): the full
  /// reload runs when Home becomes visible (or is re-tapped),
  /// not on every tap of every other tab.
  final bool active;

  /// Clock for the badge / needs-action / current-month logic:
  /// defaults to the real clock. Tests pass a fixed "today" so
  /// seeded due dates never shift the goldens when the real day
  /// rolls over. User actions (the add-reminder sheet) still use
  /// the real clock.
  final DateTime Function()? now;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with WidgetsBindingObserver {
  final _ledger = LedgerStore(backend: JsonStore());
  final _scroll = ScrollController();
  List<BankAccount> _accounts = [];
  List<LedgerDocument> _documents = [];
  List<PropertyFile> _properties = [];
  List<Deal> _deals = [];
  List<Obligation> _obligations = [];
  List<PersonalAsset> _assets = [];
  List<Reminder> _reminders = [];
  int _pendingReasons = 0;
  Set<String> _pendingReasonIds = {};
  TgjuPrices? _prices;
  List<TgjuPrices> _priceHistory = [];
  bool _loading = true;
  String? _loadError;

  /// Balance privacy toggle: the hero's eye button hides every
  /// amount on the dashboard: hero, chart tooltip, recent
  /// transactions and the assets summary (audit F-41).
  bool _hideBalance = false;

  /// Retrying rate fetch (R-271): owned by this page, cancelled
  /// in dispose so no backoff timer can outlive the page.
  final _ratesRefresher = TgjuPriceRefresher();

  /// Last successful live-rate fetch (R-365 throttle): tab
  /// switches and resumes inside five minutes reuse the quote
  /// already on screen instead of refetching TGJU + daily
  /// history and rebuilding the page a second time.
  DateTime? _lastRatesFetchAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.scrollToTopSignal?.addListener(_onTabSignal);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.scrollToTopSignal?.removeListener(_onTabSignal);
    _ratesRefresher.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// The home shell bumps this on every tab tap (R-212f). The
  /// dashboard lives in an IndexedStack, so without a reload
  /// here its pending-reason banner kept the launch-time count
  /// after reasons were recorded elsewhere (R-355).
  void _onTabSignal() {
    _scrollToTop();
    // R-365: only a Home re-tap reloads here; switching to
    // another tab must not pay a full dashboard load, and
    // switching back to Home reloads via didUpdateWidget.
    if (widget.active) _load();
  }

  @override
  void didUpdateWidget(DashboardPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Reasons can be recorded from the notification deep-link
    // while the app was backgrounded; recount on resume so the
    // banner, the notification and the review list agree
    // (R-355).
    if (state == AppLifecycleState.resumed) {
      _load();
    }
  }

  bool _loadInFlight = false;

  Future<void> _load() async {
    if (_loadInFlight) return;
    _loadInFlight = true;
    try {
      await _loadOnce();
      if (mounted && _loadError != null) {
        setState(() => _loadError = null);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = 'خطا در خواندن اطلاعات ذخیره‌شده';
        });
      }
    } finally {
      _loadInFlight = false;
    }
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

  Future<void> _loadOnce() async {
    // R-256: record the install moment once and prune historical
    // pending reasons BEFORE counting them. The Dashboard is the
    // first screen at every launch. Best-effort: a failure here
    // must never block the dashboard.
    try {
      await _ledger.recordInstallMomentIfAbsent();
      await _ledger.pruneHistoricalPendingReasons();
    } catch (_) {
      // The count below is then the unpruned set, as before.
    }
    final accounts = await _ledger.reconcileCachedBalances();
    final documents = await _ledger.loadDocuments();
    final properties = await widget.store.loadProperties();
    final deals = await widget.store.loadDeals();
    final obligations = await widget.store.loadObligations();
    final assets = await widget.store.loadAssets();
    final reminders = await widget.store.loadReminders();
    final pending = await _ledger.pendingReasonDocuments();
    final history = await loadPriceHistory();
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _documents = documents;
      _properties = properties;
      _deals = deals;
      _obligations = obligations;
      _assets = assets;
      _reminders = reminders;
      _pendingReasons = pending.length;
      _pendingReasonIds = pending.map((d) => d.id).toSet();
      _priceHistory = history;
      _loading = false;
    });
    // The dashboard opens at every launch, so it refreshes the
    // persistent notification with the count it just computed
    // (R-244).
    unawaited(
      ServiceNotificationRefresher().refresh(
        newTransactionCount: pending.length,
        obligations: obligations,
      ),
    );
    // Due-date bell (old R-104, D-032): fire-and-forget.
    unawaited(DueAlertService.instance.checkAndNotify(obligations));
    // Live TGJU prices are best-effort (old R-036, R-067): when
    // the fetch fails the rate card shows the last known price
    // from history, clearly marked offline (R-244). The fetch
    // retries with backoff (R-271), and once it settles the
    // notification is refreshed again with the rate summary.
    final ratesFreshEnough = _prices != null &&
        _lastRatesFetchAt != null &&
        DateTime.now().difference(_lastRatesFetchAt!) <
            const Duration(minutes: 5);
    final prices = ratesFreshEnough ? _prices : await _ratesRefresher.fetch();
    if (!ratesFreshEnough && prices != null) {
      _lastRatesFetchAt = DateTime.now();
    }
    if (prices != null && !ratesFreshEnough) {
      await recordPriceHistory(prices);
      // Real trailing-30-day trend (R-354): merge TGJU daily
      // closes so the chart is not limited to the days this
      // device happened to fetch. Best-effort; offline keeps
      // the stored history.
      final daily = ratesFreshEnough
          ? const <TgjuPrices>[]
          : await fetchTgjuDailyHistory();
      if (daily.isNotEmpty) {
        await mergeAndSaveDailyPriceHistory(daily);
      }
    }
    final updatedHistory = await loadPriceHistory();
    if (mounted) {
      setState(() {
        _prices = prices;
        _priceHistory = updatedHistory;
      });
      final rates =
          prices ?? (updatedHistory.isEmpty ? null : updatedHistory.first);
      unawaited(
        ServiceNotificationRefresher().refresh(
          newTransactionCount: pending.length,
          rates: rates,
          ratesFresh: prices != null,
          obligations: obligations,
        ),
      );
    }
  }

  // Bank total derives from the documents (rejected money
  // excluded, audit F-09), never from a possibly drifted cache.
  // Memoised per loaded lists (R-365): effectiveBalanceRial
  // scans all documents per account, and the hero read it
  // twice per build.
  List<BankAccount>? _bankTotalForAccounts;
  List<LedgerDocument>? _bankTotalForDocuments;
  int _bankTotalCache = 0;
  int get _bankTotalRial {
    if (identical(_bankTotalForAccounts, _accounts) &&
        identical(_bankTotalForDocuments, _documents)) {
      return _bankTotalCache;
    }
    _bankTotalForAccounts = _accounts;
    _bankTotalForDocuments = _documents;
    return _bankTotalCache = _accounts.fold(
      0,
      (sum, a) => sum + LedgerStore.effectiveBalanceRial(a, _documents),
    );
  }

  int get _assetsTotalRial {
    var total = 0;
    for (final asset in _assets) {
      total += asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
          asset.purchaseValueRial() ??
          0;
    }
    return total;
  }

  /// Total wealth is the owner's own money only (R-348): bank
  /// balances plus personal assets, exactly as the hero subtitle
  /// says. A client property file is a listing for sale or rent,
  /// never the owner's wealth (R-037), so listing prices never
  /// enter this total.
  int get _totalWealthRial => _bankTotalRial + _assetsTotalRial;

  /// TGJU dollar rate for the hero's one small USD equivalent
  /// (R-350): the live quote when fetched, otherwise the newest
  /// stored history entry, matching the daily-rate card's
  /// last-known fallback. Null means no rate has ever loaded, so
  /// the equivalent stays hidden instead of inventing a value.
  int? get _dollarRateRial {
    final live = _prices?.priceRialFor(dollarRateKey);
    if (live != null && live > 0) return live;
    for (final entry in _priceHistory) {
      final past = entry.priceRialFor(dollarRateKey);
      if (past != null && past > 0) return past;
    }
    return null;
  }

  /// Approximate whole-dollar equivalent of total wealth for
  /// display only (R-350). Truncated toward zero like every other
  /// money display; it never feeds back into a calculation.
  int? get _totalWealthUsd {
    final rate = _dollarRateRial;
    if (rate == null) return null;
    return _totalWealthRial ~/ rate;
  }

  /// Total value of the personal assets of one kind (old R-030).
  int _kindTotalRial(String kind) {
    var total = 0;
    for (final asset in _assets.where((a) => a.kind == kind)) {
      total += asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
          asset.purchaseValueRial() ??
          0;
    }
    return total;
  }

  List<LedgerDocument>? _transactionsForDocuments;
  List<LedgerDocument> _transactionsCache = const [];
  List<LedgerDocument> get _transactions {
    if (identical(_transactionsForDocuments, _documents)) {
      return _transactionsCache;
    }
    _transactionsForDocuments = _documents;
    final docs = _documents.where((d) => d.kind == 'transaction').toList();
    docs.sort((a, b) => (b.smsDateMillis ?? b.createdAtMillis)
        .compareTo(a.smsDateMillis ?? a.createdAtMillis));
    return _transactionsCache = docs;
  }

  /// Needs-action banners, most urgent first. The pending-
  /// reasons banner opens the Bank SMS review page (R-184); the
  /// rest open the Obligations tab. Nothing that needs the
  /// owner's attention is dropped.
  List<_NeedsAction> get _needsAction {
    final items = <_NeedsAction>[];
    final now = (widget.now ?? DateTime.now)().millisecondsSinceEpoch;
    if (_pendingReasons > 0) {
      items.add((
        title: '${toFaDigits('$_pendingReasons')} تراکنش در انتظار ثبت دلیل',
        subtitle: 'برای گزارش دقیق ماه، دلیل‌ها را مشخص کنید',
        actionLabel: 'بررسی',
        icon: Icons.warning_amber_rounded,
        opensSmsReview: true,
      ));
    }
    final overdue =
        _obligations.where((o) => !o.isSettled && o.dueDateMillis < now).length;
    if (overdue > 0) {
      items.add((
        title: '${toFaDigits('$overdue')} تعهد سررسیدگذشته دارید.',
        subtitle: 'سررسیدشان گذشته است؛ برای جلوگیری از تأخیر بررسی کنید.',
        actionLabel: 'مشاهده',
        icon: Icons.event_busy_outlined,
        opensSmsReview: false,
      ));
    }
    final dueSoon = _obligations
        .where((o) =>
            !o.isSettled && o.dueWithin(7, now) && o.dueDateMillis >= now)
        .length;
    if (dueSoon > 0) {
      items.add((
        title: '${toFaDigits('$dueSoon')} تعهد در ۷ روز آینده سررسید می‌شود.',
        subtitle: 'در هفتهٔ پیش رو سررسید می‌شوند.',
        actionLabel: 'مشاهده',
        icon: Icons.schedule_outlined,
        opensSmsReview: false,
      ));
    }
    final dueReminders =
        _reminders.where((r) => !r.done && r.dueDateMillis <= now).length;
    if (dueReminders > 0) {
      items.add((
        title: '${toFaDigits('$dueReminders')} یادآوری سررسیده دارید.',
        subtitle: 'زمان انجامشان رسیده است.',
        actionLabel: 'مشاهده',
        icon: Icons.notifications_outlined,
        opensSmsReview: false,
      ));
    }
    final incompleteDeals = _deals.where((d) => d.status == 'active').length;
    if (incompleteDeals > 0) {
      items.add((
        title: '${toFaDigits('$incompleteDeals')} معاملهٔ ناتمام دارید.',
        subtitle: 'برای تکمیل معامله‌ها اقدام کنید.',
        actionLabel: 'مشاهده',
        icon: Icons.handshake_outlined,
        opensSmsReview: false,
      ));
    }
    return items;
  }

  /// Opens the Bank SMS review page on the needs-review view
  /// (R-184).
  Future<void> _openSmsReview() async {
    await Navigator.of(context).push(
      paradisePageRoute(
        (_) => BankSmsPage(phase5Store: widget.store, initialTab: 0),
      ),
    );
    // Reasons recorded in review must clear the banner at
    // once, not at the next launch (R-355).
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loadError != null && !_loading) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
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
      );
    }
    if (_loading) {
      return ListView(
        controller: _scroll,
        padding: ParadiseSafeZone.pageInsets(context),
        children: const [
          ParadiseSkeletonHero(),
          SizedBox(height: ParadiseSpacing.cardGap),
          ParadiseSkeletonCard(),
          SizedBox(height: ParadiseSpacing.cardGap),
          ParadiseSkeletonList(itemCount: 4),
        ],
      );
    }
    final txs = _transactions;
    // Latest deposit/withdrawal use the shared countable-money
    // definition (audit F-09): own transfers and rejected
    // transactions are neither income nor expense.
    final latestIn = txs
        .where((d) => d.amountRial > 0 && countsAsIncomeExpense(d))
        .firstOrNull;
    final latestOut = txs
        .where((d) => d.amountRial < 0 && countsAsIncomeExpense(d))
        .firstOrNull;
    final needsAction = _needsAction;
    final pinnedNow = (widget.now ?? DateTime.now)();
    final nowJalali = jalaliFromMillis(pinnedNow.millisecondsSinceEpoch);
    // Cash flow over the last 30 days from the bank transactions
    // themselves, historical ones included (R-349); own
    // transfers are neither income nor expense (R-118).
    final flowWindow = lastDaysWindow(pinnedNow);
    final monthFlow = transactionCashFlow(
      _documents,
      flowWindow.startMillis,
      flowWindow.endMillis,
    );
    final dueCount = dueBadgeCount(
      _obligations,
      _reminders,
      pinnedNow.millisecondsSinceEpoch,
    );
    final upcomingReminders = _reminders.where((r) => !r.done).toList()
      ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));

    return ListView(
      controller: _scroll,
      padding: ParadiseSafeZone.pageInsets(context),
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            // Phone-first design; on a wide window the column
            // stays a readable measure instead of stretching.
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(pinnedNow, nowJalali, dueCount),
                const SizedBox(height: 6),
                ParadiseStaggeredEntrance(
                  index: 0,
                  child: _hero(
                    flow: monthFlow,
                    days: cumulativeDailyCashFlow(_documents, pinnedNow),
                  ),
                ),
                if (needsAction.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  for (var i = 0; i < needsAction.length; i++) ...[
                    if (i > 0) const SizedBox(height: ParadiseSpacing.cardGap),
                    _actionBanner(needsAction[i]),
                  ],
                ],
                const SizedBox(height: ParadiseSpacing.section),
                const ParadiseSectionHeader(title: 'دسترسی سریع'),
                const SizedBox(height: 10),
                ParadiseStaggeredEntrance(
                  index: 1,
                  child: _quickAccess(),
                ),
                const SizedBox(height: ParadiseSpacing.section),
                ParadiseSectionHeader(
                  title: 'نرخ روز',
                  actionLabel: 'جزئیات',
                  onAction:
                      widget.onOpenRateDetails ?? () => widget.onOpenTab(1),
                ),
                const SizedBox(height: 10),
                ParadiseStaggeredEntrance(
                  index: 2,
                  child: ParadiseRateCard(
                    prices: _prices,
                    history: _priceHistory,
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.section),
                ParadiseSectionHeader(
                  title: 'فعالیت‌های اخیر',
                  actionLabel: 'همه تراکنش‌ها',
                  onAction: () => widget.onOpenTab(1),
                ),
                const SizedBox(height: 10),
                if (txs.isEmpty)
                  const ParadiseEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: 'فعالیت اخیری نیست.',
                  )
                else
                  ParadiseListGroup(
                    children: [
                      for (final doc in txs.take(5))
                        ParadiseTransactionRow(
                          doc: doc,
                          accountLabel: _txAccountLabel(doc),
                          locale: 'fa',
                          isNew: _pendingReasonIds.contains(doc.id),
                          framed: false,
                          onTap: () => _openReasonSheet(doc),
                        ),
                    ],
                  ),
                const SizedBox(height: ParadiseSpacing.section),
                const ParadiseSectionHeader(title: 'آخرین تراکنش‌ها'),
                const SizedBox(height: 10),
                ParadiseListGroup(children: [
                  if (latestIn != null)
                    _latestTxRow(
                      'آخرین واریز',
                      latestIn.amountRial,
                      latestIn.smsDateMillis ?? latestIn.createdAtMillis,
                    ),
                  if (latestOut != null)
                    _latestTxRow(
                      'آخرین برداشت',
                      latestOut.amountRial,
                      latestOut.smsDateMillis ?? latestOut.createdAtMillis,
                    ),
                  if (latestIn == null && latestOut == null)
                    Padding(
                      padding: const EdgeInsets.all(ParadiseSpacing.md),
                      child: Text(
                        'هنوز تراکنشی ثبت نشده است.',
                        style: ParadiseTypography.body(
                          context.paradisePalette,
                        ),
                      ),
                    ),
                ]),
                const SizedBox(height: ParadiseSpacing.section),
                const ParadiseSectionHeader(title: 'خلاصهٔ دارایی‌ها'),
                const SizedBox(height: 10),
                _assetsSummary(),
                const SizedBox(height: ParadiseSpacing.section),
                const ParadiseSectionHeader(title: 'یادآوری‌های من'),
                const SizedBox(height: 10),
                if (upcomingReminders.isEmpty)
                  const ParadiseEmptyState(
                    icon: Icons.notifications_outlined,
                    title: 'یادآوری فعالی نیست.',
                  )
                else ...[
                  ParadiseListGroup(
                    children: [
                      for (final reminder in upcomingReminders.take(5))
                        _reminderRow(reminder),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.cardGap),
                  ParadiseButton(
                    label: 'یادآوری جدید',
                    icon: Icons.add,
                    variant: ParadiseButtonVariant.secondary,
                    fullWidth: true,
                    onPressed: _addReminder,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Page head: «داشبورد», the Jalali date under it, and the due
  /// bell with its red count badge (old R-104, D-032). Tapping
  /// the bell opens the Obligations tab.
  Widget _header(
    DateTime pinnedNow,
    ({int jy, int jm, int jd}) jalali,
    int dueCount,
  ) {
    final palette = context.paradisePalette;
    const weekdays = [
      'دوشنبه',
      'سه‌شنبه',
      'چهارشنبه',
      'پنجشنبه',
      'جمعه',
      'شنبه',
      'یکشنبه',
    ];
    final date = '${weekdays[pinnedNow.weekday - 1]}، '
        '${toFaDigits('${jalali.jd}')} '
        '${jalaliMonthNamesFa[jalali.jm - 1]} '
        '${toFaDigits('${jalali.jy}')}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'داشبورد',
                style: ParadiseTypography.title(palette),
              ),
              const SizedBox(height: ParadiseSpacing.hairline),
              Text(
                date,
                style: ParadiseTypography.secondary(palette),
              ),
            ],
          ),
        ),
        Stack(
          clipBehavior: Clip.none,
          children: [
            ParadiseIconButton(
              icon: dueCount > 0
                  ? Icons.notifications_outlined
                  : Icons.notifications_none_outlined,
              tooltip: 'سررسیدها',
              color: palette.textHeading,
              onPressed: () => widget.onOpenTab(3),
            ),
            PositionedDirectional(
              top: ParadiseSpacing.hairline,
              start: ParadiseSpacing.hairline,
              child: ParadiseBadge(
                count: dueCount,
                semanticLabel: 'سررسیدها',
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The dark total-wealth hero with the 30-day cash-flow chart,
  /// the income/expense split and the net row inside it.
  Widget _hero({
    required CashFlowTotals flow,
    required List<CashFlowDay> days,
  }) {
    final palette = context.paradisePalette;
    final totalWealthUsd = _hideBalance ? null : _totalWealthUsd;
    return Container(
      decoration: BoxDecoration(
        gradient: ParadiseColors.paradiseHeroGradient,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        border: Border.fromBorderSide(
          BorderSide(color: Colors.white.withValues(alpha: 0.07)),
        ),
        boxShadow: ParadiseElevation.hero,
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        child: Stack(
          children: [
            PositionedDirectional(
              top: -80,
              start: -50,
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      ParadiseColors.chartIncome.withValues(alpha: 0.18),
                      ParadiseColors.chartIncome.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(18, 17, 18, 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'مجموع دارایی',
                        style: ParadiseTypography.body(palette).copyWith(
                          color: ParadiseColors.mutedOnDark,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      _eyeButton(),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  _heroAmount(palette),
                  const SizedBox(height: 3),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: Text(
                          'حساب‌های بانکی و دارایی‌های شخصی',
                          style: ParadiseTypography.caption(palette).copyWith(
                            color: ParadiseColors.mutedOnDark3,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (totalWealthUsd != null) ...[
                        const SizedBox(width: ParadiseSpacing.md),
                        Text(
                          '≈ ${formatWholeNumberFa(totalWealthUsd)} دلار',
                          key: const ValueKey('dashboard-wealth-usd'),
                          style: ParadiseTypography.caption(palette).copyWith(
                            color: ParadiseColors.mutedOnDark2,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 13),
                  Container(
                    padding: const EdgeInsets.only(top: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                    ),
                    child: _CashFlowChart(
                      days: days,
                      hidden: _hideBalance,
                    ),
                  ),
                  const SizedBox(height: 11),
                  Container(
                    padding: const EdgeInsets.only(top: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _flowSplit(
                            palette,
                            label: 'درآمد ۳۰ روز گذشته',
                            dot: ParadiseColors.chartIncome,
                            amountRial: flow.incomeRial,
                          ),
                        ),
                        Container(
                          width: 1,
                          height: 52,
                          margin: const EdgeInsets.symmetric(horizontal: 16),
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                        Expanded(
                          child: _flowSplit(
                            palette,
                            label: 'هزینهٔ ۳۰ روز گذشته',
                            dot: ParadiseColors.chartExpense,
                            amountRial: flow.expenseRial,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 11),
                  Container(
                    padding: const EdgeInsets.only(top: 10),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            'خالص جریان نقدی ۳۰ روز گذشته',
                            style: ParadiseTypography.secondary(palette)
                                .copyWith(color: ParadiseColors.mutedOnDark),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: ParadiseSpacing.sm),
                        if (_hideBalance)
                          Text(
                            '••••',
                            style: ParadiseTypography.label(palette).copyWith(
                              color: ParadiseColors.mutedOnDark,
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                            ),
                          )
                        else
                          _signedAmount(
                            palette,
                            flow.netRial,
                            color: flow.netRial < 0
                                ? ParadiseColors.chartExpense
                                : ParadiseColors.brightOnDark,
                            fontSize: 14,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _eyeButton() {
    return Semantics(
      button: true,
      label: _hideBalance ? 'نمایش مبالغ' : 'پنهان‌کردن مبالغ',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('dashboard-eye-toggle'),
          onTap: () => setState(() => _hideBalance = !_hideBalance),
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(
              _hideBalance
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: ParadiseIconSizes.md,
              color: ParadiseColors.mutedOnDark3,
            ),
          ),
        ),
      ),
    );
  }

  Widget _heroAmount(ParadisePalette palette) {
    final numberStyle = ParadiseTypography.heroNumber(palette).copyWith(
      color: Colors.white,
      fontSize: 30,
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          if (_hideBalance)
            Text('••••••••', style: numberStyle, maxLines: 1)
          else
            ParadiseCountUpMoney(
              amountRial: _totalWealthRial,
              style: numberStyle,
              withUnit: false,
            ),
          const SizedBox(width: ParadiseSpacing.sm),
          Text(
            'تومان',
            style: ParadiseTypography.body(palette).copyWith(
              color: ParadiseColors.mutedOnDark2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// One side of the income/expense split under the chart.
  Widget _flowSplit(
    ParadisePalette palette, {
    required String label,
    required Color dot,
    required int amountRial,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: ParadiseTypography.secondary(palette).copyWith(
                  color: ParadiseColors.mutedOnDark,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        if (_hideBalance)
          Text(
            '••••••',
            style: ParadiseTypography.label(palette).copyWith(
              color: ParadiseColors.mutedOnDark,
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
            ),
          )
        else
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  formatToman(amountRial),
                  style: ParadiseTypography.label(palette).copyWith(
                    color: Colors.white,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                ),
                const SizedBox(width: ParadiseSpacing.xs),
                Text(
                  'تومان',
                  style: ParadiseTypography.caption(palette).copyWith(
                    color: ParadiseColors.mutedOnDark2,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _signedAmount(
    ParadisePalette palette,
    int amountRial, {
    required Color color,
    required double fontSize,
  }) {
    final sign = amountRial > 0
        ? '+'
        : amountRial < 0
            ? '−'
            : '';
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerEnd,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              '$sign${formatToman(amountRial.abs())}',
              style: ParadiseTypography.label(palette).copyWith(
                color: color,
                fontSize: fontSize,
                fontWeight: FontWeight.w800,
              ),
              maxLines: 1,
            ),
          ),
          const SizedBox(width: ParadiseSpacing.xs),
          Text(
            'تومان',
            style: ParadiseTypography.caption(palette).copyWith(
              color: ParadiseColors.mutedOnDark2,
            ),
          ),
        ],
      ),
    );
  }

  /// One soft needs-action banner: white surface, warm hairline,
  /// circled icon, title + subtitle, and the brand pill action.
  Widget _actionBanner(_NeedsAction item) {
    final palette = context.paradisePalette;
    void open() {
      if (item.opensSmsReview) {
        _openSmsReview();
      } else {
        widget.onOpenTab(3);
      }
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: open,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.card),
        ),
        child: Container(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 13, 14, 13),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.card),
            ),
            border: Border.fromBorderSide(
              BorderSide(
                color: palette.brightnessIsDark
                    ? palette.border
                    : const Color(0xFFEFE3C2),
              ),
            ),
            boxShadow: ParadiseElevation.raised,
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: palette.warningSoft,
                  shape: BoxShape.circle,
                  border: Border.fromBorderSide(
                    BorderSide(
                      color: palette.brightnessIsDark
                          ? palette.border
                          : const Color(0xFFF0DFAE),
                    ),
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(
                  item.icon,
                  size: 21,
                  color: palette.warning,
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      style: ParadiseTypography.cardTitle(palette).copyWith(
                        fontWeight: FontWeight.w700,
                        color: palette.textHeading,
                      ),
                    ),
                    Text(
                      item.subtitle,
                      style: ParadiseTypography.secondary(palette),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Semantics(
                button: true,
                label: item.actionLabel,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: open,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(ParadiseRadii.full),
                    ),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: palette.primary,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(ParadiseRadii.full),
                        ),
                      ),
                      child: Text(
                        item.actionLabel,
                        style: ParadiseTypography.label(palette).copyWith(
                          color: palette.onPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Exactly four quick-access tiles in one row. No SMS-scan
  /// tile exists anywhere on the dashboard.
  Widget _quickAccess() {
    return Row(
      children: [
        _quickTile(
          key: const ValueKey('quick-deal'),
          icon: Icons.handshake_outlined,
          label: 'معاملهٔ جدید',
          lightBackground: const Color(0xFFE2F2E9),
          lightForeground: const Color(0xFF0C6B4A),
          onTap: () {
            Navigator.of(context).push(
              paradisePageRoute((_) => DealsPage(store: widget.store)),
            );
          },
        ),
        const SizedBox(width: ParadiseSpacing.sm),
        _quickTile(
          key: const ValueKey('quick-file'),
          icon: Icons.folder_outlined,
          label: 'فایل جدید',
          lightBackground: const Color(0xFFE3EDFB),
          lightForeground: const Color(0xFF2456A8),
          onTap: () => widget.onOpenTab(2),
        ),
        const SizedBox(width: ParadiseSpacing.sm),
        _quickTile(
          key: const ValueKey('quick-cheque'),
          icon: Icons.receipt_long_outlined,
          label: 'چک جدید',
          lightBackground: const Color(0xFFFDF0D7),
          lightForeground: const Color(0xFF96650A),
          onTap: _openChequeBankPicker,
        ),
        const SizedBox(width: ParadiseSpacing.sm),
        _quickTile(
          key: const ValueKey('quick-reminder'),
          icon: Icons.notifications_none_outlined,
          label: 'یادآوری جدید',
          lightBackground: const Color(0xFFF3E8FB),
          lightForeground: const Color(0xFF7A3FA3),
          onTap: _addReminder,
        ),
      ],
    );
  }

  Widget _quickTile({
    required Key key,
    required IconData icon,
    required String label,
    required Color lightBackground,
    required Color lightForeground,
    required VoidCallback onTap,
  }) {
    final palette = context.paradisePalette;
    final dark = palette.brightnessIsDark;
    return Expanded(
      child: Semantics(
        button: true,
        label: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: key,
            onTap: onTap,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.card),
            ),
            child: Container(
              constraints: const BoxConstraints(minHeight: 92),
              padding: const EdgeInsetsDirectional.fromSTEB(2, 14, 2, 11),
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: const BorderRadius.all(
                  Radius.circular(ParadiseRadii.card),
                ),
                border: Border.fromBorderSide(
                  BorderSide(color: palette.borderSoft),
                ),
                boxShadow: ParadiseElevation.raised,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: dark
                          ? lightForeground.withValues(alpha: 0.22)
                          : lightBackground,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(14),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      icon,
                      size: 21,
                      color: dark
                          ? Color.lerp(lightForeground, Colors.white, 0.45)
                          : lightForeground,
                    ),
                  ),
                  const SizedBox(height: 9),
                  Text(
                    label,
                    style: ParadiseTypography.label(palette).copyWith(
                      color: palette.textHeading,
                      fontWeight: FontWeight.w700,
                    ),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Bank-picker sheet for «چک جدید»: the owner's own account
  /// banks first, then every recognised bank. Continuing opens
  /// the real new-cheque flow with the bank already filled in.
  Future<void> _openChequeBankPicker() async {
    final banks = <String>[];
    for (final account in _accounts) {
      final name = bankDisplayName(account.bankName, 'fa');
      if (name.isNotEmpty && !banks.contains(name)) banks.add(name);
    }
    for (final bank in iranianBanks) {
      final name = 'بانک ${bank.persianName}';
      if (!banks.contains(name)) banks.add(name);
    }
    var selected = banks.first;
    final picked = await showParadiseSheet<String>(
      context: context,
      title: 'چک جدید',
      child: StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final palette = sheetContext.paradisePalette;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'بانک صادرکننده را انتخاب کنید؛ مبلغ و سررسید در مرحلهٔ بعد ثبت می‌شود.',
                style: ParadiseTypography.secondary(palette),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final bank in banks)
                      _sheetOption(
                        sheetContext,
                        label: bank,
                        selected: bank == selected,
                        onTap: () => setSheetState(() => selected = bank),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: ParadiseSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: ParadiseButton(
                      label: 'انصراف',
                      variant: ParadiseButtonVariant.outline,
                      onPressed: () => Navigator.of(sheetContext).pop(),
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.cardGap),
                  Expanded(
                    child: ParadiseButton(
                      label: 'ادامه',
                      onPressed: () => Navigator.of(sheetContext).pop(selected),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    if (picked == null || !mounted) return;
    await Navigator.of(context).push(
      paradisePageRoute(
        (_) => ObligationsPage(
          store: widget.store,
          autoOpenAdd: true,
          initialBankName: picked,
        ),
      ),
    );
    if (mounted) await _load();
  }

  /// One radio-style option row inside a Paradise sheet.
  Widget _sheetOption(
    BuildContext sheetContext, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final palette = sheetContext.paradisePalette;
    return Padding(
      padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: const BorderRadius.all(
              Radius.circular(ParadiseRadii.control),
            ),
            child: Container(
              constraints: const BoxConstraints(minHeight: 52),
              padding: const EdgeInsets.symmetric(
                horizontal: ParadiseSpacing.md,
              ),
              decoration: BoxDecoration(
                color: selected ? palette.brandTint : palette.surface,
                borderRadius: const BorderRadius.all(
                  Radius.circular(ParadiseRadii.control),
                ),
                border: Border.fromBorderSide(
                  BorderSide(
                    color: selected ? palette.primary : palette.border,
                    width: selected ? 1.5 : 1,
                  ),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.fromBorderSide(
                        BorderSide(
                          color:
                              selected ? palette.primary : palette.borderStrong,
                          width: 2,
                        ),
                      ),
                    ),
                    alignment: Alignment.center,
                    child: selected
                        ? Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: palette.primary,
                              shape: BoxShape.circle,
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Text(
                      label,
                      style: ParadiseTypography.body(palette).copyWith(
                        color: palette.textHeading,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the shared reason sheet for one recent transaction
  /// (one-tap reason recording, R-088).
  Future<void> _openReasonSheet(LedgerDocument doc) async {
    final changed = await showTransactionReasonSheet(
      context: context,
      ledger: _ledger,
      doc: doc,
      phase5Store: widget.store,
    );
    if (changed && mounted) await _load();
  }

  /// Assets summary (old R-030), restyled as one grouped card.
  Widget _assetsSummary() {
    final palette = context.paradisePalette;
    return ParadiseCard(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 'other'-kind value is a row too (audit Low, batch
          // 11): the kind rows must sum to the personal-assets
          // part of the hero, so no kind is count-only and a
          // negative kind total is shown, not hidden.
          if (_assets.any((a) => a.kind == 'other'))
            phase5InfoRow(
              'سایر دارایی‌ها',
              _hideBalance
                  ? '••••••'
                  : formatTomanWithUnit(_kindTotalRial('other')),
            ),
          if (_kindTotalRial('gold') != 0)
            phase5InfoRow(
              'طلا',
              _hideBalance
                  ? '••••••'
                  : formatTomanWithUnit(_kindTotalRial('gold')),
            ),
          if (_kindTotalRial('coin') != 0)
            phase5InfoRow(
              'سکه',
              _hideBalance
                  ? '••••••'
                  : formatTomanWithUnit(_kindTotalRial('coin')),
            ),
          if (_kindTotalRial('dollar') != 0)
            phase5InfoRow(
              'دلار',
              _hideBalance
                  ? '••••••'
                  : formatTomanWithUnit(_kindTotalRial('dollar')),
            ),
          if (_kindTotalRial('cash') != 0)
            phase5InfoRow(
              'نقد',
              _hideBalance
                  ? '••••••'
                  : formatTomanWithUnit(_kindTotalRial('cash')),
            ),
          // Counts only (R-348): listings are clients' property,
          // so no summed listing value sits next to the owner's
          // personal-asset totals.
          phase5InfoRow(
            'فایل‌های ملکی',
            '${toFaDigits('${_properties.length}')} فایل (${toFaDigits('${_properties.where((p) => p.status == 'available').length}')} فعال)',
          ),
          phase5InfoRow(
            'معامله‌ها',
            '${toFaDigits('${_deals.length}')} معامله (${toFaDigits('${_deals.where((d) => d.status == 'active').length}')} فعال)',
          ),
          if (_prices == null)
            Padding(
              padding: const EdgeInsets.only(
                top: ParadiseSpacing.sm,
                bottom: ParadiseSpacing.sm,
              ),
              child: Text(
                'قیمت زنده در دسترس نیست؛ ارزش‌ها با قیمت خرید محاسبه شده‌اند.',
                style: ParadiseTypography.caption(palette),
              ),
            ),
        ],
      ),
    );
  }

  /// One latest-deposit/withdrawal row.
  Widget _latestTxRow(String label, int amountRial, int atMillis) {
    final palette = context.paradisePalette;
    final incoming = amountRial >= 0;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: ParadiseSpacing.md,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: incoming ? palette.primarySoft : palette.dangerSoft,
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.control),
              ),
            ),
            alignment: Alignment.center,
            child: Icon(
              incoming
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              size: 18,
              color: incoming ? palette.success : palette.danger,
            ),
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: ParadiseTypography.cardTitle(palette),
                ),
                Text(
                  phase5Date(atMillis),
                  style: ParadiseTypography.secondary(palette),
                ),
              ],
            ),
          ),
          if (_hideBalance)
            Text(
              '••••••',
              style: ParadiseTypography.label(palette).copyWith(
                color: palette.textSecondary,
                fontWeight: FontWeight.w700,
              ),
            )
          else
            ParadiseMoneyText(amountRial: amountRial),
        ],
      ),
    );
  }

  /// One reminder row: bell tile, title + Jalali due date, and
  /// the done checkbox (exact old behaviour, R-167).
  Widget _reminderRow(Reminder reminder) {
    final palette = context.paradisePalette;
    final dark = palette.brightnessIsDark;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        14,
        ParadiseSpacing.xs,
        ParadiseSpacing.sm,
        ParadiseSpacing.xs,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: dark
                  ? const Color(0xFF7A3FA3).withValues(alpha: 0.22)
                  : const Color(0xFFF3E8FB),
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.control),
              ),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.notifications_none_outlined,
              size: 19,
              color: dark
                  ? Color.lerp(
                      const Color(0xFF7A3FA3),
                      Colors.white,
                      0.45,
                    )
                  : const Color(0xFF7A3FA3),
            ),
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  reminder.title,
                  style: ParadiseTypography.cardTitle(palette),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  phase5Date(reminder.dueDateMillis),
                  style: ParadiseTypography.secondary(palette),
                ),
              ],
            ),
          ),
          // Delete (audit F-30): reminders go to trash like
          // every other record, restorable for 30 days.
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 20),
            tooltip: 'حذف یادآوری',
            onPressed: () async {
              await widget.store.deleteReminder(reminder, '');
              await _load();
            },
          ),
          Checkbox(
            value: reminder.done,
            onChanged: (value) async {
              await widget.store.upsertReminder(
                Reminder(
                  id: reminder.id,
                  title: reminder.title,
                  dueDateMillis: reminder.dueDateMillis,
                  done: value ?? false,
                  createdAtMillis: reminder.createdAtMillis,
                ),
              );
              await _load();
            },
          ),
        ],
      ),
    );
  }

  /// Bank label for a dashboard activity row (bank + date is
  /// the prototype's secondary line).
  String _txAccountLabel(LedgerDocument doc) {
    for (final account in _accounts) {
      if (account.id != doc.accountId) continue;
      return bankDisplayName(account.bankName, 'fa');
    }
    return '';
  }

  /// New-reminder sheet: title plus a time choice (tomorrow
  /// 9:00, in three days, next week, or a custom date/time),
  /// saved through the existing reminder flow.
  Future<void> _addReminder() async {
    final titleController = TextEditingController();
    final now = DateTime.now();
    DateTime atNine(DateTime day) => DateTime(day.year, day.month, day.day, 9);
    final options = <({String label, DateTime due})>[
      (
        label: 'فردا، ساعت ۹ صبح',
        due: atNine(now.add(const Duration(days: 1)))
      ),
      (
        label: 'سه روز دیگر',
        due: atNine(now.add(const Duration(days: 3))),
      ),
      (
        label: 'هفتهٔ آینده',
        due: atNine(now.add(const Duration(days: 7))),
      ),
    ];
    var selectedIndex = 0;
    DateTime? customDue;
    bool dirty() =>
        titleController.text.isNotEmpty ||
        selectedIndex != 0 ||
        customDue != null;
    final saved = await showParadiseSheet<({String title, DateTime due})>(
      context: context,
      title: 'یادآوری جدید',
      isDismissible: false,
      enableDrag: false,
      child: StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final palette = sheetContext.paradisePalette;
          final due = customDue ?? options[selectedIndex].due;
          return ParadiseDirtyGuard(
            controllers: [titleController],
            extraDirty: () => selectedIndex != 0 || customDue != null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'زمان یادآوری را انتخاب کنید.',
                  style: ParadiseTypography.secondary(palette),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseTextField(
                  controller: titleController,
                  label: 'عنوان',
                  onChanged: (_) => setSheetState(() {}),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                for (var i = 0; i < options.length; i++)
                  _sheetOption(
                    sheetContext,
                    label: options[i].label,
                    selected: customDue == null && selectedIndex == i,
                    onTap: () => setSheetState(() {
                      selectedIndex = i;
                      customDue = null;
                    }),
                  ),
                _sheetOption(
                  sheetContext,
                  label: customDue == null
                      ? 'زمان دیگر…'
                      : 'زمان دیگر: ${formatDateTimeMillis(customDue!.millisecondsSinceEpoch, 'fa')}',
                  selected: customDue != null,
                  onTap: () async {
                    final pickedDate = await showDatePicker(
                      context: sheetContext,
                      initialDate: due,
                      firstDate: DateTime.now(),
                      lastDate: DateTime.now().add(const Duration(days: 3650)),
                    );
                    if (pickedDate == null || !sheetContext.mounted) return;
                    final pickedTime = await showTimePicker(
                      context: sheetContext,
                      initialTime: TimeOfDay.fromDateTime(due),
                    );
                    if (pickedTime == null || !sheetContext.mounted) return;
                    setSheetState(() {
                      customDue = DateTime(
                        pickedDate.year,
                        pickedDate.month,
                        pickedDate.day,
                        pickedTime.hour,
                        pickedTime.minute,
                      );
                    });
                  },
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: ParadiseButton(
                        label: 'انصراف',
                        variant: ParadiseButtonVariant.outline,
                        onPressed: () => popGuardedForm(
                          sheetContext,
                          dirty: dirty(),
                        ),
                      ),
                    ),
                    const SizedBox(width: ParadiseSpacing.cardGap),
                    Expanded(
                      child: ParadiseButton(
                        label: 'ثبت یادآوری',
                        onPressed: titleController.text.trim().isEmpty
                            ? null
                            : () => Navigator.of(sheetContext).pop((
                                  title: titleController.text.trim(),
                                  due: due,
                                )),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    // The sheet's exit animation still builds the field after
    // the future completes, so the controller is left to the
    // garbage collector like the other dialog controllers.
    if (saved == null || !mounted) return;
    await widget.store.upsertReminder(
      Reminder(
        id: newPhase5Id('rem'),
        title: saved.title,
        dueDateMillis: saved.due.millisecondsSinceEpoch,
        createdAtMillis: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await _load();
  }
}

/// The hero's cumulative 30-day cash-flow chart: smooth income
/// and expense lines with faded fills on an LTR time axis,
/// drag-to-scrub daily values, and legend taps that isolate one
/// series. While [hidden], the chart blurs and shows no values.
class _CashFlowChart extends StatefulWidget {
  const _CashFlowChart({
    required this.days,
    required this.hidden,
  });

  final List<CashFlowDay> days;
  final bool hidden;

  @override
  State<_CashFlowChart> createState() => _CashFlowChartState();
}

class _CashFlowChartState extends State<_CashFlowChart> {
  /// 'income' | 'expense' | null (both shown).
  String? _isolated;

  /// Index into [days] while scrubbing.
  int? _scrubIndex;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final days = widget.days;
    final empty = days.every((d) => d.incomeRial == 0 && d.expenseRial == 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'جریان نقدی ۳۰ روز گذشته',
                style: ParadiseTypography.body(palette).copyWith(
                  color: const Color(0xFFE8F2EC),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            _legendButton(
              palette,
              series: 'income',
              label: 'درآمد',
              color: ParadiseColors.chartIncome,
            ),
            _legendButton(
              palette,
              series: 'expense',
              label: 'هزینه',
              color: ParadiseColors.chartExpense,
            ),
          ],
        ),
        const SizedBox(height: 5),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            void scrubAt(double dx) {
              if (widget.hidden || days.isEmpty) return;
              const padX = 2.0;
              final ratio = ((dx - padX) / math.max(1, width - padX * 2))
                  .clamp(0.0, 1.0)
                  .toDouble();
              final index =
                  days.length == 1 ? 0 : (ratio * (days.length - 1)).round();
              if (index != _scrubIndex) {
                setState(() => _scrubIndex = index);
              }
            }

            final scrub = !widget.hidden &&
                    _scrubIndex != null &&
                    _scrubIndex! < days.length
                ? _scrubIndex
                : null;
            Widget chart = SizedBox(
              height: 112,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey('dashboard-cashflow-chart'),
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (details) => scrubAt(details.localPosition.dx),
                      onHorizontalDragStart: (details) =>
                          scrubAt(details.localPosition.dx),
                      onHorizontalDragUpdate: (details) =>
                          scrubAt(details.localPosition.dx),
                      child: CustomPaint(
                        painter: _CashFlowPainter(
                          days: days,
                          isolated: _isolated,
                          scrubIndex: scrub,
                        ),
                      ),
                    ),
                  ),
                  if (empty)
                    Center(
                      child: Text(
                        'در ۳۰ روز گذشته جریان نقدی ثبت نشده است.',
                        style: ParadiseTypography.caption(palette).copyWith(
                          color: ParadiseColors.mutedOnDark3,
                        ),
                      ),
                    ),
                  if (scrub != null)
                    Positioned(
                      top: 2,
                      left: (days.length == 1
                              ? width / 2
                              : width * scrub / (days.length - 1))
                          .clamp(72.0, math.max(72.0, width - 72))
                          .toDouble(),
                      child: FractionalTranslation(
                        translation: const Offset(-0.5, 0),
                        child: _tooltip(palette, days[scrub]),
                      ),
                    ),
                ],
              ),
            );
            if (widget.hidden) {
              chart = IgnorePointer(
                child: Opacity(
                  opacity: 0.35,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                    child: chart,
                  ),
                ),
              );
            }
            return chart;
          },
        ),
        const SizedBox(height: ParadiseSpacing.hairline),
        _axisLabels(days),
      ],
    );
  }

  Widget _legendButton(
    ParadisePalette palette, {
    required String series,
    required String label,
    required Color color,
  }) {
    final isolated = _isolated == series;
    final dimmed = _isolated != null && !isolated;
    return Semantics(
      button: true,
      selected: isolated,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('flow-legend-$series'),
          onTap: () => setState(() {
            _isolated = isolated ? null : series;
          }),
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.full),
          ),
          child: AnimatedOpacity(
            duration: ParadiseMotion.fast,
            curve: ParadiseMotion.easeOut,
            opacity: dimmed ? 0.4 : 1,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 9),
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration:
                        BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: ParadiseTypography.secondary(palette).copyWith(
                      color: const Color(0xFFA9C4B5),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tooltip(ParadisePalette palette, CashFlowDay day) {
    Widget row(String label, Color color, int amountRial, String series) {
      final dimmed = _isolated != null && _isolated != series;
      return Opacity(
        opacity: dimmed ? 0.4 : 1,
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 7),
            Text(
              label,
              style: ParadiseTypography.secondary(palette).copyWith(
                color: const Color(0xFFCFE2D6),
                fontSize: 12,
              ),
            ),
            const SizedBox(width: ParadiseSpacing.md),
            Text(
              formatCompactToman(amountRial),
              style: ParadiseTypography.secondary(palette).copyWith(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('dashboard-cashflow-tooltip'),
      constraints: const BoxConstraints(minWidth: 138),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xEB07140F),
        borderRadius: const BorderRadius.all(Radius.circular(13)),
        border: Border.fromBorderSide(
          BorderSide(color: Colors.white.withValues(alpha: 0.13)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_jalaliDayLabel(day.dayStartMillis)} · تجمعی',
            style: ParadiseTypography.caption(palette).copyWith(
              color: ParadiseColors.mutedOnDark,
              fontWeight: FontWeight.w700,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 6),
          row('درآمد', ParadiseColors.chartIncome, day.incomeRial, 'income'),
          row(
            'هزینه',
            ParadiseColors.chartExpense,
            day.expenseRial,
            'expense',
          ),
        ],
      ),
    );
  }

  Widget _axisLabels(List<CashFlowDay> days) {
    if (days.isEmpty) return const SizedBox.shrink();
    // Ticks across the window: first day, then every ten days,
    // and today. LTR time axis: oldest at the left, today at
    // the right; each tick is a Jalali day/month label.
    final tickIndexes = <int>{
      0,
      if (days.length > 10) 10,
      if (days.length > 20) 20,
      days.length - 1,
    }.toList()
      ..sort();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final index in tickIndexes)
            Text(
              _jalaliDayLabel(days[index].dayStartMillis),
              style: const TextStyle(
                fontFamily: ParadiseTypography.fontFamily,
                fontSize: 11,
                color: Color(0xFF71887B),
              ),
            ),
        ],
      ),
    );
  }

  /// «۲۳ آذر» for one day of the window.
  String _jalaliDayLabel(int dayStartMillis) {
    final j = jalaliFromMillis(dayStartMillis);
    return '${toFaDigits('${j.jd}')} ${jalaliMonthNamesFa[j.jm - 1]}';
  }
}

/// Cumulative income/expense lines with faded fills, faint
/// grid, end-point halos and an optional scrub guide.
class _CashFlowPainter extends CustomPainter {
  _CashFlowPainter({
    required this.days,
    required this.isolated,
    required this.scrubIndex,
  });

  final List<CashFlowDay> days;
  final String? isolated;
  final int? scrubIndex;

  static const double _padX = 2;
  static const double _top = 12;
  static const double _bottomPad = 14;

  @override
  void paint(Canvas canvas, Size size) {
    if (days.isEmpty || size.width <= 0 || size.height <= 0) return;
    final base = size.height - _bottomPad;
    final maxValue = days.fold<int>(
      0,
      (m, d) => math.max(m, math.max(d.incomeRial, d.expenseRial)),
    );
    final scale = maxValue == 0 ? 1.0 : maxValue * 1.12;
    double x(int i) => days.length == 1
        ? size.width / 2
        : _padX + i / (days.length - 1) * (size.width - _padX * 2);
    double y(int value) => base - value / scale * (base - _top);

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.06)
      ..strokeWidth = 1;
    for (final fraction in [0.25, 0.5, 0.75]) {
      final gy = base - fraction * (base - _top);
      canvas.drawLine(
        Offset(_padX, gy),
        Offset(size.width - _padX, gy),
        gridPaint,
      );
    }
    canvas.drawLine(
      Offset(_padX, base),
      Offset(size.width - _padX, base),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.13)
        ..strokeWidth = 1,
    );

    void series(
      String name,
      int Function(CashFlowDay day) valueOf,
      Color color,
      double fillAlpha,
    ) {
      final opacity = isolated == null || isolated == name ? 1.0 : 0.12;
      final points = [
        for (var i = 0; i < days.length; i++) Offset(x(i), y(valueOf(days[i]))),
      ];
      final line = _smoothPath(points);
      final area = Path.from(line)
        ..lineTo(points.last.dx, base)
        ..lineTo(points.first.dx, base)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: fillAlpha * opacity),
              color.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromLTWH(0, _top, size.width, base - _top)),
      );
      canvas.drawPath(
        line,
        Paint()
          ..color = color.withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      final last = points.last;
      canvas.drawCircle(
        last,
        9,
        Paint()..color = color.withValues(alpha: 0.16 * opacity),
      );
      canvas.drawCircle(
        last,
        4,
        Paint()..color = color.withValues(alpha: opacity),
      );
      canvas.drawCircle(
        last,
        4,
        Paint()
          ..color = ParadiseColors.rateDollarMid.withValues(alpha: opacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    series(
      'expense',
      (d) => d.expenseRial,
      ParadiseColors.chartExpense,
      0.24,
    );
    series(
      'income',
      (d) => d.incomeRial,
      ParadiseColors.chartIncome,
      0.30,
    );

    final scrub = scrubIndex;
    if (scrub != null && scrub >= 0 && scrub < days.length) {
      final day = days[scrub];
      final guideX = x(scrub);
      final guide = Paint()
        ..color = Colors.white.withValues(alpha: 0.35)
        ..strokeWidth = 1;
      const dash = 4.0;
      var gy = _top;
      while (gy < base) {
        canvas.drawLine(
          Offset(guideX, gy),
          Offset(guideX, math.min(gy + dash, base)),
          guide,
        );
        gy += dash * 2;
      }
      void dot(int value, Color color, String name) {
        final opacity = isolated == null || isolated == name ? 1.0 : 0.12;
        final point = Offset(guideX, y(value));
        canvas.drawCircle(
          point,
          4.5,
          Paint()..color = color.withValues(alpha: opacity),
        );
        canvas.drawCircle(
          point,
          4.5,
          Paint()
            ..color = ParadiseColors.rateDollarMid.withValues(alpha: opacity)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }

      dot(day.incomeRial, ParadiseColors.chartIncome, 'income');
      dot(day.expenseRial, ParadiseColors.chartExpense, 'expense');
    }
  }

  Path _smoothPath(List<Offset> points) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    if (points.length == 1) {
      path.lineTo(points.first.dx + 1, points.first.dy);
      return path;
    }
    for (var i = 0; i < points.length - 1; i++) {
      final p0 = points[math.max(0, i - 1)];
      final p1 = points[i];
      final p2 = points[i + 1];
      final p3 = points[math.min(points.length - 1, i + 2)];
      final loY = math.min(p1.dy, p2.dy);
      final hiY = math.max(p1.dy, p2.dy);
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        (p1.dy + (p2.dy - p0.dy) / 6).clamp(loY, hiY).toDouble(),
        p2.dx - (p3.dx - p1.dx) / 6,
        (p2.dy - (p3.dy - p1.dy) / 6).clamp(loY, hiY).toDouble(),
        p2.dx,
        p2.dy,
      );
    }
    return path;
  }

  @override
  bool shouldRepaint(_CashFlowPainter oldDelegate) {
    return oldDelegate.days != days ||
        oldDelegate.isolated != isolated ||
        oldDelegate.scrubIndex != scrubIndex;
  }
}

/// Dark-theme check for palette-driven surfaces.
extension on ParadisePalette {
  bool get brightnessIsDark => background.computeLuminance() < 0.5;
}
