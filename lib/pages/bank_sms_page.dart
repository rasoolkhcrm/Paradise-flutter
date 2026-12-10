// Bank SMS review page (old R-166, R-179, R-186).
//
// The review queue has its OWN page (Bank SMS, reached from the
// Assets tab and from the Bank Accounts page), instead of living
// at the bottom of the bank-accounts page. Three clear views:
// needs review / recorded / rejected — with bank, date, amount
// and narrative visible for pending items. The list is grouped
// by Jalali day with per-day in/out sums; each row is a card.
// Tapping a row opens the shared reason sheet (fast actions:
// set the reason, link to a deal or an obligation, reject).
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';

/// The Bank SMS review queue, in three views.
class BankSmsPage extends StatefulWidget {
  const BankSmsPage({super.key, this.ledger, this.phase5Store});

  /// Injectable for tests; defaults to the real store.
  final LedgerStore? ledger;

  /// When present, the reason sheet offers the classification
  /// links (old R-102, R-128, R-154).
  final Phase5Store? phase5Store;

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
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final docs = await _ledger.loadDocuments();
    final pending = await _ledger.pendingReasonDocuments();
    final txs = docs.where((d) => d.kind == 'transaction').toList()
      ..sort(
        (a, b) => (b.smsDateMillis ?? b.createdAtMillis).compareTo(
          a.smsDateMillis ?? a.createdAtMillis,
        ),
      );
    if (!mounted) return;
    setState(() {
      _documents = txs;
      _pending = pending;
      _loading = false;
    });
  }

  List<LedgerDocument> get _needsReview {
    final pendingIds = _pending.map((d) => d.id).toSet();
    return _documents
        .where((d) => pendingIds.contains(d.id) && !d.rejected)
        .toList();
  }

  List<LedgerDocument> get _recorded {
    return _documents
        .where(
          (d) =>
              !d.rejected &&
              (d.reason.isNotEmpty ||
                  d.isOwnTransfer ||
                  d.dealId.isNotEmpty ||
                  d.dueId.isNotEmpty),
        )
        .toList();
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
      appBar: AppBar(
        title: const Text('پیامک‌های بانکی'),
        centerTitle: true,
        bottom: TabBar(
          controller: _tabs,
          tabs: [
            Tab(text: 'نیازمند بررسی (${toFaDigits('${_needsReview.length}')})'),
            Tab(text: 'ثبت‌شده (${toFaDigits('${_recorded.length}')})'),
            Tab(text: 'ردشده (${toFaDigits('${_rejected.length}')})'),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : TabBarView(
              controller: _tabs,
              children: [
                _reviewList(_needsReview, 'تراکنشی در انتظار بررسی نیست.'),
                _reviewList(_recorded, 'هنوز تراکنشی ثبت نشده است.'),
                _reviewList(_rejected, 'تراکنش ردشده‌ای نیست.'),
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
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    day,
                    style: ParadiseTypography.title(context.paradisePalette),
                  ),
                  Text(
                    'ورودی ${formatToman(inRial)} • خروجی ${formatToman(outRial)}',
                    style: ParadiseTypography.caption(context.paradisePalette),
                  ),
                ],
              ),
            ),
            for (final doc in dayDocs)
              ParadiseTransactionRow(
                doc: doc,
                accountLabel: '',
                locale: 'fa',
                onTap: () => _openReason(doc),
              ),
          ],
        );
      },
    );
  }
}
