// Home shell (old R-201, R-205): bottom navigation with FIVE tabs
// — Home / Assets / Files / Obligations / More. Property files
// live ONLY in the Files tab (old R-205). The bank accounts page
// stays reachable from the Assets tab. The active tab's label is
// highlighted as well as its icon (old R-212).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/ui/paradise_ui.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    this.openBankSmsReview = false,
    this.openTarget,
    this.openTargetNonce = 0,
    this.now,
    this.onTargetConsumed,
  });

  /// Called once the shell has honoured [openTarget] (audit
  /// F-35): the app root clears the target, so a later unlock
  /// (which remounts this shell) does not reopen the page.
  final VoidCallback? onTargetConsumed;

  /// True when this launch came from a notification tap (R-244):
  /// open the Bank SMS review page on top of the shell instead
  /// of landing on the home tab. Kept for the R-244 tests;
  /// [openTarget] is the general form (R-345).
  final bool openBankSmsReview;

  /// Notification deep-link target (R-345): 'bank_sms' opens the
  /// Bank SMS review page («مشاهده»); 'add_reason' opens it with
  /// the reason sheet for the newest pending transaction already
  /// up (notification body / «ثبت دلیل»). Null on a normal
  /// launch. The shell mounts only after the permission gate
  /// and PIN unlock, so the target never bypasses either.
  final String? openTarget;

  /// Increments per notification tap, so a repeated tap on the
  /// same target while the app is running navigates again.
  final int openTargetNonce;

  /// Clock for the due badge and the dashboard tab (screenshot
  /// review V2, clock drift): defaults to the real clock. Tests
  /// pass a fixed "today" so the seeded due dates never shift
  /// the goldens when the real day rolls over.
  final DateTime Function()? now;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _index = 0;

  /// Standard Android back model (R-365): back on a main tab
  /// other than Home goes Home; back on Home asks once
  /// («برای خروج دوباره بک بزن») and a second press inside
  /// [exitWindow] exits. Sub-pages, dialogs and sheets are
  /// routes above this shell, so their back closes them first
  /// and never reaches here.
  static const Duration exitWindow = Duration(seconds: 2);
  DateTime? _lastHomeBackAt;

  void _onBackPressed() {
    if (_index != 0) {
      _lastHomeBackAt = null;
      _setIndex(0);
      return;
    }
    final now = (widget.now ?? DateTime.now)();
    final last = _lastHomeBackAt;
    if (last != null && now.difference(last) <= exitWindow) {
      _lastHomeBackAt = null;
      SystemNavigator.pop();
      return;
    }
    _lastHomeBackAt = now;
    showParadiseSnackBar(context, 'برای خروج دوباره بک بزن',
        duration: exitWindow);
  }

  /// Assets section the shell asks for (R-332: the dashboard
  /// rate card's «جزئیات» lands on personal assets).
  int _assetsTab = 0;

  /// Scroll-to-top signal (R-212f): bumped whenever a bottom-nav
  /// tab is tapped; every tab page listens and scrolls its own
  /// list to the top, keeping the other tabs' positions.
  final _scrollToTopSignal = ValueNotifier<int>(0);

  /// Fades the content on a tab change; the single IndexedStack
  /// below stays mounted so no tab ever loses its state.
  late final AnimationController _tabFade = AnimationController(
    vsync: this,
    duration: ParadiseMotion.standard,
    value: 1,
  );

  /// Obligations needing an alert (old R-104, D-032), shown as
  /// the badge on the Obligations tab. 0 hides the badge.
  int _dueBadgeCount = 0;

  /// The one shared Phase 5 store. Every local Phase 5 write flows
  /// through it, and the sync hook (R-017, D-029) enqueues each
  /// change into the shared durable outbox and notifies the upload
  /// scheduler, so the change uploads automatically when online
  /// and waits in the queue when offline.
  late final Phase5Store _store = Phase5Store(
    JsonStore(),
    onSyncEnqueue: (entry) {
      PersistentOutbox.instance.upsert(entry);
      SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
    },
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshDueBadge();
    final target =
        widget.openTarget ?? (widget.openBankSmsReview ? 'bank_sms' : null);
    if (target != null) {
      // Notification tap (R-244, R-345): open the target page
      // once the first frame is up, on top of the shell, so Back
      // returns to the home tab. The PIN and permission gate
      // already ran before this widget mounted.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _openNotificationTarget(target);
      });
    }
  }

  @override
  void didUpdateWidget(HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Warm tap (R-345): the app was already running (and already
    // unlocked — the shell is mounted) when the owner tapped the
    // notification again.
    if (widget.openTarget != null &&
        widget.openTargetNonce != oldWidget.openTargetNonce) {
      _openNotificationTarget(widget.openTarget!);
    }
  }

  void _openNotificationTarget(String target) {
    // Deep-link by kind (F-35): due alerts land on the
    // Obligations tab, sync problems on More (settings /
    // diagnostics), transaction alerts on Bank SMS.
    switch (target) {
      case 'obligations':
        _setIndex(3);
      case 'sync':
        _setIndex(4);
      default:
        Navigator.of(context).push(
          paradisePageRoute(
            (_) => BankSmsPage(
              phase5Store: _store,
              autoOpenReasonForNewestPending: target == 'add_reason',
            ),
          ),
        );
    }
    widget.onTargetConsumed?.call();
  }

  Future<void> _refreshDueBadge() async {
    final obligations = await _store.loadObligations();
    final reminders = await _store.loadReminders();
    if (!mounted) return;
    setState(() {
      // The badge counts obligation alerts plus due reminders
      // (old R-167), not obligations alone. Pinned clock (see
      // the `now` field): the real clock would let a seeded due
      // date flip the badge when the day rolls.
      _dueBadgeCount = dueBadgeCount(
        obligations,
        reminders,
        (widget.now ?? DateTime.now)().millisecondsSinceEpoch,
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The due bell badge (old R-104, R-148) must stay live while
    // the app sits on another tab: a due that becomes due while
    // the app is in the background only shows after the owner
    // returns, so refresh the badge every time the app comes back
    // to the foreground.
    if (state == AppLifecycleState.resumed) {
      _refreshDueBadge();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollToTopSignal.dispose();
    _tabFade.dispose();
    super.dispose();
  }

  void _setIndex(int index) {
    if (index == _index) {
      // Re-tapping the current tab scrolls it to the top (R-212f).
      _scrollToTopSignal.value++;
      return;
    }
    setState(() => _index = index);
    // The newly shown tab opens scrolled to the top (R-212f).
    _scrollToTopSignal.value++;
    // A short fade on the tab change (the old IndexedStack
    // switched instantly). Skipped entirely when animations are
    // disabled.
    if (paradiseAnimationsEnabled(context)) {
      _tabFade.forward(from: 0);
    }
    _refreshDueBadge();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      DashboardPage(
        store: _store,
        onOpenTab: _setIndex,
        onOpenRateDetails: () {
          setState(() => _assetsTab = 1);
          _setIndex(1);
        },
        scrollToTopSignal: _scrollToTopSignal,
        now: widget.now,
        active: _index == 0,
      ),
      AssetsPage(
        store: _store,
        scrollToTopSignal: _scrollToTopSignal,
        initialTab: _assetsTab,
        now: widget.now,
      ),
      PropertiesPage(store: _store, scrollToTopSignal: _scrollToTopSignal),
      ObligationsPage(
        store: _store,
        scrollToTopSignal: _scrollToTopSignal,
        now: widget.now,
      ),
      MorePage(store: _store, scrollToTopSignal: _scrollToTopSignal),
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBackPressed();
      },
      child: Scaffold(
        // The tab change fades instead of snapping (the old
        // IndexedStack switched instantly); the stack itself stays
        // mounted, so every tab keeps its state and scroll position.
        body: FadeTransition(
          opacity: _tabFade,
          child: IndexedStack(index: _index, children: pages),
        ),
        bottomNavigationBar: ParadiseBottomNav(
          currentIndex: _index,
          onTap: _setIndex,
          items: [
            const ParadiseBottomNavItem(
              label: 'خانه',
              icon: Icons.home_outlined,
              activeIcon: Icons.home,
            ),
            const ParadiseBottomNavItem(
              label: 'دارایی‌ها',
              icon: Icons.account_balance_wallet_outlined,
              activeIcon: Icons.account_balance_wallet,
            ),
            const ParadiseBottomNavItem(
              label: 'فایل‌ها',
              icon: Icons.folder_outlined,
              activeIcon: Icons.folder,
            ),
            ParadiseBottomNavItem(
              label: 'تعهدات',
              icon: Icons.receipt_long_outlined,
              activeIcon: Icons.receipt_long,
              badgeCount: _dueBadgeCount,
            ),
            const ParadiseBottomNavItem(
              label: 'بیشتر',
              icon: Icons.more_horiz,
              activeIcon: Icons.more_horiz,
            ),
          ],
        ),
      ),
    );
  }
}
