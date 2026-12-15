// Bank SMS review page (old R-166, R-179, R-186).
//
// The review queue has its OWN page (Bank SMS, reached from the
// Assets tab and from the Bank Accounts page), instead of living
// at the bottom of the bank-accounts page. Four clear views:
// needs review / recorded / historical / rejected — with bank,
// date, amount and narrative visible for pending items. Only
// SMS transactions live here (audit F-19): a manual entry is
// never counted as a پیامک, and historical pre-install SMS
// with no reason have their own tab instead of vanishing while
// the subtitle claims everything was reviewed. The list is
// grouped by Jalali day with per-day in/out sums (shared
// countable-money definition); each row is a card.
// Tapping a row opens the shared reason sheet (fast actions:
// set the reason, link to a deal or an obligation, reject).
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/accounting_models.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// The Bank SMS review queue, in three views.
class BankSmsPage extends StatefulWidget {
  const BankSmsPage({
    super.key,
    this.ledger,
    this.phase5Store,
    this.initialTab = 0,
    this.autoOpenReasonForNewestPending = false,
  });

  /// Injectable for tests; defaults to the real store.
  final LedgerStore? ledger;

  /// When present, the reason sheet offers the classification
  /// links (old R-102, R-128, R-154).
  final Phase5Store? phase5Store;

  /// Which view opens first: 0 needs review, 1 recorded,
  /// 2 historical, 3 rejected. The dashboard needs-action card
  /// opens 0 (R-184); the notification deep-link (R-244) opens
  /// 0 too.
  final int initialTab;

  /// Notification deep-link (R-345): when true, the reason sheet
  /// for the newest pending transaction opens by itself as soon
  /// as the list loads — tapping the persistent notification or
  /// its «ثبت دلیل» action lands directly on adding the reason
  /// for that transaction. No pending transaction: the page
  /// simply opens, nothing is invented.
  final bool autoOpenReasonForNewestPending;

  @override
  State<BankSmsPage> createState() => _BankSmsPageState();
}

class _BankSmsPageState extends State<BankSmsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late final LedgerStore _ledger =
      widget.ledger ?? LedgerStore(backend: JsonStore());
  List<LedgerDocument> _documents = [];
  List<LedgerDocument> _pending = [];
  List<LedgerDocument> _historical = [];
  Map<String, BankAccount> _accountsById = {};
  bool _loading = true;
  String? _loadError;

  /// The R-345 auto-opened reason sheet fires once, not on
  /// every reload of this page.
  bool _autoOpenedReason = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 4,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 3),
    );
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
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
    final docs = await _ledger.loadDocuments();
    final pending = await _ledger.pendingReasonDocuments();
    final historical = await _ledger.historicalUnreasonedDocuments();
    final accounts = await _ledger.loadAccounts();
    // SMS transactions only (audit F-19): manual entries are
    // not پیامک and never enter these tabs or the count.
    final txs =
        docs.where((d) => d.kind == 'transaction' && d.source == 'sms').toList()
          ..sort(
            (a, b) => (b.smsDateMillis ?? b.createdAtMillis).compareTo(
              a.smsDateMillis ?? a.createdAtMillis,
            ),
          );
    if (!mounted) return;
    setState(() {
      _documents = txs;
      _pending = pending;
      _historical = historical;
      _accountsById = {for (final a in accounts) a.id: a};
      _loading = false;
    });
    // R-345: land directly on the add-reason sheet for the
    // newest pending transaction, once. _needsReview is
    // newest-first (the documents sort above).
    if (widget.autoOpenReasonForNewestPending &&
        !_autoOpenedReason &&
        _needsReview.isNotEmpty) {
      _autoOpenedReason = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openReason(_needsReview.first);
      });
    }
  }

  List<LedgerDocument> get _needsReview {
    final pendingIds = _pending.map((d) => d.id).toSet();
    return _documents
        .where((d) => pendingIds.contains(d.id) && !d.rejected)
        .toList();
  }

  List<LedgerDocument> get _recorded {
    final pendingIds = _pending.map((d) => d.id).toSet();
    final historicalIds = _historical.map((d) => d.id).toSet();
    return _documents
        .where(
          (d) =>
              !d.rejected &&
              !pendingIds.contains(d.id) &&
              !historicalIds.contains(d.id),
        )
        .toList();
  }

  String _bankLabel(LedgerDocument doc) {
    final account = _accountsById[doc.accountId];
    if (account == null) return '';
    return bankDisplayName(account.bankName, 'fa');
  }

  List<LedgerDocument> get _rejected {
    return _documents.where((d) => d.rejected).toList();
  }

  /// Groups documents by Jalali day label, newest day first.
  List<(String, List<LedgerDocument>)> _groupByDay(
    List<LedgerDocument> docs,
  ) {
    final groups = <String, List<LedgerDocument>>{};
    for (final doc in docs) {
      final day = formatJalaliDateMillis(
        doc.smsDateMillis ?? doc.createdAtMillis,
      );
      groups.putIfAbsent(day, () => []).add(doc);
    }
    final days = groups.keys.toList();
    // The documents are already newest-first, so the first day
    // seen is the newest; keep insertion order.
    return days.map((day) => (day, groups[day]!)).toList();
  }

  Future<void> _openReason(LedgerDocument doc) async {
    final changed = await showTransactionReasonSheet(
      context: context,
      ledger: _ledger,
      doc: doc,
      phase5Store: widget.phase5Store,
    );
    if (changed && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'پیامک‌های بانکی',
        subtitle: _loading
            ? null
            : _needsReview.isNotEmpty
                ? '${toFaDigits('${_needsReview.length}')} تراکنش در انتظار دلیل'
                : _historical.isNotEmpty
                    // Honest subtitle (audit F-19): historical
                    // unreasoned SMS exist, so never claim all
                    // reviewed while they sit in their tab.
                    ? 'تراکنش جدیدی در انتظار دلیل نیست؛ ${toFaDigits('${_historical.length}')} تراکنش قدیمی بدون دلیل است'
                    : 'همهٔ تراکنش‌ها بررسی شده‌اند',
      ),
      body: _loadError != null && !_loading
          ? Center(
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
            )
          : _loading
              // Skeleton mirroring the grouped list (one day card +
              // rows) instead of a bare spinner.
              ? ListView(
                  padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
                  children: const [
                    ParadiseSkeletonCard(),
                    SizedBox(height: ParadiseSpacing.cardGap),
                    ParadiseSkeletonList(itemCount: 4),
                  ],
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.sm,
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          const ParadiseLivePill(),
                          const Spacer(),
                          Text(
                            '${toFaDigits('${_documents.length}')} پیامک',
                            style: ParadiseTypography.caption(
                              context.paradisePalette,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        ParadiseSpacing.pagePadding,
                        0,
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.md,
                      ),
                      child: ParadiseSegmentedTabs(
                        tabs: [
                          ParadiseSegmentedTab(
                            label:
                                'بررسی (${toFaDigits('${_needsReview.length}')})',
                          ),
                          ParadiseSegmentedTab(
                            label:
                                'ثبت‌شده (${toFaDigits('${_recorded.length}')})',
                          ),
                          ParadiseSegmentedTab(
                            label:
                                'قدیمی (${toFaDigits('${_historical.length}')})',
                          ),
                          ParadiseSegmentedTab(
                            label:
                                'ردشده (${toFaDigits('${_rejected.length}')})',
                          ),
                        ],
                        selectedIndex: _tabs.index,
                        onChanged: (index) => _tabs.animateTo(index),
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabs,
                        children: [
                          _reviewList(
                            _needsReview,
                            'تراکنشی در انتظار بررسی نیست.',
                          ),
                          _reviewList(_recorded, 'هنوز تراکنشی ثبت نشده است.'),
                          _reviewList(
                            _historical,
                            'تراکنش قدیمی بدون دلیلی نیست.',
                          ),
                          _reviewList(_rejected, 'تراکنش ردشده‌ای نیست.'),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _reviewList(List<LedgerDocument> docs, String emptyMessage) {
    if (docs.isEmpty) {
      return Center(
        child: ParadiseEmptyState(
          icon: Icons.sms_outlined,
          title: emptyMessage,
        ),
      );
    }
    final groups = _groupByDay(docs);
    return ListView.builder(
      padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
      itemCount: groups.length,
      itemBuilder: (context, groupIndex) {
        final (day, dayDocs) = groups[groupIndex];
        var inRial = 0;
        var outRial = 0;
        for (final doc in dayDocs) {
          // Shared countable-money definition (audit F-09):
          // own transfers and rejected transactions are neither
          // income nor expense in the day sums.
          if (!countsAsIncomeExpense(doc)) {
            continue;
          }
          if (doc.amountRial >= 0) {
            inRial += doc.amountRial;
          } else {
            outRial += -doc.amountRial;
          }
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(
                top: ParadiseSpacing.md,
                bottom: ParadiseSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    day,
                    style: ParadiseTypography.heading(
                      context.paradisePalette,
                    ),
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  Wrap(
                    spacing: ParadiseSpacing.sm,
                    runSpacing: ParadiseSpacing.sm,
                    children: [
                      // P-3: a zero total shows as a lone "۰" dot
                      // and adds no information — a day with no
                      // incoming (or outgoing) money shows no chip
                      // for that direction.
                      if (inRial > 0)
                        ParadiseStatChip(
                          label: 'ورودی',
                          value: formatToman(inRial),
                          icon: Icons.arrow_downward,
                          isMoney: true,
                          success: true,
                        ),
                      if (outRial > 0)
                        ParadiseStatChip(
                          label: 'خروجی',
                          value: formatToman(outRial),
                          icon: Icons.arrow_upward,
                          isMoney: true,
                          danger: true,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            for (final (docIndex, doc) in dayDocs.indexed)
              ParadiseStaggeredEntrance(
                // Capped so a long list never waits seconds for
                // a row scrolled into view to appear.
                index: (groupIndex * 4 + docIndex) % 8,
                child: ParadiseTransactionRow(
                  doc: doc,
                  // The row names its bank (audit F-19): the page
                  // promises bank + date + amount per row.
                  accountLabel: _bankLabel(doc),
                  locale: 'fa',
                  isNew: _pending.any((d) => d.id == doc.id),
                  onTap: () => _openReason(doc),
                ),
              ),
          ],
        );
      },
    );
  }
}
