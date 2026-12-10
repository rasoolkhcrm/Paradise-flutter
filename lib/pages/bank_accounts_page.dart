// Bank Accounts page — Paradise UI rewrite of Locket SMS Engine v0.15.0
// `bank_accounts_page.dart`.
//
// SOURCE: Locket SMS Engine v0.15.0, `dart/accounting/bank_accounts_page.dart`.
// LOGIC KEPT: accounts are created only through SMS detection (R-033);
// the balance on each card is the ledger sum for that account (R-032);
// bank cards on top as an RTL swipe pager; the unified transaction list
// underneath, newest first, only kind == 'transaction' documents
// (R-149); pull-to-refresh re-scans the inbox; on Android with SMS
// permission the inbox is re-scanned when the page opens
// (`_rescanAndListen`) so SMS received while the app was closed are
// picked up, live listening is started best-effort, and
// `_reconcileBalances` (R-144) corrects stale stored balances from
// each account's newest balance-stating SMS, re-parsed with the
// current parser; tapping a transaction row opens the reason sheet
// (R-088/R-118) and the reason is shown on the row (R-088).
//
// AUTOMATIC DISCOVERY (R-029, D-016): the re-scan sweeps the inbox
// down to the durable checkpoint (R-123) and detects the bank from
// each message BODY alone — the sender is never a filter and never
// required. When a real bank transaction arrives for an account that
// does not exist yet, the account is created from that message on
// the spot (see `_maybeCreateAccountFromSms`); the sender is then
// recorded as a discovered sender, but the monitored-senders list
// is only a cache for live listening, never a gate. This replaces the old monitored-
// senders gate, which left a fresh install empty forever: the list
// started empty and nothing in the app ever filled it, because the
// DetectedSendersPage that used to confirm senders by hand does not
// exist in this app. OTP and advertising messages never create an
// account or a transaction.
//
// WHAT CHANGED:
// - UI rewrite: ONLY Paradise widgets/theme (ParadiseCard,
//   ParadiseBankCard, ParadiseTransactionRow, ParadiseMoneyText,
//   ParadiseSectionHeader, ParadiseBanner, ParadiseEmptyState,
//   ParadisePrimaryButton, ParadiseSkeletonList, paradiseLightTheme
//   palette R-207). No LocketCard or any Locket design-system widget.
//   Persian RTL, Dastkhat font via the theme, no blue anywhere;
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
//   so the page does not auto-reload on sync changes; pull-to-refresh
//   and the SMS listener are the reload paths. Call [reload] (via a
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
import 'package:paradise/notifications/paradise_notifications.dart';
import 'package:paradise/notifications/service_notification_refresher.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/sync_scheduler.dart';

import '../accounting/accounting_models.dart';
import '../accounting/ledger_store.dart';
import '../accounting/shared_preferences_store.dart';
import '../sms/bank_detector.dart' hide isFaLocale;
import '../sms/sms_checkpoint.dart';
import '../sms/sms_models.dart';
import '../sms/sms_parser.dart';
import '../sms/sms_service.dart';
import '../sms/sms_sweep.dart';
import '../ui/paradise_ui.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/phase5/phase5_store.dart';

import 'account_history_page.dart';
import 'bank_sms_page.dart';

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
  late final SmsService _sms = widget.smsService ?? SmsService();
  List<BankAccount> _accounts = [];
  int _pageIndex = 0;
  // The controller lets the dots jump to a page; it is created once
  // here and disposed with the page. viewportFraction < 1 shows a
  // peek of the next card (about 16 dp of the neighbour).
  late final PageController _pageController = PageController(
    viewportFraction: 0.92,
  );
  bool _listeningStarted = false;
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
  /// Reloads with the page, on pull-to-refresh, when an SMS lands,
  /// and after a reason is saved.
  List<LedgerDocument> _transactions = [];

  /// SMS transactions still waiting for a reason (R-088), in pending
  /// order, resolved against the ledger at display time.
  List<LedgerDocument> _pendingReasons = [];

  /// Re-reads the accounts, transactions and pending reasons. Exposed
  /// so a future sync layer (or a parent) can trigger a reload.
  Future<void> reload() => _load();

  void _onPageChanged(int index) {
    setState(() {
      _pageIndex = index;
    });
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
    _load();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final accounts = await _ledger.loadAccounts();
      if (mounted) {
        setState(() {
          _accounts = accounts;
          _loadError = null;
          if (_pageIndex >= _accounts.length) {
            _pageIndex = 0;
          }
        });
      }
      // Timeout (R-028, D-015): the SMS re-scan calls the native
      // channel, which can hang; without a timeout a hung re-scan
      // would leave _loading true forever. On timeout the stored
      // accounts are shown as-is and the re-scan is retried on the
      // next pull-to-refresh.
      try {
        await _rescanAndListen().timeout(const Duration(seconds: 8));
      } on TimeoutException {
        // Show the stored accounts; the re-scan stays pending.
      }
      final refreshed = await _ledger.loadAccounts();
      if (mounted) {
        setState(() {
          _accounts = refreshed;
          _loading = false;
        });
      }
      await _loadTransactions();
      await _loadPendingReasons();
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

  /// Pull-to-refresh: re-scans the inbox and reloads the accounts.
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
        await _rescanAndListen().timeout(const Duration(seconds: 8));
      } on TimeoutException {
        // Keep the stored accounts; the re-scan stays pending.
      }
      final refreshed = await _ledger.loadAccounts();
      if (mounted) {
        setState(() {
          _accounts = refreshed;
        });
      }
      await _loadTransactions();
      await _loadPendingReasons();
    } catch (_) {
      if (mounted) {
        showParadiseSnackBar(
          context,
          'بررسی پیامک‌ها ناموفق بود',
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

  /// Re-scans the inbox and starts incoming-SMS listening. Runs only
  /// on Android with permission granted. The inbox is swept in pages
  /// until the durable checkpoint (R-123, D-016): the sender is never
  /// a filter, so a message is never skipped because its sender is
  /// not on a list, and a message past the newest 500 is reached
  /// because the sweep pages until the checkpoint instead of
  /// stopping after one page.
  Future<void> _rescanAndListen() async {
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
    if (!_listeningStarted) {
      _listeningStarted = true;
      _sms.startListening(onMessage: _onIncomingSms);
    }
    // Checkpoint-driven sweep (R-123): only messages newer than
    // the last scan are returned, oldest first below; the sweep
    // itself advances the checkpoint.
    final sweep = SmsSweep(
      readPage: ({required int limit, int? beforeDateMillis}) =>
          _sms.readInbox(limit: limit, beforeDateMillis: beforeDateMillis),
      store: SharedPreferencesSmsCheckpointStore(),
    );
    final inbox = await sweep.run();
    // Oldest first, so documents are recorded in chronological order.
    inbox.sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
    for (final message in inbox) {
      // One message that cannot be applied (a corrupt ledger throws)
      // must not abort the scan for the rest of the inbox.
      try {
        // No per-message enqueue during the scan: the snapshot at
        // the end of this method enqueues every account and
        // transaction once, which also backfills entries from before
        // this version (R-019, D-019).
        await _applyMessage(message, enqueueSync: false);
      } catch (_) {
        continue;
      }
    }
    // R-144: correct stale stored balances from each account's
    // newest balance SMS, re-parsed with the current parser. The
    // apply pass above skips already-processed SMS, so it can never
    // correct them.
    await _reconcileBalances(inbox);
    // Sync snapshot (R-019, D-019): enqueue every account and every
    // transaction document, so the outbox always carries the newest
    // balances — including balances corrected by the reconcile above
    // and entries applied by older versions that never enqueued.
    // Upsert skips payloads that did not change, so a re-scan that
    // changed nothing rewrites nothing.
    await _enqueueSyncSnapshot();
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
    final accounts = await _ledger.loadAccounts();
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

  /// Handles one incoming SMS from a monitored sender, in the
  /// foreground. OTP/ad messages are ignored by the ledger.
  /// This is a fire-and-forget listener, so a failure (a corrupt
  /// ledger throws inside the apply) must be caught here.
  Future<void> _onIncomingSms(SmsRecord message) async {
    bool changed;
    try {
      changed = await _applyMessage(message);
    } catch (_) {
      return;
    }
    if (!changed || !mounted) {
      return;
    }
    // A new live bank transaction (R-020, D-020): tell the owner —
    // bank name and direction only, never an amount — and trigger an
    // upload now when online (the scheduler skips the attempt while
    // offline, and the connectivity-regain event uploads later).
    // Re-scanned old messages never notify: only live arrivals do.
    final parsed = parseTransaction(message.body);
    final bank = detectBank(message.sender, message.body);
    if (parsed != null && bank != null) {
      unawaited(
        ParadiseNotifications.instance.showTransaction(
          bankName: bankDisplayName(bank.englishName, widget.locale),
          moneyIn: parsed.amount > 0,
        ),
      );
    }
    SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
    try {
      final accounts = await _ledger.loadAccounts();
      if (mounted) {
        setState(() {
          _accounts = accounts;
        });
      }
      await _loadTransactions();
      await _loadPendingReasons();
    } catch (_) {
      // The balance reload failed; the SMS itself was already
      // applied (or safely skipped), so there is nothing to show.
    }
  }

  /// Applies one SMS to its account through the ledger. Returns true
  /// when the account balance may have changed. The SMS is routed by
  /// its account clue (R-036), so one sender with two accounts no
  /// longer sends every message to the first account; applications
  /// are serialised inside the ledger store, so a live SMS racing a
  /// re-scan cannot lose a transaction.
  ///
  /// Amounts and balances here are Rial (parseTransaction and
  /// parseBalance return Rial); display converts them to Toman.
  ///
  /// AUTOMATIC DISCOVERY (R-029, D-016): when the message belongs to
  /// an account that does not exist yet, the account is created from
  /// the message itself (see `_maybeCreateAccountFromSms`) instead of
  /// dropping the message. The sender is never a filter.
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
    if (isOtpOrAd(message.body)) {
      return false;
    }
    var account = await _ledger.findAccountForSms(
      sender: message.sender,
      body: message.body,
    );
    // A live SMS that creates a new account must reload the page
    // even when the balance ends up unchanged (the opening balance
    // already equals the stated balance, so the apply below moves
    // nothing) — otherwise the new card would not appear until the
    // next load.
    var created = false;
    if (account == null) {
      account = await _maybeCreateAccountFromSms(message);
      created = account != null;
    }
    if (account == null) {
      return false;
    }
    final transaction = parseTransaction(message.body);
    final balance = parseBalance(message.body);
    if (transaction == null && balance == null) {
      return false;
    }
    final before = account.balanceRial;
    final updated = await _ledger.applyBankSms(
      account: account,
      sender: message.sender,
      body: message.body,
      smsDateMillis: message.dateMillis,
      parsedAmount: transaction?.amount,
      statedBalance: balance,
    );
    // The transaction notification for a live SMS is raised by
    // _onIncomingSms, not here: the re-scan also applies messages,
    // and old messages must never notify (R-020, D-020).
    final changed = created || updated.balanceRial != before;
    if (changed && enqueueSync) {
      await _enqueueSyncFor(account: updated, message: message);
    }
    return changed;
  }

  /// Enqueues one applied SMS into the persistent sync outbox
  /// (R-019, D-019): the account (newest balance) and, when this SMS
  /// booked a transaction document, that document. Upsert keeps one
  /// entry per record, so a re-applied SMS never duplicates. Never
  /// throws: enqueueing must never break the apply that already
  /// landed — the snapshot after the next re-scan rebuilds anything
  /// missed here.
  Future<void> _enqueueSyncFor({
    required BankAccount account,
    required SmsRecord message,
  }) async {
    final outbox = PersistentOutbox.instance;
    try {
      outbox.upsert(bankAccountOutboxEntry(account));
    } catch (_) {
      // A bad account payload is never queued; the transaction below
      // can still queue.
    }
    try {
      final docId = _ledger.transactionDocId(
        message.sender,
        message.dateMillis,
        message.body,
      );
      final docs = await _ledger.loadDocuments();
      LedgerDocument? doc;
      for (final candidate in docs) {
        if (candidate.id == docId && candidate.kind == 'transaction') {
          doc = candidate;
          break;
        }
      }
      if (doc != null) {
        outbox.upsert(transactionOutboxEntry(doc));
      }
    } catch (_) {
      // The account entry above is already queued; the snapshot
      // after the next re-scan picks up the transaction.
    }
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
      final accounts = await _ledger.loadAccounts();
      for (final account in accounts) {
        try {
          outbox.upsert(bankAccountOutboxEntry(account));
        } catch (_) {
          continue;
        }
      }
      final docs = await _ledger.loadDocuments();
      for (final doc in docs) {
        if (doc.kind != 'transaction') {
          continue;
        }
        try {
          outbox.upsert(transactionOutboxEntry(doc));
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      // The snapshot is best-effort; the next re-scan retries it.
    }
  }

  /// Creates the account for a bank SMS that belongs to no known
  /// account yet (R-029, D-016): automatic sender discovery.
  ///
  /// The bank comes from the message BODY alone
  /// ([detectBank] with the sender as a hint only — it may be empty);
  /// the account clue comes from the body ([extractAccountClue]: a
  /// 16-digit number is the card number, anything else is the account
  /// number); the opening balance is the stated balance when the
  /// message states one, else 0 — the apply that follows corrects
  /// the balance through the ledger's bank-wins rule, and
  /// `_reconcileBalances` (R-144) corrects it from a later balance
  /// SMS. Returns null when the message is not a real bank
  /// transaction: no bank detected, or neither an amount nor a
  /// balance parses (a welcome message, for example). OTP and
  /// advertising messages are rejected before this is called and
  /// never reach it.
  ///
  /// The sender is recorded as a discovered sender when a bank is
  /// detected from its body, so the monitored-senders list keeps
  /// working as a cache for live listening — but it is never used
  /// as a filter anywhere in this file.
  Future<BankAccount?> _maybeCreateAccountFromSms(
    SmsRecord message,
  ) async {
    final bank = detectBank(message.sender, message.body);
    if (bank == null) {
      return null;
    }
    final transaction = parseTransaction(message.body);
    final balance = parseBalance(message.body);
    if (transaction == null && balance == null) {
      return null;
    }
    final clue = extractAccountClue(message.body);
    final isCard = clue != null && clue.length == 16;
    final account = await _ledger.createAccountFromSender(
      sender: message.sender,
      bankName: bank.englishName,
      clue: clue,
      cardNumber: isCard ? clue : null,
      accountNumber: isCard ? null : clue,
      openingBalance: balance ?? 0,
      smsDateMillis: message.dateMillis,
    );
    await _recordDiscoveredSender(message.sender);
    return account;
  }

  /// Records a sender whose messages detected a bank, so the
  /// monitored-senders list reflects what the app discovered.
  /// Best-effort: a failed write only loses the cache entry, never
  /// the account or the transaction — the list is never a gate.
  Future<void> _recordDiscoveredSender(String sender) async {
    if (sender.isEmpty) {
      return;
    }
    try {
      final monitored = await _ledger.loadMonitoredSenders();
      if (!monitored.contains(sender)) {
        await _ledger.saveMonitoredSenders([...monitored, sender]);
      }
    } catch (_) {
      // The cache write failed; discovery already happened.
    }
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
      final accounts = await _ledger.loadAccounts();
      if (mounted) {
        setState(() => _accounts = accounts);
      }
      await _loadTransactions();
    });
  }

  Widget _pagerDots() {
    final locale = widget.locale;
    final pageLabel =
        '${toFaDigits('${_pageIndex + 1}')} / ${toFaDigits('${_accounts.length}')}';
    // One dot per account overflows a narrow phone once there are
    // ~10+ accounts, so only a window of dots around the current page
    // is shown; the n / N label still shows the full count.
    const maxVisibleDots = 7;
    final total = _accounts.length;
    final visibleCount = total <= maxVisibleDots ? total : maxVisibleDots;
    var start = _pageIndex - visibleCount ~/ 2;
    if (start < 0) {
      start = 0;
    }
    if (start + visibleCount > total) {
      start = total - visibleCount;
    }
    // The dots follow the page direction (RTL in Persian, LTR in
    // English) and each dot jumps to its page.
    return Directionality(
      textDirection: isFaLocale(locale) ? TextDirection.rtl : TextDirection.ltr,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ...List.generate(visibleCount, (offset) {
            final index = start + offset;
            final active = index == _pageIndex;
            return GestureDetector(
              onTap: () => _pageController.animateToPage(
                index,
                duration: ParadiseMotion.standard,
                curve: ParadiseMotion.easeInOut,
              ),
              child: AnimatedContainer(
                duration: ParadiseMotion.fast,
                width: active ? 24 : 8,
                height: 8,
                margin: const EdgeInsets.symmetric(
                  horizontal: ParadiseSpacing.xs,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(ParadiseRadii.full),
                  color: active
                      ? context.paradisePalette.primary
                      : context.paradisePalette.borderStrong,
                ),
              ),
            );
          }),
          const SizedBox(width: ParadiseSpacing.md),
          Text(pageLabel,
              style: ParadiseTypography.label(context.paradisePalette)),
        ],
      ),
    );
  }

  /// Compact bank + account label for one transaction row (R-149):
  /// the bank display name and the last four digits of the card (or
  /// the account number when there is no card), so a row in the
  /// unified list always says which account the money moved on.
  /// Empty when the account is gone or has no identity at all.
  String _accountLabel(BankAccount? account) {
    if (account == null) {
      return '';
    }
    final locale = widget.locale;
    final name = bankDisplayName(account.bankName, locale);
    final number = account.cardNumber.isNotEmpty
        ? account.cardNumber
        : account.accountNumber;
    final digits = toLatinDigits(number).replaceAll(RegExp(r'\D'), '');
    final last4 = digits.isEmpty
        ? ''
        : digits.length <= 4
            ? digits
            : digits.substring(digits.length - 4);
    final masked = last4.isEmpty
        ? ''
        : '•••• ${isFaLocale(locale) ? toFaDigits(last4) : last4}';
    if (name.isEmpty) {
      return masked;
    }
    if (masked.isEmpty) {
      return name;
    }
    return '$name • $masked';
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

  Widget _buildBody() {
    if (_loading) {
      // Skeleton mirroring the real layout (bank-card hero +
      // transaction rows) instead of a bare spinner.
      return ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: const [
          ParadiseSkeletonHero(),
          SizedBox(height: ParadiseSpacing.cardGap),
          ParadiseSkeletonList(itemCount: 4),
        ],
      );
    }
    if (_accounts.isEmpty) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (_loadError != null) ...[
              const SizedBox(height: ParadiseSpacing.md),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ParadiseSpacing.pagePadding,
                ),
                child: ParadiseBanner(message: _loadError!),
              ),
            ],
            const SizedBox(height: ParadiseSpacing.xxl),
            ParadiseEmptyState(
              icon: Icons.account_balance,
              title: 'حساب بانکی ثبت نشده است',
              // Accounts are found only in bank SMS (R-029, D-016):
              // the action below scans the inbox now.
              message: _sms.supportsSms
                  ? 'حساب‌ها فقط از راه پیامک بانکی شناسایی می‌شوند؛ دکمه «بررسی پیامک» زیر را بزنید تا پیامک‌های گوشی بررسی شوند.'
                  : 'خواندن پیامک در این دستگاه در دسترس نیست.',
              actionLabel: _sms.supportsSms ? 'بررسی پیامک' : null,
              onAction: _sms.supportsSms
                  ? () {
                      _refresh();
                    }
                  : null,
            ),
            if (_sms.supportsSms && !_permissionGranted) ...[
              const SizedBox(height: ParadiseSpacing.lg),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ParadiseSpacing.pagePadding,
                ),
                child: ParadiseBanner(
                  message:
                      'برای خواندن پیامک‌های بانکی، دسترسی پیامک لازم است.',
                  actionLabel: 'اعطای دسترسی',
                  onAction: _openDetectedSenders,
                ),
              ),
            ],
          ],
        ),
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
      // The scan button (R-029): re-scans the inbox on demand.
      // Pull-to-refresh does the same thing; the button is the
      // visible affordance, and its loading spinner is the
      // feedback while a scan runs.
      if (_sms.supportsSms) ...[
        const SizedBox(height: ParadiseSpacing.md),
        ParadiseButton(
          label: 'بررسی پیامک',
          icon: Icons.sms_outlined,
          loading: _scanning,
          fullWidth: true,
          onPressed: () {
            _refresh();
          },
        ),
      ],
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
              // Reversed only in Persian. In English it was
              // reversed too, so the dots disagreed with the page
              // position.
              reverse: isFaLocale(widget.locale),
              itemCount: _accounts.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) {
                final account = _accounts[index];
                return Align(
                  // Centre the card inside the pager box so a
                  // short card never leaves all the empty space
                  // at the bottom.
                  alignment: Alignment.center,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ParadiseSpacing.xs,
                    ),
                    child: ParadiseBankCard(
                      key: _cardKeys.putIfAbsent(account.id, () => GlobalKey()),
                      account: account,
                      locale: widget.locale,
                      onTap: () => _openHistory(account),
                      onRefresh: _refresh,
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
      Text(
        'با کشیدن به پایین، پیامک‌ها دوباره بررسی می‌شوند.',
        style: ParadiseTypography.caption(context.paradisePalette),
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: ParadiseSpacing.xs),
      // Accounts arrive ONLY through bank SMS, discovered
      // automatically from the message body (R-029, D-016).
      // The populated page says so, so the space under the card
      // is not read as a missing button.
      Text(
        'حساب جدید به‌صورت خودکار از روی پیامک بانکی ساخته می‌شود؛ افزودن دستی حساب وجود ندارد.',
        style: ParadiseTypography.caption(context.paradisePalette),
        textAlign: TextAlign.center,
      ),
    ];
    // One empty-state item when there is no transaction yet, so the
    // list section never reads as a missing list.
    final rowCount = _transactions.isEmpty ? 1 : _transactions.length;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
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
                onTap: () => _openReasonSheet(doc),
              ),
            );
          }
          return footer[index - header.length - rowCount];
        },
      ),
    );
  }
}
