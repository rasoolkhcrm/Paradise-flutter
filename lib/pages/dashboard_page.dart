// Dashboard (old R-030, R-174, R-196, R-203, R-204, R-167).
//
// One summary screen: estimated total wealth in Toman (hero card,
// the ONLY brand-gradient card on the page — old R-204), the latest
// deposit and withdrawal, an assets summary, recent activity, a
// "needs action" card and a "My reminders" card (old R-167).
// Bank accounts are NOT listed here (R-326): they live only in the
// Assets tab with the swipeable bank-card carousel. No asset-value
// trend chart (old R-203: removed entirely).
//
// Data comes from the local ledger (bank accounts + SMS documents)
// and the Phase 5 store (properties, deals, obligations, assets,
// reminders). Everything is local-first; the page works offline.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:paradise/accounting/accounting_models.dart';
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
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/ui/widgets/paradise_glass_icon_button.dart';
import 'package:paradise/ui/widgets/paradise_hero_texture.dart';

/// Dashboard tab of the home shell. [onOpenTab] switches the shell's
/// bottom-navigation tab (for example the needs-action card opens
/// Obligations, the new-file tile opens Properties).
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.store,
    required this.onOpenTab,
    this.scrollToTopSignal,
    this.now,
  });

  final Phase5Store store;
  final void Function(int tabIndex) onOpenTab;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  /// Clock for the badge / needs-action / current-month logic
  /// (screenshot review V2, clock drift): defaults to the real
  /// clock. Tests pass a fixed "today" so the seeded due dates
  /// never shift the goldens when the real day rolls over — the
  /// reminder due the next day used to flip the badge 3→4 at noon
  /// and fail the dashboard goldens. User actions (the add
  /// reminder dialog) still use the real clock.
  final DateTime Function()? now;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final _ledger = LedgerStore(backend: JsonStore());
  final _scroll = ScrollController();
  List<BankAccount> _accounts = [];
  List<LedgerDocument> _documents = [];
  List<PropertyFile> _properties = [];
  List<Deal> _deals = [];
  List<Obligation> _obligations = [];
  List<PersonalAsset> _assets = [];
  List<Reminder> _reminders = [];
  List<JournalEntry> _journal = [];
  int _pendingReasons = 0;
  TgjuPrices? _prices;
  List<TgjuPrices> _priceHistory = [];
  bool _loading = true;

  /// Balance privacy toggle (R-329): the hero's eye button hides
  /// every amount on the hero (total + the two month chips).
  bool _hideBalance = false;

  /// Retrying rate fetch (R-271): owned by this page, cancelled
  /// in dispose so no backoff timer can outlive the page.
  final _ratesRefresher = TgjuPriceRefresher();

  @override
  void initState() {
    super.initState();
    widget.scrollToTopSignal?.addListener(_scrollToTop);
    _load();
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    _ratesRefresher.cancel();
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
    // R-256: record the install moment once and prune historical
    // pending reasons BEFORE counting them. The Dashboard is the
    // first screen at every launch, and it used to count the raw
    // pending list — so the 81 historical entries from v1.1.0's
    // auto-scan were re-pushed to the notification on every launch
    // even though v1.2.0's prune existed (it only ran when the
    // standalone BankAccountsPage opened). Best-effort: a failure
    // here must never block the dashboard.
    try {
      await _ledger.recordInstallMomentIfAbsent();
      await _ledger.pruneHistoricalPendingReasons();
    } catch (_) {
      // The count below is then the unpruned set, as before.
    }
    final accounts = await _ledger.loadAccounts();
    final documents = await _ledger.loadDocuments();
    final properties = await widget.store.loadProperties();
    final deals = await widget.store.loadDeals();
    final obligations = await widget.store.loadObligations();
    final assets = await widget.store.loadAssets();
    final reminders = await widget.store.loadReminders();
    final journal = await widget.store.loadJournal();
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
      _journal = journal;
      _pendingReasons = pending.length;
      _priceHistory = history;
      _loading = false;
    });
    // The dashboard opens at every launch, so it refreshes the
    // persistent notification with the count it just computed
    // (R-244): the lock-screen text stays fresh even when the
    // bank accounts page is never opened.
    unawaited(
      ServiceNotificationRefresher().refresh(
        newTransactionCount: pending.length,
      ),
    );
    // Due-date bell (old R-104, D-032): dues coming up notify once
    // per obligation per day, and the bell below shows the count.
    // Fire-and-forget on purpose: a notification problem must never
    // block the dashboard.
    unawaited(DueAlertService.instance.checkAndNotify(obligations));
    // Live TGJU prices are best-effort (old R-036, R-067): when the
    // fetch fails the dashboard keeps the purchase-price values
    // and the rate card shows the last known price from history,
    // clearly marked offline (R-244). The fetch itself retries
    // with backoff (R-271), and once it settles — fresh rates or
    // the cached last-known ones — the notification is refreshed
    // again with the rate summary, so the lock-screen text
    // carries the daily rates too.
    final prices = await _ratesRefresher.fetch();
    if (prices != null) {
      await recordPriceHistory(prices);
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
        ),
      );
    }
  }

  int get _bankTotalRial => _accounts.fold(0, (sum, a) => sum + a.balanceRial);

  int get _assetsTotalRial {
    var total = 0;
    for (final asset in _assets) {
      total += asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
          asset.purchaseValueRial() ??
          0;
    }
    return total;
  }

  int get _totalWealthRial =>
      _bankTotalRial + _assetsTotalRial + _propertyFilesRial;

  /// Value of the available property files (old R-030): the
  /// total price of files still on the market. Sold, rented and
  /// archived files do not count.
  int get _propertyFilesRial => _properties
      .where((p) => p.status == 'available')
      .fold(0, (sum, p) => sum + (p.totalPriceRial ?? 0));

  /// Total value of the personal assets of one kind (old R-030),
  /// live-priced when possible, else at purchase price.
  int _kindTotalRial(String kind) {
    var total = 0;
    for (final asset in _assets.where((a) => a.kind == kind)) {
      total += asset.currentValueRial(_prices?.priceRialFor(asset.rateKey)) ??
          asset.purchaseValueRial() ??
          0;
    }
    return total;
  }

  List<LedgerDocument> get _transactions {
    final docs = _documents.where((d) => d.kind == 'transaction').toList();
    docs.sort((a, b) => (b.smsDateMillis ?? b.createdAtMillis)
        .compareTo(a.smsDateMillis ?? a.createdAtMillis));
    return docs;
  }

  /// Needs-action items. The pending-reasons item opens the Bank
  /// SMS review page (R-184); the rest are information only and
  /// the card's button opens Obligations.
  List<({String text, bool opensSmsReview})> get _needsAction {
    final items = <({String text, bool opensSmsReview})>[];
    // Pinned clock (see the `now` field): the real clock would
    // let a seeded due date flip this card when the day rolls.
    final now = (widget.now ?? DateTime.now)().millisecondsSinceEpoch;
    if (_pendingReasons > 0) {
      items.add(
        (
          text:
              '${toFaDigits('$_pendingReasons')} تراکنش بانکی در انتظار ثبت دلیل است.',
          opensSmsReview: true,
        ),
      );
    }
    final overdue =
        _obligations.where((o) => !o.isSettled && o.dueDateMillis < now).length;
    if (overdue > 0) {
      items.add(
        (
          text: '${toFaDigits('$overdue')} تعهد سررسیدگذشته دارید.',
          opensSmsReview: false,
        ),
      );
    }
    final dueSoon = _obligations
        .where((o) =>
            !o.isSettled && o.dueWithin(7, now) && o.dueDateMillis >= now)
        .length;
    if (dueSoon > 0) {
      items.add(
        (
          text: '${toFaDigits('$dueSoon')} تعهد در ۷ روز آینده سررسید می‌شود.',
          opensSmsReview: false,
        ),
      );
    }
    final dueReminders =
        _reminders.where((r) => !r.done && r.dueDateMillis <= now).length;
    if (dueReminders > 0) {
      items.add(
        (
          text: '${toFaDigits('$dueReminders')} یادآوری سررسیده دارید.',
          opensSmsReview: false,
        ),
      );
    }
    final incompleteDeals = _deals.where((d) => d.status == 'active').length;
    if (incompleteDeals > 0) {
      items.add(
        (
          text: '${toFaDigits('$incompleteDeals')} معاملهٔ ناتمام دارید.',
          opensSmsReview: false,
        ),
      );
    }
    return items;
  }

  /// Opens the Bank SMS review page on the needs-review view
  /// (R-184) — the same route the notification deep-link (R-244)
  /// uses.
  void _openSmsReview() {
    Navigator.of(context).push(
      paradisePageRoute(
        (_) => BankSmsPage(phase5Store: widget.store, initialTab: 0),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      // Skeleton mirroring the real layout (hero, one card, list
      // rows) instead of a bare spinner on a blank screen.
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
    // Own transfers are neither income nor expense (R-010, R-118),
    // so the latest deposit/withdrawal skip them.
    final latestIn =
        txs.where((d) => d.amountRial > 0 && !d.isOwnTransfer).firstOrNull;
    final latestOut =
        txs.where((d) => d.amountRial < 0 && !d.isOwnTransfer).firstOrNull;
    final needsAction = _needsAction;
    // Hero chips (old R-196): income and expense of the CURRENT
    // Jalali month, from the journal/ledger — transfers excluded
    // (they are neither income nor expense).
    final pinnedNow = (widget.now ?? DateTime.now)();
    final nowJalali = jalaliFromMillis(pinnedNow.millisecondsSinceEpoch);
    final monthRange = jalaliMonthRange(nowJalali.jy, nowJalali.jm);
    final monthFlow = cashFlowReport(
      _journal,
      monthRange.startMillis,
      monthRange.endMillis,
    );
    final dueCount = dueBadgeCount(
      _obligations,
      _reminders,
      pinnedNow.millisecondsSinceEpoch,
    );
    final upcomingReminders = _reminders.where((r) => !r.done).toList()
      ..sort((a, b) => a.dueDateMillis.compareTo(b.dueDateMillis));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        controller: _scroll,
        padding: ParadiseSafeZone.pageInsets(context),
        children: [
          // Bell (old R-104, old R-154, D-032; old R-167): dues
          // coming up. The badge counts obligations needing an
          // alert (cheques 3 days, others 7 days, overdue always)
          // PLUS due reminders. Tapping opens the Obligations tab.
          Row(
            children: [
              Text(
                'داشبورد',
                style: ParadiseTypography.title(context.paradisePalette),
              ),
              const Spacer(),
              Stack(
                clipBehavior: Clip.none,
                children: [
                  ParadiseIconButton(
                    icon: dueCount > 0
                        ? Icons.notifications
                        : Icons.notifications_outlined,
                    tooltip: 'سررسیدها',
                    onPressed: () => widget.onOpenTab(3),
                  ),
                  PositionedDirectional(
                    top: ParadiseSpacing.hairline,
                    end: ParadiseSpacing.hairline,
                    child: ParadiseBadge(
                      count: dueCount,
                      semanticLabel: 'سررسیدها',
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          // Hero: estimated total wealth (old R-196, R-204). The only
          // brand-gradient card on the page. The total counts up
          // over 400 ms (never while loading — the skeleton covers
          // loading); the captions are pure white, not white 70%.
          ParadiseStaggeredEntrance(
            index: 0,
            child: ParadiseHeroCard(
              child: Stack(
                children: [
                  const ParadiseHeroTexture(),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'مجموع دارایی (تخمینی)',
                              style: ParadiseTypography.caption(
                                context.paradisePalette,
                              ).copyWith(color: Colors.white),
                            ),
                          ),
                          // Balance privacy eye (R-329): hides the
                          // hero's amounts; a small glass disc so it
                          // reads on the gradient.
                          ParadiseGlassIconButton(
                            icon: _hideBalance
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            tooltip: _hideBalance
                                ? 'نمایش مبالغ'
                                : 'پنهان‌کردن مبالغ',
                            semanticLabel: 'نمایش یا پنهان‌کردن مبالغ',
                            onTap: () => setState(
                              () => _hideBalance = !_hideBalance,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: ParadiseSpacing.sm),
                      if (_hideBalance)
                        Text(
                          '••••••',
                          style: ParadiseTypography.display(
                            context.paradisePalette,
                          ).copyWith(color: Colors.white),
                          maxLines: 1,
                        )
                      else
                        ParadiseCountUpMoney(
                          amountRial: _totalWealthRial,
                          style: ParadiseTypography.display(
                            context.paradisePalette,
                          ).copyWith(color: Colors.white),
                          withUnit: true,
                        ),
                      const SizedBox(height: ParadiseSpacing.md),
                      Row(
                        children: [
                          _heroChip('درآمد این ماه', monthFlow.incomeRial),
                          const SizedBox(width: ParadiseSpacing.sm),
                          _heroChip('هزینهٔ این ماه', monthFlow.expenseRial),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: ParadiseSpacing.section),
          // Needs-action comes BEFORE quick actions (old R-174):
          // what needs the owner's attention outranks shortcuts.
          // R-329: ONE slim gold banner — the message rows inside a
          // single soft-gold container with ONE pine CTA ("act in
          // one touch"), not a stack of cards.
          if (needsAction.isNotEmpty) ...[
            _needsActionBlock(needsAction),
            const SizedBox(height: ParadiseSpacing.xs),
          ],
          // Quick-access actions: new deal, new file, scan SMS and
          // a new reminder — four flat tinted tiles (R-329), no
          // card chrome. New deal opens the Deals page; «ثبت چک
          // جدید» (R-331, replaces the confusing «اسکن پیامک» —
          // the owner asked for a different action here) opens
          // the Obligations page with the new-cheque dialog already
          // open; new file opens the Properties tab; the
          // reminder tile opens the reminder dialog.
          ParadiseStaggeredEntrance(
            index: 1,
            child: Row(
              children: [
                _quickAction(
                  icon: Icons.handshake_outlined,
                  label: 'معامله جدید',
                  tone: ParadiseTileTone.primary,
                  onPressed: () {
                    Navigator.of(context).push(
                      paradisePageRoute(
                        (_) => DealsPage(store: widget.store),
                      ),
                    );
                  },
                ),
                const SizedBox(width: ParadiseSpacing.cardGap),
                _quickAction(
                  icon: Icons.receipt_outlined,
                  label: 'ثبت چک جدید',
                  tone: ParadiseTileTone.gold,
                  onPressed: () {
                    Navigator.of(context).push(
                      paradisePageRoute(
                        (_) => ObligationsPage(
                          store: widget.store,
                          autoOpenAdd: true,
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(width: ParadiseSpacing.cardGap),
                _quickAction(
                  icon: Icons.folder_outlined,
                  label: 'فایل جدید',
                  tone: ParadiseTileTone.primary,
                  onPressed: () => widget.onOpenTab(2),
                ),
                const SizedBox(width: ParadiseSpacing.cardGap),
                _quickAction(
                  icon: Icons.alarm_add_outlined,
                  label: 'یادآوری',
                  tone: ParadiseTileTone.gold,
                  onPressed: () => _addReminder(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.section),
          // Weekly cashflow (R-329): twin bars per day, in and out,
          // from the ledger's transactions — one glance instead of
          // "latest deposit/withdrawal" arithmetic.
          const ParadiseSectionHeader(title: 'جریان نقد این هفته'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'واریز و برداشت ۷ روز اخیر',
                        style: ParadiseTypography.caption(
                          context.paradisePalette,
                        ),
                      ),
                    ),
                    _chartLegend(
                      color: ParadiseColors.pine500,
                      label: 'درآمد',
                    ),
                    const SizedBox(width: ParadiseSpacing.md),
                    _chartLegend(
                      color:
                          context.paradisePalette.danger.withValues(alpha: 0.8),
                      label: 'هزینه',
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                ParadiseCashflowBars(days: _cashflowDays(pinnedNow)),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.section),
          const ParadiseSectionHeader(title: 'آخرین تراکنش‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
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
                child: const Text('هنوز تراکنشی ثبت نشده است.'),
              ),
          ]),
          const SizedBox(height: ParadiseSpacing.section),
          const ParadiseSectionHeader(title: 'خلاصهٔ دارایی‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                phase5InfoRow(
                  'ملک شخصی',
                  toFaDigits(
                      '${_assets.where((a) => a.kind == 'other').length} مورد'),
                ),
                // Per-kind lines (old R-030): gold, coins and
                // currency are broken out instead of one total.
                if (_kindTotalRial('gold') > 0)
                  phase5InfoRow(
                    'طلا',
                    formatTomanWithUnit(_kindTotalRial('gold')),
                  ),
                if (_kindTotalRial('coin') > 0)
                  phase5InfoRow(
                    'سکه',
                    formatTomanWithUnit(_kindTotalRial('coin')),
                  ),
                if (_kindTotalRial('dollar') > 0)
                  phase5InfoRow(
                    'دلار',
                    formatTomanWithUnit(_kindTotalRial('dollar')),
                  ),
                if (_kindTotalRial('cash') > 0)
                  phase5InfoRow(
                    'نقد',
                    formatTomanWithUnit(_kindTotalRial('cash')),
                  ),
                phase5InfoRow(
                  'فایل‌های ملکی',
                  _propertyFilesRial > 0
                      ? '${toFaDigits('${_properties.length}')} فایل (${toFaDigits('${_properties.where((p) => p.status == 'available').length}')} فعال) · ${formatTomanWithUnit(_propertyFilesRial)}'
                      : '${toFaDigits('${_properties.length}')} فایل (${toFaDigits('${_properties.where((p) => p.status == 'available').length}')} فعال)',
                ),
                phase5InfoRow(
                  'معامله‌ها',
                  '${toFaDigits('${_deals.length}')} معامله (${toFaDigits('${_deals.where((d) => d.status == 'active').length}')} فعال)',
                ),
                if (_prices == null)
                  Padding(
                    padding: const EdgeInsets.only(top: ParadiseSpacing.sm),
                    child: Text(
                      'قیمت زنده در دسترس نیست؛ ارزش‌ها با قیمت خرید محاسبه شده‌اند.',
                      style:
                          ParadiseTypography.caption(context.paradisePalette),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.section),
          // Daily-rate summary (R-244): dollar and gold as a
          // compact card with real-history sparklines, replacing
          // the one-line TGJU caption that used to sit inside the
          // assets summary. Offline it shows the last known price
          // from history, clearly marked.
          const ParadiseSectionHeader(title: 'نرخ روز'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseStaggeredEntrance(
            index: 0,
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
          const SizedBox(height: ParadiseSpacing.sm),
          if (txs.isEmpty)
            const ParadiseEmptyState(
              icon: Icons.receipt_long,
              title: 'فعالیت اخیری نیست.',
            )
          else
            ParadiseStaggeredEntrance(
              index: 0,
              // R-329: one grouped surface — the rows sit inside a
              // single ListGroup separated by hairlines, not a
              // stack of cards.
              child: ParadiseListGroup(
                children: [
                  for (final doc in txs.take(5))
                    ParadiseTransactionRow(
                      doc: doc,
                      accountLabel: _txAccountLabel(doc),
                      locale: 'fa',
                      framed: false,
                    ),
                ],
              ),
            ),
          const SizedBox(height: ParadiseSpacing.section),
          // My reminders (old R-167): create + upcoming list, as a
          // grouped surface with gold bell tiles (R-329).
          const ParadiseSectionHeader(title: 'یادآوری‌های من'),
          const SizedBox(height: ParadiseSpacing.sm),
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
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseButton(
              label: 'یادآوری جدید',
              icon: Icons.add,
              variant: ParadiseButtonVariant.secondary,
              fullWidth: true,
              onPressed: () => _addReminder(context),
            ),
          ],
        ],
      ),
    );
  }

  /// The needs-action block (R-329): ONE soft-gold container —
  /// each message row tappable for its own target (the
  /// pending-reasons row opens the Bank SMS review page, R-184;
  /// the others open the Obligations tab) — with ONE pine CTA
  /// for the most urgent action at the bottom.
  Widget _needsActionBlock(
    List<({String text, bool opensSmsReview})> items,
  ) {
    final palette = context.paradisePalette;
    final urgent =
        items.firstWhere((i) => i.opensSmsReview, orElse: () => items.first);
    return Container(
      decoration: BoxDecoration(
        color: palette.warningSoft.withValues(alpha: 0.7),
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.inner),
        ),
        border: Border.fromBorderSide(
          BorderSide(
            color: ParadiseColors.gold500.withValues(alpha: 0.30),
          ),
        ),
      ),
      child: Column(
        children: [
          for (final item in items)
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: item.opensSmsReview
                    ? _openSmsReview
                    : () => widget.onOpenTab(3),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    ParadiseSpacing.md,
                    ParadiseSpacing.sm,
                    ParadiseSpacing.md,
                    ParadiseSpacing.sm,
                  ),
                  child: Row(
                    children: [
                      const ParadiseIconTile(
                        icon: Icons.warning_amber_outlined,
                        tone: ParadiseTileTone.warning,
                        size: 32,
                      ),
                      const SizedBox(width: ParadiseSpacing.md),
                      Expanded(
                        child: Text(
                          item.text,
                          style: ParadiseTypography.label(palette).copyWith(
                            fontWeight: FontWeight.w700,
                            color: palette.textHeading,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              ParadiseSpacing.md,
              ParadiseSpacing.xs,
              ParadiseSpacing.md,
              ParadiseSpacing.sm,
            ),
            child: Row(
              children: [
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: ParadiseSpacing.md,
                    vertical: ParadiseSpacing.xs + 2,
                  ),
                  decoration: BoxDecoration(
                    color: palette.primary,
                    borderRadius: const BorderRadius.all(
                      Radius.circular(ParadiseRadii.full),
                    ),
                  ),
                  child: InkWell(
                    onTap: urgent.opensSmsReview
                        ? _openSmsReview
                        : () => widget.onOpenTab(3),
                    child: Text(
                      urgent.opensSmsReview ? 'ثبت دلیل' : 'مشاهدهٔ تعهدات',
                      style: ParadiseTypography.label(palette).copyWith(
                        color: palette.onPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// One quick-action tile (R-329): a flat tinted icon tile over a
  /// one-line label, no card chrome — the whole tile is the tap
  /// target, sizes 56 with a hairline ring like the reference.
  Widget _quickAction({
    required IconData icon,
    required String label,
    required ParadiseTileTone tone,
    required VoidCallback onPressed,
  }) {
    final palette = context.paradisePalette;
    return Expanded(
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(ParadiseRadii.inner),
        child: Column(
          children: [
            Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tone == ParadiseTileTone.gold
                    ? palette.goldSoft
                    : palette.primarySoft,
                borderRadius: BorderRadius.circular(ParadiseRadii.inner),
                border: Border.fromBorderSide(
                  BorderSide(color: palette.border),
                ),
              ),
              child: Icon(
                icon,
                size: ParadiseIconSizes.lg,
                color: tone == ParadiseTileTone.gold
                    ? palette.gold
                    : palette.primary,
              ),
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              label,
              style: ParadiseTypography.label(palette).copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  /// One legend dot + label for the cashflow card.
  Widget _chartLegend({required Color color, required String label}) {
    final palette = context.paradisePalette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: ParadiseSpacing.xs),
        Text(
          label,
          style: ParadiseTypography.caption(palette),
        ),
      ],
    );
  }

  /// The last seven days of ledger transactions as twin-bar
  /// cashflow data (R-329): money in / money out per day,
  /// transfers and rejected rows excluded (they are neither
  /// income nor expense). Day labels are the Persian weekday
  /// initials, oldest first.
  List<ParadiseCashflowDay> _cashflowDays(DateTime now) {
    const initials = ['ش', 'ی', 'د', 'س', 'چ', 'پ', 'ج'];
    final txs =
        _transactions.where((d) => !d.isOwnTransfer && !d.rejected).toList();
    final days = <ParadiseCashflowDay>[];
    final today = DateTime(now.year, now.month, now.day);
    for (var back = 6; back >= 0; back--) {
      final day = today.subtract(Duration(days: back));
      final next = day.add(const Duration(days: 1));
      var income = 0;
      var expense = 0;
      for (final tx in txs) {
        final at = DateTime.fromMillisecondsSinceEpoch(
          tx.smsDateMillis ?? tx.createdAtMillis,
        );
        if (at.isBefore(day) || at.isAfter(next)) continue;
        if (tx.amountRial > 0) {
          income += tx.amountRial;
        } else if (tx.amountRial < 0) {
          expense += -tx.amountRial;
        }
      }
      days.add(
        ParadiseCashflowDay(
          label: initials[day.weekday % 7],
          incomeRial: income,
          expenseRial: expense,
        ),
      );
    }
    return days;
  }

  /// One latest-deposit/withdrawal row for the summary group
  /// (R-329: a grouped row, not a card): gold/pine direction tile,
  /// label + Jalali date, signed amount.
  Widget _latestTxRow(String label, int amountRial, int atMillis) {
    final palette = context.paradisePalette;
    final incoming = amountRial >= 0;
    return Padding(
      padding: const EdgeInsets.all(ParadiseSpacing.md),
      child: Row(
        children: [
          ParadiseIconTile(
            icon:
                incoming ? Icons.south_west_rounded : Icons.north_east_rounded,
            tone: incoming ? ParadiseTileTone.success : ParadiseTileTone.danger,
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: ParadiseTypography.label(palette).copyWith(
                    fontWeight: FontWeight.w800,
                    color: palette.textHeading,
                  ),
                ),
                Text(
                  phase5Date(atMillis),
                  style: ParadiseTypography.caption(palette),
                ),
              ],
            ),
          ),
          ParadiseMoneyText(amountRial: amountRial),
        ],
      ),
    );
  }

  /// One reminder row inside the reminders group (R-329): gold
  /// bell tile, title + Jalali due date, and the done checkbox —
  /// the checkbox keeps the exact old behavior (R-167).
  Widget _reminderRow(Reminder reminder) {
    final palette = context.paradisePalette;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        ParadiseSpacing.md,
        ParadiseSpacing.xs,
        ParadiseSpacing.md,
        ParadiseSpacing.xs,
      ),
      child: Row(
        children: [
          const ParadiseIconTile(
            icon: Icons.notifications_outlined,
            tone: ParadiseTileTone.gold,
            size: 36,
          ),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Text(
              reminder.title,
              style: ParadiseTypography.label(palette).copyWith(
                fontWeight: FontWeight.w700,
                color: palette.textHeading,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            phase5Date(reminder.dueDateMillis),
            style: ParadiseTypography.caption(palette),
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

  /// Bank + masked-number label for a dashboard activity row, so
  /// the row says which account the money moved on (same label as
  /// the Bank Accounts unified list). Empty when the account is
  /// gone, so the row simply shows no account line.
  String _txAccountLabel(LedgerDocument doc) {
    for (final account in _accounts) {
      if (account.id != doc.accountId) {
        continue;
      }
      final number = account.cardNumber.isNotEmpty
          ? account.cardNumber
          : account.accountNumber;
      final masked = maskNumber(number, 'fa');
      final name = bankDisplayName(account.bankName, 'fa');
      if (name.isEmpty) {
        return masked;
      }
      if (masked.isEmpty) {
        return name;
      }
      return '$name • $masked';
    }
    return '';
  }

  Widget _heroChip(String label, int amountRial) {
    final palette = context.paradisePalette;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(ParadiseSpacing.sm),
        decoration: BoxDecoration(
          // Translucent white scrim on the hero gradient; the
          // text on top stays pure white (AA on the gradient).
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.inner),
          ),
          border: Border.fromBorderSide(
            BorderSide(color: Colors.white.withValues(alpha: 0.10)),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  // The reference's diagonal direction arrows.
                  label.contains('هزینه')
                      ? Icons.north_east_rounded
                      : Icons.south_west_rounded,
                  size: ParadiseIconSizes.sm,
                  color: label.contains('هزینه')
                      ? const Color(0xFFFCA5A5)
                      : const Color(0xFF6EE7B7),
                ),
                const SizedBox(width: ParadiseSpacing.xs),
                Text(
                  label,
                  style: ParadiseTypography.caption(
                    palette,
                  ).copyWith(color: Colors.white),
                ),
              ],
            ),
            const SizedBox(height: ParadiseSpacing.xs),
            // The chips count up with the hero total; CountUpMoney
            // (unlike BalanceText, which forces the body text
            // colour) keeps the passed white style, so the value
            // stays readable on the gradient. No unit here: the
            // hero total above already shows تومان. The privacy
            // toggle hides the amounts (R-329).
            _hideBalance
                ? Text(
                    '••••',
                    style: ParadiseTypography.body(
                      palette,
                    ).copyWith(
                        color: Colors.white, fontWeight: FontWeight.w800),
                  )
                : ParadiseCountUpMoney(
                    amountRial: amountRial,
                    style: ParadiseTypography.body(
                      palette,
                    ).copyWith(
                        color: Colors.white, fontWeight: FontWeight.w700),
                    withUnit: false,
                  ),
          ],
        ),
      ),
    );
  }

  Future<void> _addReminder(BuildContext context) async {
    final titleController = TextEditingController();
    DateTime due = DateTime.now().add(const Duration(days: 1));
    final saved = await showParadiseDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDialog(
          title: 'یادآوری جدید',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ParadiseTextField(
                controller: titleController,
                label: 'عنوان',
              ),
              const SizedBox(height: ParadiseSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'سررسید: ${phase5Date(due.millisecondsSinceEpoch)}',
                      style: ParadiseTypography.body(
                        context.paradisePalette,
                      ),
                    ),
                  ),
                  ParadiseTextButton(
                    label: 'تغییر',
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: due,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(
                          const Duration(days: 3650),
                        ),
                      );
                      if (picked != null) {
                        setDialogState(() => due = picked);
                      }
                    },
                  ),
                ],
              ),
            ],
          ),
          actions: [
            ParadiseButton(
              label: 'انصراف',
              variant: ParadiseButtonVariant.secondary,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            ParadiseButton(
              label: 'ذخیره',
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
      ),
    );
    if (saved == true && titleController.text.trim().isNotEmpty) {
      await widget.store.upsertReminder(
        Reminder(
          id: newPhase5Id('rem'),
          title: titleController.text.trim(),
          dueDateMillis: due.millisecondsSinceEpoch,
          createdAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await _load();
    }
  }
}
