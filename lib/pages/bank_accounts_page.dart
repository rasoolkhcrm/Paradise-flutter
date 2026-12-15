// Bank Accounts page — Paradise UI rewrite of Locket SMS Engine v0.15.0
// `bank_accounts_page.dart`.
//
// SOURCE: Locket SMS Engine v0.15.0, `dart/accounting/bank_accounts_page.dart`.
// LOGIC KEPT: accounts are created only through SMS detection (R-033);
// the balance on each card is the ledger sum for that account (R-032);
// bank cards on top as an RTL swipe pager; the unified transaction list
// underneath, newest first, only kind == 'transaction' documents
// (R-149); on Android with SMS
// permission the inbox is re-scanned when the page opens
// (`_rescanInbox`) so SMS received while the app was closed are
// picked up, live listening is app-wide (started after the
// PIN unlock, see lib/sms/foreground_sms_listener.dart — this
// page only observes its change signal and reloads), and
// `_reconcileBalances` (R-144) corrects stale stored balances from
// each account's newest balance-stating SMS, re-parsed with the
// current parser; tapping a transaction row opens the reason sheet
// (R-088/R-118) and the reason is shown on the row (R-088).
//
// CONFIRM-FIRST DISCOVERY (R-246, D-046): the re-scan sweeps the
// inbox down to the durable checkpoint (R-123) and detects the bank
// from each message BODY alone — the sender is never a filter and
// never required. When a real bank transaction arrives for an
// account that does not exist yet, NO account is created: the
// message is recorded as a discovered candidate (see
// lib/sms/account_discovery.dart) and shown on the discovery
// review page, where the owner picks which accounts to add. Only
// a confirmed account is created, with its stored transactions
// applied then. This replaces automatic creation (old R-029,
// D-016): v1.1.0 created every discovered account by itself, which
// the owner did not want. The sender is recorded as a discovered
// sender only when an account is confirmed, but the
// monitored-senders list is only a cache for live listening, never
// a gate. OTP and advertising messages never create an account, a
// candidate, or a transaction.
//
// WHAT CHANGED:
// - UI rewrite: ONLY Paradise widgets/theme (ParadiseCard,
//   ParadiseBankCard, ParadiseTransactionRow, ParadiseMoneyText,
//   ParadiseSectionHeader, ParadiseBanner, ParadiseEmptyState,
//   ParadisePrimaryButton, ParadiseSkeletonList, paradiseLightTheme
//   palette R-207). No LocketCard or any Locket design-system widget.
//   Persian RTL, Vazirmatn font via the theme, no blue anywhere;
//   money in = green, money out = red, pending = amber.
// - MONEY RULE (binding): the app STORES Rial and DISPLAYS Toman.
//   Every money value shown — balances, transaction amounts — goes
//   through formatToman / ParadiseMoneyText / ParadiseBankCard, which
//   convert Rial to whole Toman truncating toward zero with Persian
//   digits. No raw Rial number is ever displayed as money and no
//   division happens in this file. Sanity check: a Mellat balance of
//   20,221,016,250 Rial displays as 2,022,101,625 Toman; a withdrawal
//   of 3,000,000,700 Rial displays as 300,000,070 Toman.
// - Ledger symbols use the Rial rename map: amountRial, balanceRial,
//   statedBalanceRial, lowBalanceThresholdRial. Method names are
//   unchanged (applyBankSms, reconcileBalanceToStated, ...).
//
// GAPS — pieces Locket's page referenced that are NOT in this bundle,
// wired as callbacks / a minimal local sheet instead. Their behaviour
// is NOT invented here:
// - DetectedSendersPage (sender confirmation / permission flow):
//   NOT rebuilt, on purpose (R-029, D-016). Senders are discovered
//   automatically from the SMS body, so there is no sender list for
//   the owner to confirm. The optional [onOpenDetectedSenders]
//   callback only owns the permission banner's action; when it is
//   null, the banner requests the SMS permission via SmsService.
// - SpendingReportPage (monthly report): replaced by the optional
//   [onMonthlyReport] callback. When it is null, the monthly-report
//   button is hidden (no report page exists in this bundle yet).
// - CvvStore / card-details editing (BankAccountCard.onChanged):
//   ParadiseBankCard has no edit affordance, so there is no
//   details-edit path on this page; tapping a card opens its history.
//   LedgerStore.updateAccount is therefore not called from here.
// - SyncController / SyncReloadWatcher: no sync layer in this bundle,
//   so the page does not auto-reload on sync changes; opening the
//   page and the SMS listener are the reload paths. Call [reload] (via a
//   GlobalKey) after an external data change if one is ever wired in.
// - Notification service (notifyTransaction, R-128/R-113): built in
//   Phase 3 (R-020, D-020) as lib/notifications/
//   paradise_notifications.dart. A live incoming SMS raises a
//   notification with the bank name and direction only — never an
//   amount — and a repeatedly failing upload raises a sync-problem
//   notification. Re-scanned old messages never notify.
// - showTransactionReasonSheet / pending_reason_banner: replaced by
//   the shared reason sheet (lib/pages/reason_sheet.dart, also
//   used by the Bank SMS review page) and a ParadiseBanner
//   listing the count of transactions still waiting for a reason.
//   The sheet offers the top-five reason chips and the
//   own-transfer chip, plus the classification links (commission
//   creates a draft deal, old R-102; cheque/installment/debt link,
//   old R-128/R-154) and rejection (old R-179); it saves through
//   LedgerStore.setDocumentReason / setDocumentLink /
//   setDocumentRejected / removePendingReason.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sms_sync_enqueue.dart';
import 'package:paradise/sync/sync_payloads.dart';

import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/sms/sms_service.dart';
import 'package:paradise/sms/sms_sweep.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/phase5/phase5_store.dart';

import 'package:paradise/pages/account_discovery_page.dart';
import 'package:paradise/pages/account_history_page.dart';
import 'package:paradise/pages/bank_sms_page.dart';

/// Bank accounts list. Accounts arrive only through SMS detection
/// (R-033); there is no manual "new account" button.
class BankAccountsPage extends StatefulWidget {
  const BankAccountsPage({
    super.key,
    this.locale = 'fa',
    this.smsService,
    this.onMonthlyReport,
    this.onOpenDetectedSenders,
    this.phase5Store,
  });

  final String locale;

  /// The shared Phase 5 store (deals, obligations, properties).
  /// When present, the reason sheet offers the classification
  /// links (old R-102, R-128, R-154); when null the sheet offers
  /// reasons only.
  final Phase5Store? phase5Store;

  /// Injectable so tests can force the Android SMS behaviour
  /// (SmsService.forAndroidOverride) on the host, where SMS reading
  /// does not exist.
  final SmsService? smsService;

  /// Called when the monthly-report button is tapped. Null when no
  /// report page is wired in yet — the button is then hidden (see
  /// the header comment). Locket opened SpendingReportPage here.
  final VoidCallback? onMonthlyReport;

  /// Called when the SMS-permission banner's action is tapped.
  /// Locket opened DetectedSendersPage here. When null, the action
  /// requests the SMS permission via SmsService instead.
  final VoidCallback? onOpenDetectedSenders;

  @override
  State<BankAccountsPage> createState() => _BankAccountsPageState();
}

class _BankAccountsPageState extends State<BankAccountsPage> {
  // Skeleton wiring (2026-12-10): the SMS port called LedgerStore()
  // with no backend, but the constructor requires one. Production
  // wiring per the SMS engine notes: the SharedPreferences-backed
  // JsonStore. No ledger logic changed.
  final LedgerStore _ledger = LedgerStore(backend: JsonStore());
  final AccountDiscoveryStore _discovery = AccountDiscoveryStore();
  late final SmsService _sms = widget.smsService ?? SmsService();
  List<BankAccount> _accounts = [];

  /// Discovered accounts still waiting for the owner's decision
  /// (R-246): the banner count. Skipped candidates are not
  /// counted here — they live on the review page under
  /// "discovered, not added".
  int _pendingCandidates = 0;

  /// Skipped candidates (R-246): remembered, never re-offered as
  /// pending, but still reachable from here — since stage 8 there
  /// is no scan button, so this count drives the quiet entry into
  /// the review page's "discovered, not added" section.
  int _skippedCandidates = 0;

  /// The pager's shown card. A ValueNotifier, not a setState
  /// field (R-336 smoothness, the owner's swipe-jank order): a
  /// swipe updates ONLY the counter and the dots — the unified
  /// transaction list below no longer rebuilds while the pager
  /// settles.
  final ValueNotifier<int> _pageIndex = ValueNotifier<int>(0);
  // The controller lets the dots jump to a page; it is created once
  // here and disposed with the page. M-5/P-1 (screenshot review
  // V2): viewportFraction is 1.0 — one full card, no peek of the
  // next. The 0.92 peek cut the next card's white text mid-glyph
  // on Windows (the card leans right, off-centre) and read as a
  // stray red smudge on phones: any peek wide enough to read as a
  // card slices the next card's white bank name, and any peek
  // narrow enough to stay text-free is too thin to read as a card.
  // The dots + counter below remain the swipe affordance; this
  // supersedes the peek clause of R-253 (see D-064).
  late final PageController _pageController = PageController(
    viewportFraction: 1.0,
  );
  bool _loading = true;
  bool _scanning = false;
  bool _permissionGranted = false;
  String? _loadError;

  /// The pager height measured from the cards themselves (the
  /// tallest one wins), one key per account id so a reorder never
  /// measures the wrong card. Null until the first post-frame measure.
  double? _measuredPagerHeight;
  final Map<String, GlobalKey> _cardKeys = {};

  /// All transaction documents across all accounts, newest first
  /// (R-149): the unified list under the card pager. Only kind ==
  /// 'transaction' documents appear — no opening or adjustment rows.
  /// Reloads with the page, when an SMS lands,
  /// and after a reason is saved.
  List<LedgerDocument> _transactions = [];

  /// SMS transactions still waiting for a reason (R-088), in pending
  /// order, resolved against the ledger at display time.
  List<LedgerDocument> _pendingReasons = [];
  Set<String> _pendingReasonIds = {};

  /// Re-reads the accounts, transactions and pending reasons. Exposed
  /// so a future sync layer (or a parent) can trigger a reload.
  Future<void> reload() => _load();

  void _onPageChanged(int index) {
    // No setState (R-336): only the counter and the dots listen —
    // the whole page (and the unified list under the pager) used
    // to rebuild on every page change, which stuttered the swipe.
    _pageIndex.value = index;
  }

  /// Loads the unified transaction list: every 'transaction'
  /// document in the ledger, newest first by its transaction date
  /// (the SMS date when one exists, else the creation time). A
  /// failure is silent: the page still shows the cards, and the
  /// next reload retries.
  Future<void> _loadTransactions() async {
    try {
      final docs = await _ledger.loadDocuments();
      final txs = docs.where((d) => d.kind == 'transaction').toList();
      txs.sort((a, b) {
        final aTime = a.smsDateMillis ?? a.createdAtMillis;
        final bTime = b.smsDateMillis ?? b.createdAtMillis;
        return bTime.compareTo(aTime);
      });
      if (!mounted) {
        return;
      }
      setState(() {
        _transactions = txs;
      });
    } catch (_) {
      // The list stays as it was; the cards are the page's core.
    }
  }

  /// Loads the pending-reason documents (R-088) for the banner.
  Future<void> _loadPendingReasons() async {
    try {
      final pending = await _ledger.pendingReasonDocuments();
      if (!mounted) {
        return;
      }
      setState(() {
        _pendingReasons = pending;
        _pendingReasonIds = pending.map((d) => d.id).toSet();
      });
      // The persistent notification shows this same count as
      // "N تراکنش جدید" (R-244): refresh it whenever the queue
      // changes, so the lock-screen text is never stale.
      // Fire-and-forget: the refresher never throws.
      unawaited(
        ServiceNotificationRefresher().refresh(
          newTransactionCount: pending.length,
        ),
      );
    } catch (_) {
      // No banner; the rows still show "waiting for reason".
    }
  }

  /// Measures the rendered cards after each frame and resizes the
  /// pager to the tallest one. setState runs only when the height
  /// actually changed, so the measure/settle loop ends.
  ///
  /// The cards are measured by intrinsic height, not by their laid-out
  /// size: the card's Column stretches to fill the pager box, so its
  /// size is the box height, not the content height. The intrinsic
  /// height is the content height at the card's width.
  void _measurePagerHeight() {
    var tallest = 0.0;
    for (final key in _cardKeys.values) {
      final renderBox = key.currentContext?.findRenderObject() as RenderBox?;
      if (renderBox == null || !renderBox.hasSize) {
        continue;
      }
      final height = renderBox.getMaxIntrinsicHeight(renderBox.size.width);
      if (height > tallest) {
        tallest = height;
      }
    }
    if (tallest <= 0) {
      return;
    }
    // The intrinsic height under-reports the laid-out height (a
    // wrapping child lays out taller than its intrinsic height).
    // Without a margin the card overflows the pager by that much.
    // The slack is invisible — the card stays centred in the pager.
    tallest = tallest * 1.03 + 8;
    if (_measuredPagerHeight == null ||
        (tallest - _measuredPagerHeight!).abs() > 1) {
      setState(() {
        _measuredPagerHeight = tallest;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    // Live SMS are handled app-wide (audit Batch 1, item 3);
    // this page only reloads what it shows when one lands.
    ForegroundSmsListener.instance.changeSignal.addListener(
      _onForegroundSmsChange,
    );
    _load();
  }

  @override
  void dispose() {
    ForegroundSmsListener.instance.changeSignal.removeListener(
      _onForegroundSmsChange,
    );
    _pageController.dispose();
    _pageIndex.dispose();
    super.dispose();
  }

  /// A live (or swept) SMS changed the ledger while this page
  /// exists: reload the cards, transactions, pending reasons
  /// and discovery counts. No re-scan here — the app-wide
  /// listener already applied the message.
  void _onForegroundSmsChange() {
    if (!mounted) {
      return;
    }
    unawaited(_reloadAfterLiveSms());
  }

  Future<void> _reloadAfterLiveSms() async {
    try {
      final accounts = await _ledger.reconcileCachedBalances();
      if (mounted) {
        setState(() {
          _accounts = accounts;
        });
      }
      await _loadTransactions();
      await _loadPendingReasons();
      await _loadDiscoveryCount();
    } catch (_) {
      // The reload failed; the SMS itself was already applied
      // (or safely skipped), so there is nothing to show.
    }
  }

  /// Loads the pending-candidate count for the discovery banner.
  Future<void> _loadDiscoveryCount() async {
    try {
      final candidates = await _discovery.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _pendingCandidates =
            candidates.where((c) => c.status == DiscoveryStatus.pending).length;
        _skippedCandidates =
            candidates.where((c) => c.status == DiscoveryStatus.skipped).length;
      });
    } catch (_) {
      // No banner; the review page still shows the candidates.
    }
  }

  Future<void> _load() async {
    try {
      // R-248: record the install moment once (first launch after
      // the gate and the PIN) and prune historical pending reasons,
      // before anything is scanned — so a transaction from an SMS
      // that predates the install never asks for a reason.
      // Best-effort: a failure here must never block the page.
      try {
        await _ledger.recordInstallMomentIfAbsent();
        await _ledger.pruneHistoricalPendingReasons();
      } catch (_) {
        // The moment is recorded again on the next load or scan.
      }
      final accounts = await _ledger.reconcileCachedBalances();
      if (mounted) {
        setState(() {
          _accounts = accounts;
          _loadError = null;
          if (_pageIndex.value >= _accounts.length) {
            _pageIndex.value = 0;
          }
        });
      }
      // Timeout (R-028, D-015): the SMS re-scan calls the native
      // channel, which can hang; without a timeout a hung re-scan
      // would leave _loading true forever. On timeout the stored
      // accounts are shown as-is and the re-scan is retried on
      // the next page open.
      try {
        await _rescanInbox().timeout(const Duration(seconds: 8));
      } on TimeoutException {
        // Show the stored accounts; the re-scan stays pending.
      }
      final refreshed = await _ledger.reconcileCachedBalances();
      if (mounted) {
        setState(() {
          _accounts = refreshed;
          _loading = false;
        });
      }
      await _loadTransactions();
      await _loadPendingReasons();
      await _loadDiscoveryCount();
    } catch (_) {
      // Corrupt stored data throws; never show an empty list as if
      // the owner had no accounts.
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = 'خطا در خواندن اطلاعات ذخیره‌شده';
        });
      }
    }
  }

  /// Automatic re-scan + reload: after the SMS permission is
  /// granted. There is deliberately NO manual scan/refresh
  /// button or pull gesture (R-332 stage 8, owner rule) —
  /// discovery is automatic (page open, background engine, SMS
  /// arrival) and the live pill says so.
  Future<void> _refresh() async {
    if (_scanning) {
      return;
    }
    setState(() {
      _scanning = true;
    });
    try {
      // Same 8-second timeout as in _load (R-028, D-015): a hung
      // native SMS channel must not leave the refresh indicator
      // spinning forever.
      try {
        await _rescanInbox().timeout(const Duration(seconds: 8));
      } on TimeoutException {
        // Keep the stored accounts; the re-scan stays pending.
      }
      final refreshed = await _ledger.reconcileCachedBalances();
      if (mounted) {
        setState(() {
          _accounts = refreshed;
        });
      }
      await _loadTransactions();
      await _loadPendingReasons();
      await _loadDiscoveryCount();
    } catch (_) {
      if (mounted) {
        showParadiseSnackBar(
          context,
          'به‌روزرسانی حساب‌ها ناموفق بود',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _scanning = false;
        });
      }
    }
  }

  /// Re-scans the inbox. Runs only on Android with permission
  /// granted. Live listening is NOT started here any more: the
  /// app-wide listener (started after the PIN unlock) owns it,
  /// so a bank SMS is handled on every page, not only this one
  /// (audit Batch 1, item 3). The inbox is swept in pages
  /// until the durable checkpoint (R-123, D-016): the sender is never
  /// a filter, so a message is never skipped because its sender is
  /// not on a list, and a message past the newest 500 is reached
  /// because the sweep pages until the checkpoint instead of
  /// stopping after one page.
  Future<void> _rescanInbox() async {
    if (!_sms.supportsSms) {
      return;
    }
    final granted = await _sms.isPermissionGranted;
    if (mounted) {
      setState(() {
        _permissionGranted = granted;
      });
    }
    if (!granted) {
      return;
    }
    // Checkpoint-driven sweep (R-123) with checkpoint-after-
    // apply (audit F-03): the whole batch — apply, reconcile and
    // the sync snapshot — runs inside the sweep, and the
    // checkpoint advances only after all of it completes. A
    // kill or failure anywhere in here re-delivers the batch on
    // the next scan; the ledger dedupe makes that safe.
    final sweep = SmsSweep(
      readPage: ({required int limit, int? beforeDateMillis}) =>
          _sms.readInbox(limit: limit, beforeDateMillis: beforeDateMillis),
      store: SharedPreferencesSmsCheckpointStore(),
    );
    await sweep.run(
      apply: (inbox) async {
        // Oldest first, so documents are recorded in
        // chronological order.
        inbox.sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
        var failures = 0;
        for (final message in inbox) {
          // One message that cannot be applied (a corrupt ledger
          // throws) must not abort the scan for the rest of the
          // inbox — but it holds the checkpoint (below), so it
          // is re-delivered next scan instead of skipped forever.
          try {
            // No per-message enqueue during the scan: the snapshot
            // at the end enqueues every account and transaction
            // once, which also backfills entries from before this
            // version (R-019, D-019).
            await _applyMessage(message, enqueueSync: false);
          } catch (_) {
            failures++;
            continue;
          }
        }
        // R-144: correct stale stored balances from each
        // account's newest balance SMS, re-parsed with the
        // current parser. The apply pass above skips
        // already-processed SMS, so it can never correct them.
        // The reconcile therefore reads the newest inbox page
        // itself (audit F-08): the sweep batch only carries
        // fresh messages, so reconciling from the batch alone
        // could almost never fire for an account with no new
        // SMS — exactly the stale-balance case R-144 exists
        // for. The ledger's date guard keeps an older stated
        // balance from dragging newer transactions backwards.
        var reconcileInbox = inbox;
        try {
          final newestPage = await _sms.readInbox(limit: 500);
          final seenKeys = {
            for (final m in inbox) '${m.dateMillis}|${m.body}',
          };
          reconcileInbox = [
            ...inbox,
            for (final m in newestPage)
              if (!seenKeys.contains('${m.dateMillis}|${m.body}')) m,
          ];
        } catch (_) {
          // Fall back to the sweep batch alone.
        }
        await _reconcileBalances(reconcileInbox);
        // Sync snapshot (R-019, D-019): enqueue every account and
        // every transaction document, so the outbox always
        // carries the newest balances — including balances
        // corrected by the reconcile above and entries applied by
        // older versions that never enqueued. Upsert skips
        // payloads that did not change, so a re-scan that changed
        // nothing rewrites nothing.
        await _enqueueSyncSnapshot();
        if (failures > 0) {
          throw StateError(
            'bank re-scan: $failures message(s) failed to apply; '
            'checkpoint must not advance',
          );
        }
      },
    );
  }

  /// Reconciles every account's stored balance to its newest
  /// balance-stating SMS (R-144).
  ///
  /// Runs after the normal apply pass in a re-scan. For each account
  /// it takes the newest inbox SMS that states a balance, re-parses
  /// it with the current parser, and corrects the stored balance to
  /// the bank's latest statement through the ledger's bank-wins
  /// reconciliation — no transaction is re-booked. One message that
  /// cannot be reconciled must not abort the rest.
  Future<void> _reconcileBalances(List<SmsRecord> inbox) async {
    final accounts = await _ledger.reconcileCachedBalances();
    if (accounts.isEmpty) {
      return;
    }
    // Newest first: the first balance SMS found per account is the
    // newest one, and only that one is reconciled.
    final sorted = List<SmsRecord>.from(inbox)
      ..sort((a, b) => b.dateMillis.compareTo(a.dateMillis));
    final seen = <String>{};
    for (final message in sorted) {
      if (isOtpOrAd(message.body)) {
        continue;
      }
      final balance = parseBalance(message.body);
      if (balance == null) {
        continue;
      }
      final account = await _ledger.findAccountForSms(
        sender: message.sender,
        body: message.body,
      );
      if (account == null || seen.contains(account.id)) {
        continue;
      }
      seen.add(account.id);
      try {
        await _ledger.reconcileBalanceToStated(
          account: account,
          sender: message.sender,
          body: message.body,
          smsDateMillis: message.dateMillis,
          statedBalance: balance,
        );
      } catch (_) {
        continue;
      }
    }
  }

  /// Applies one SMS through the shared confirm-first path
  /// ([applyOrDiscover], R-246). Returns true when an existing
  /// account's balance may have changed. The SMS is routed by its
  /// account clue (R-036), so one sender with two accounts no
  /// longer sends every message to the first account; applications
  /// are serialised inside the ledger store, so a live SMS racing a
  /// re-scan cannot lose a transaction.
  ///
  /// Amounts and balances here are Rial (parseTransaction and
  /// parseBalance return Rial); display converts them to Toman.
  ///
  /// A message for an unknown account is recorded as a discovered
  /// candidate instead of creating the account: no account is
  /// created and no transaction is booked until the owner confirms
  /// it on the discovery review page. The sender is never a filter.
  ///
  /// SYNC (R-019, D-019): when [enqueueSync] is true (live incoming
  /// SMS), a changed apply also enqueues the account and its new
  /// transaction document into the persistent outbox for upload. The
  /// re-scan passes false and enqueues the whole snapshot once at
  /// the end instead, so one inbox scan does not reload the ledger
  /// once per message.
  Future<bool> _applyMessage(
    SmsRecord message, {
    bool enqueueSync = true,
  }) async {
    final result = await applyOrDiscover(
      ledger: _ledger,
      discovery: _discovery,
      message: message,
    );
    // The transaction notification for a live SMS is raised by
    // the app-wide listener, not here: the re-scan also applies
    // messages, and old messages must never notify (R-020).
    final changed =
        result.outcome == SmsApplyOutcome.applied && result.balanceChanged;
    if (changed && enqueueSync && result.account != null) {
      await _enqueueSyncFor(account: result.account!, message: message);
    }
    return changed;
  }

  /// Enqueues one applied SMS into the persistent sync outbox
  /// through the shared helper (see lib/sync/sms_sync_enqueue.dart):
  /// the account (newest balance) and, when this SMS booked a
  /// transaction document, that document. Never throws.
  Future<void> _enqueueSyncFor({
    required BankAccount account,
    required SmsRecord message,
  }) {
    return enqueueSmsSync(
      ledger: _ledger,
      outbox: PersistentOutbox.instance,
      account: account,
      message: message,
    );
  }

  /// Enqueues the whole ledger snapshot into the persistent sync
  /// outbox (R-019, D-019): every account and every transaction
  /// document. Upsert skips payloads that did not change, so a
  /// re-scan that changed nothing rewrites nothing. Opening and
  /// adjustment documents are not enqueued: their money is already
  /// carried by the account upsert (see transactionSyncPayload).
  /// Best-effort: a failure here only delays the upload to the next
  /// re-scan or live SMS.
  Future<void> _enqueueSyncSnapshot() async {
    final outbox = PersistentOutbox.instance;
    try {
      final accounts = await _ledger.reconcileCachedBalances();
      for (final account in accounts) {
        try {
          final entry = bankAccountOutboxEntry(account);
          if (!outbox.isConfirmedPayload(entry)) outbox.upsert(entry);
        } catch (_) {
          continue;
        }
      }
      final docs = await _ledger.loadDocuments();
      for (final doc in docs) {
        if (!const {'transaction', 'opening', 'adjustment'}
            .contains(doc.kind)) {
          continue;
        }
        try {
          final entry = transactionOutboxEntry(doc);
          if (!outbox.isConfirmedPayload(entry)) outbox.upsert(entry);
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      // The snapshot is best-effort; the next re-scan retries it.
    }
  }

  /// Opens the discovery review page (R-246): the owner picks
  /// which discovered accounts to add. Reloads afterwards, so a
  /// confirmed account's card appears at once.
  Future<void> _openDiscoveryReview() async {
    await Navigator.of(context)
        .push(paradisePageRoute((_) => const AccountDiscoveryPage()));
    if (!mounted) {
      return;
    }
    await _load();
  }

  /// Opens the permission flow for the SMS-permission banner.
  /// There is no detected-senders page any more (R-029, D-016):
  /// senders are discovered automatically, so this only grants the
  /// permission — the optional callback owns that flow when set,
  /// and the fallback requests the SMS permission directly.
  Future<void> _openDetectedSenders() async {
    final callback = widget.onOpenDetectedSenders;
    if (callback != null) {
      callback();
      return;
    }
    final granted = await _sms.requestPermission();
    if (granted && mounted) {
      await _refresh();
    }
  }

  /// Opens the account history for one card.
  void _openHistory(BankAccount account) {
    Navigator.of(context)
        .push(
      paradisePageRoute(
        (_) => AccountHistoryPage(account: account, locale: widget.locale),
      ),
    )
        .then((_) async {
      final accounts = await _ledger.reconcileCachedBalances();
      if (mounted) {
        setState(() => _accounts = accounts);
      }
      await _loadTransactions();
    });
  }

  /// Pager dots (R-272): the shared [ParadisePagerIndicator] —
  /// counter first in reading order beside the dots, fixed slots
  /// so the row never shifts. The counter here is plain text (the
  /// Assets counter is the one that opens this page); the dots
  /// follow the page direction (RTL in Persian, LTR in English)
  /// and each dot jumps to its page. Listening to the page
  /// notifier (R-336): a swipe repaints the counter and dots
  /// alone, never the whole page.
  Widget _pagerDots() {
    final locale = widget.locale;
    return ValueListenableBuilder<int>(
      valueListenable: _pageIndex,
      builder: (context, page, _) {
        final pageLabel =
            '${toFaDigits('${page + 1}')} / ${toFaDigits('${_accounts.length}')}';
        return Directionality(
          textDirection:
              isFaLocale(locale) ? TextDirection.rtl : TextDirection.ltr,
          child: ParadisePagerIndicator(
            total: _accounts.length,
            currentIndex: page,
            counterLabel: pageLabel,
            dotKeyPrefix: 'bank-accounts-dot',
            onDotTap: (index) => _pageController.animateToPage(
              index,
              duration: ParadiseMotion.standard,
              curve: ParadiseMotion.easeInOut,
            ),
          ),
        );
      },
    );
  }

  /// Bank + account label for one transaction row (R-149, R-353):
  /// the bank display name and the COMPLETE card number (or the
  /// account number when there is no card), grouped in fours, so a
  /// row in the unified list always says which account the money
  /// moved on and no known digit is hidden. Empty when the account
  /// is gone or has no identity at all.
  String _accountLabel(BankAccount? account) {
    if (account == null) {
      return '';
    }
    final locale = widget.locale;
    final name = bankDisplayName(account.bankName, locale);
    final number = account.cardNumber.isNotEmpty
        ? account.cardNumber
        : account.accountNumber;
    final shown = formatBankIdentifier(number, locale);
    if (name.isEmpty) {
      return shown;
    }
    if (shown.isEmpty) {
      return name;
    }
    // Isolate the LTR number inside the RTL label so its groups
    // keep their order.
    return '$name • \u2066$shown\u2069';
  }

  /// Opens the shared reason sheet for one transaction (R-149,
  /// R-088/R-118): the same sheet the Dashboard banner and the
  /// Bank SMS review page use. Saving writes the reason through
  /// the ledger (which bumps the document's last-modified time so
  /// the reasoned copy wins the sync merge) and clears the
  /// transaction from the pending-reason list, so its banner never
  /// reappears. A dismissed sheet changes nothing.
  Future<void> _openReasonSheet(LedgerDocument doc) async {
    final changed = await showTransactionReasonSheet(
      context: context,
      ledger: _ledger,
      doc: doc,
      phase5Store: widget.phase5Store,
    );
    if (!changed || !mounted) {
      return;
    }
    await _loadTransactions();
    await _loadPendingReasons();
  }

  @override
  Widget build(BuildContext context) {
    final locale = widget.locale;
    final isFa = isFaLocale(locale);
    return Directionality(
      textDirection: isFa ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: ParadiseAppBar(
          title: 'حساب‌های بانکی',
          subtitle: _accounts.isEmpty
              ? null
              : '${toFaDigits('${_accounts.length}')} حساب',
          actions: [
            // Bank SMS review queue (old R-166): the dedicated
            // review page, reached from here and from Assets.
            ParadiseIconButton(
              icon: Icons.sms_outlined,
              tooltip: 'پیامک‌های بانکی',
              onPressed: () {
                Navigator.of(context)
                    .push(
                      paradisePageRoute(
                        (_) => BankSmsPage(
                          ledger: _ledger,
                          phase5Store: widget.phase5Store,
                        ),
                      ),
                    )
                    .then((_) => _loadTransactions());
              },
            ),
            // Settings (R-014): PIN change lives there.
            ParadiseIconButton(
              icon: Icons.settings_outlined,
              tooltip: 'تنظیمات',
              onPressed: () {
                Navigator.of(context).push(
                  paradisePageRoute(
                    (_) => SettingsPage(store: widget.phase5Store),
                  ),
                );
              },
            ),
          ],
        ),
        body: _buildBody(),
      ),
    );
  }

  /// Discovery banners (R-246, stage 8): pending candidates ask
  /// for a decision; skipped ones stay quietly reachable. Both
  /// open the review page — discovery itself is automatic, there
  /// is no scan button anywhere.
  List<Widget> _discoveryBanners() {
    return [
      if (_pendingCandidates > 0) ...[
        const SizedBox(height: ParadiseSpacing.md),
        ParadiseBanner(
          message:
              '${toFaDigits('$_pendingCandidates')} حساب بانکی جدید پیدا شد؛ برای اضافه کردن، بررسی کنید.',
          actionLabel: 'مشاهده',
          onAction: _openDiscoveryReview,
        ),
      ],
      if (_skippedCandidates > 0) ...[
        const SizedBox(height: ParadiseSpacing.md),
        ParadiseBanner(
          message:
              '${toFaDigits('$_skippedCandidates')} حساب کشف‌شده اضافه نشده است؛ هر وقت خواستید می‌توانید اضافه‌اش کنید.',
          actionLabel: 'مشاهده',
          onAction: _openDiscoveryReview,
          isWarning: false,
        ),
      ],
    ];
  }

  Widget _buildBody() {
    if (_loading) {
      // Skeleton mirroring the real layout (bank-card hero +
      // transaction rows) instead of a bare spinner.
      return ListView(
        padding: ParadiseSafeZone.pageInsets(context),
        children: const [
          ParadiseSkeletonHero(),
          SizedBox(height: ParadiseSpacing.cardGap),
          ParadiseSkeletonList(itemCount: 4),
        ],
      );
    }
    if (_accounts.isEmpty) {
      return ListView(
        padding: ParadiseSafeZone.pageInsets(context),
        children: [
          if (_sms.supportsSms) ...[
            // The ONE connection light (R-336): no text, green
            // while online, amber while offline — same dot as
            // Assets.
            const Align(
              alignment: AlignmentDirectional.centerStart,
              child: ParadiseConnectivityDot(),
            ),
            const SizedBox(height: ParadiseSpacing.md),
          ],
          if (_loadError != null) ...[
            ParadiseBanner(message: _loadError!),
            const SizedBox(height: ParadiseSpacing.md),
          ],
          const SizedBox(height: ParadiseSpacing.xl),
          ParadiseEmptyState(
            icon: Icons.account_balance,
            title: 'حساب بانکی ثبت نشده است',
            // Accounts are found only in bank SMS (R-246, D-046)
            // and discovery is AUTOMATIC (stage 8): opening the
            // app sweeps the inbox, new candidates surface in the
            // banner below for the owner to confirm — nothing is
            // added without his confirmation, and there is no
            // scan button to press.
            message: _sms.supportsSms
                ? 'حساب‌ها فقط از راه پیامک بانکی شناسایی می‌شوند و این کار خودکار انجام می‌شود؛ هر حساب جدیدی پیدا شود همین‌جا برای تایید شما نمایش داده می‌شود.'
                : 'خواندن پیامک در این دستگاه در دسترس نیست.',
          ),
          ..._discoveryBanners(),
          if (_sms.supportsSms && !_permissionGranted) ...[
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseBanner(
              message: 'برای خواندن پیامک‌های بانکی، دسترسی پیامک لازم است.',
              actionLabel: 'اعطای دسترسی',
              onAction: _openDetectedSenders,
            ),
          ],
        ],
      );
    }
    // The pager is exactly as tall as its tallest card, measured
    // after layout, so the outer list scrolls instead of a scroll
    // view nested inside the pager. The first frame uses a
    // deliberately tall box (2000 px): a short estimate would clip
    // the card on that frame, and a clipped card measures as the box
    // height, so the pager could never grow to fit it. One frame
    // later the post-frame measure below shrinks the pager to the
    // card's true height.
    final pagerHeight = _measuredPagerHeight ?? 2000.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _measurePagerHeight();
      }
    });
    final accountsById = {for (final a in _accounts) a.id: a};
    // The page is a lazy list — the header (banners, pager,
    // actions, section title) first, then the unified transaction
    // list, then the footer notes — so a long history never builds
    // all its rows at once.
    final header = <Widget>[
      if (_loadError != null) ...[
        const SizedBox(height: ParadiseSpacing.md),
        ParadiseBanner(message: _loadError!),
      ],
      // Stage 8: NO manual scan/refresh button (owner rule).
      // Discovery and balances update automatically — page open,
      // background engine, SMS arrival — and the live pill is
      // the only affordance, exactly like Assets (stage 4).
      if (_sms.supportsSms) ...[
        const SizedBox(height: ParadiseSpacing.md),
        // The ONE connection light (R-336): no text, green while
        // online, amber while offline — same dot as Assets.
        const Align(
          alignment: AlignmentDirectional.centerStart,
          child: ParadiseConnectivityDot(),
        ),
      ],
      ..._discoveryBanners(),
      if (_sms.supportsSms && !_permissionGranted) ...[
        const SizedBox(height: ParadiseSpacing.md),
        ParadiseBanner(
          message: 'برای خواندن پیامک‌های بانکی، دسترسی پیامک لازم است.',
          actionLabel: 'اعطای دسترسی',
          onAction: _openDetectedSenders,
        ),
      ],
      if (!_sms.supportsSms) ...[
        const SizedBox(height: ParadiseSpacing.md),
        const ParadiseBanner(
          message: 'خواندن پیامک در این دستگاه در دسترس نیست.',
          isWarning: false,
        ),
      ],
      if (_pendingReasons.isNotEmpty) ...[
        const SizedBox(height: ParadiseSpacing.md),
        ParadiseBanner(
          message:
              '${toFaDigits('${_pendingReasons.length}')} تراکنش در انتظار ثبت دلیل است.',
          actionLabel: 'ثبت دلیل',
          onAction: () => _openReasonSheet(_pendingReasons.first),
        ),
      ],
      const SizedBox(height: ParadiseSpacing.md),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SizedBox(
            height: pagerHeight,
            child: PageView.builder(
              controller: _pageController,
              // R-336 smoothness (the owner's swipe-jank order,
              // same fix as the Assets deck): pre-build the
              // neighbouring card so a drag never stops mid-gesture
              // to build it, and keep every card in its own
              // repaint boundary.
              allowImplicitScrolling: true,
              // RTL swipe (R-212b, owner decision 2026-12-10):
              // NO `reverse` here, on purpose. Flutter's default
              // already is RTL-natural under the RTL Directionality
              // above: the first card sits on the right, the next
              // card is to its left, and dragging right advances
              // to it (a widget test proves both the order and the
              // drag direction). `reverse: true` did the opposite
              // — it laid the next card on the right and made a
              // left drag advance, i.e. LTR behaviour inside a
              // Persian page — which is the "reversed swipe" the
              // owner reported. The dots below are index-based in
              // the same RTL row, so they agree with the pages.
              // The R-175 conflict is resolved in favour of this
              // RTL swipe; the cards themselves stay minimal
              // (bank/name/balance/last-update only).
              itemCount: _accounts.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) {
                final account = _accounts[index];
                return RepaintBoundary(
                  child: Align(
                    // Centre the card inside the pager box so a
                    // short card never leaves all the empty space
                    // at the bottom.
                    alignment: Alignment.center,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: ParadiseSpacing.xs,
                      ),
                      child: ParadiseBankCard(
                        key: _cardKeys.putIfAbsent(
                          account.id,
                          () => GlobalKey(),
                        ),
                        account: account,
                        locale: widget.locale,
                        onTap: () => _openHistory(account),
                        onDetails: () => _openHistory(account),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
      const SizedBox(height: ParadiseSpacing.sm),
      if (_accounts.length > 1) _pagerDots(),
      const SizedBox(height: ParadiseSpacing.sm),
      // The monthly report lives here (moved from the Accounting
      // tab in Locket, R-087): the report reads the ledger across
      // all accounts, and this page is where the transactions are.
      // It is the page's one primary action. The View history and
      // Record transaction buttons are gone: the unified list below
      // IS the history, and there is no record-transaction button
      // on this page. Hidden entirely when no report page is wired
      // in (see the header comment).
      if (widget.onMonthlyReport != null)
        ParadiseButton(
          label: 'گزارش ماهانه',
          icon: Icons.bar_chart_outlined,
          fullWidth: true,
          onPressed: widget.onMonthlyReport!,
        ),
      const SizedBox(height: ParadiseSpacing.lg),
      const ParadiseSectionHeader(title: 'تراکنش‌ها'),
      const SizedBox(height: ParadiseSpacing.sm),
    ];
    final footer = <Widget>[
      const SizedBox(height: ParadiseSpacing.md),
      // Accounts arrive ONLY through bank SMS, discovered from
      // the message body and added only after the owner confirms
      // them on the review page (R-246, D-046). The populated page
      // says so, so the space under the card is not read as a
      // missing button.
      Text(
        'حساب جدید فقط پس از تایید شما از روی پیامک بانکی ساخته می‌شود؛ افزودن خودکار و افزودن دستی حساب وجود ندارد.',
        style: ParadiseTypography.caption(context.paradisePalette),
        textAlign: TextAlign.center,
      ),
    ];
    // One empty-state item when there is no transaction yet, so the
    // list section never reads as a missing list.
    final rowCount = _transactions.isEmpty ? 1 : _transactions.length;
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: ParadiseSafeZone.pageInsets(context),
      itemCount: header.length + rowCount + footer.length,
      itemBuilder: (context, index) {
        if (index < header.length) {
          return header[index];
        }
        final rowIndex = index - header.length;
        if (rowIndex < rowCount) {
          if (_transactions.isEmpty) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: ParadiseSpacing.lg),
              child: ParadiseEmptyState(
                icon: Icons.receipt_long,
                title: 'هنوز تراکنشی ثبت نشده است',
              ),
            );
          }
          final doc = _transactions[rowIndex];
          // ParadiseTransactionRow shows the direction icon,
          // description title, Jalali date, bank + account and
          // reason / waiting-for-reason detail lines, and the
          // signed Toman amount (via ParadiseMoneyText). Tapping
          // the row opens the reason sheet.
          return ParadiseStaggeredEntrance(
            // Capped so a long list never waits seconds for a
            // row scrolled into view to appear.
            index: rowIndex % 8,
            child: ParadiseTransactionRow(
              doc: doc,
              accountLabel: _accountLabel(accountsById[doc.accountId]),
              locale: widget.locale,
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
