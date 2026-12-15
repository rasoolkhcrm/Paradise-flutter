// Deals module (R-015, R-016; old R-042..R-044, R-097..R-100,
// R-102, R-103, R-169, R-177).
//
// A simple book (old R-097): one form — file by code/title, kind,
// final price, total commission with the automatic half split,
// buyer/seller names as plain text, notes. No person records on
// the deal itself. List cards carry a commission donut showing
// received versus remaining (old R-098). A deal completes only
// when the commission is fully received and the file is archived
// (old R-169); cancelling returns the file to available (old
// R-100). Partial commission can be scheduled as a cheque or an
// installment plan for the remainder (old R-103).
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/accounting/transaction_titles.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/reason_sheet.dart';

const Map<String, String> _kindLabels = {
  'buy': 'خرید',
  'sell': 'فروش',
  'rent': 'اجاره',
};

/// Status tag role per deal status. The tag carries the label as
/// text, never colour alone.
ParadiseTagRole _statusRole(String status) {
  return switch (status) {
    'completed' => ParadiseTagRole.primary,
    'cancelled' => ParadiseTagRole.danger,
    'draft' => ParadiseTagRole.warning,
    _ => ParadiseTagRole.success,
  };
}

String _statusLabel(String status) {
  return switch (status) {
    'completed' => 'تکمیل‌شده',
    'cancelled' => 'لغوشده',
    'draft' => 'پیش‌نویس',
    _ => 'فعال',
  };
}

class DealsPage extends StatefulWidget {
  const DealsPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<DealsPage> createState() => _DealsPageState();
}

class _DealsPageState extends State<DealsPage> {
  List<Deal> _deals = [];
  List<PropertyFile> _properties = [];
  bool _loading = true;
  String? _loadError;

  /// List filters and sort (old R-177): kind and status narrow the
  /// list; sort orders it by date or commission.
  String _kindFilter = 'all';
  String _statusFilter = 'all';
  String _sort = 'newest';

  List<Deal> get _visibleDeals {
    final visible = _deals.where((deal) {
      if (_kindFilter != 'all' && deal.kind != _kindFilter) {
        return false;
      }
      if (_statusFilter != 'all' && deal.status != _statusFilter) {
        return false;
      }
      return true;
    }).toList();
    switch (_sort) {
      case 'oldest':
        visible.sort((a, b) => a.createdAtMillis.compareTo(b.createdAtMillis));
      case 'commissionHigh':
        visible.sort(
          (a, b) => b.totalCommissionRial.compareTo(a.totalCommissionRial),
        );
      case 'commissionLow':
        visible.sort(
          (a, b) => a.totalCommissionRial.compareTo(b.totalCommissionRial),
        );
      case 'newest':
      default:
        visible.sort((a, b) => b.createdAtMillis.compareTo(a.createdAtMillis));
    }
    return visible;
  }

  @override
  void initState() {
    super.initState();
    _load();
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
    final deals = await widget.store.loadDeals();
    final properties = await widget.store.loadProperties();
    if (!mounted) return;
    setState(() {
      _deals = deals;
      _properties = properties;
      _loading = false;
    });
  }

  Future<void> _openForm() async {
    final available =
        _properties.where((p) => p.status == 'available').toList();
    if (available.isEmpty) {
      showParadiseSnackBar(
        context,
        'اول یک فایل ملکی فعال بسازید.',
        isError: true,
      );
      return;
    }
    final changed = await Navigator.of(context).push<bool>(
      paradisePageRoute(
        (_) => DealFormPage(store: widget.store, properties: available),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _openDetail(Deal deal) async {
    final changed = await Navigator.of(context).push<bool>(
      paradisePageRoute(
        (_) => DealDetailPage(store: widget.store, deal: deal),
      ),
    );
    if (changed == true) await _load();
  }

  /// How many sheet filters narrow the list right now (status, a
  /// non-default sort): the count badge on the filter button.
  int get _activeFilterCount =>
      (_statusFilter != 'all' ? 1 : 0) + (_sort != 'newest' ? 1 : 0);

  /// The filter sheet (R-332 stage 8): status and sort live here,
  /// never as a chip wall on the page — the kind switcher above
  /// the list is the one segmented control, exactly like
  /// Obligations (stage 6). Choices apply live; «نمایش نتایج»
  /// closes, «حذف فیلترها» clears and closes.
  Future<void> _openFilterSheet() async {
    await showParadiseSheet<void>(
      context: context,
      title: 'فیلتر معامله‌ها',
      child: StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final palette = sheetContext.paradisePalette;
          void apply(VoidCallback change) {
            setState(change);
            setSheetState(() {});
          }

          Widget label(String text) => Padding(
                padding: const EdgeInsetsDirectional.only(
                  top: ParadiseSpacing.lg,
                  bottom: ParadiseSpacing.sm,
                ),
                child: Text(
                  text,
                  style: ParadiseTypography.label(palette).copyWith(
                    color: palette.textHeading,
                    fontSize: 13.5,
                  ),
                ),
              );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'وضعیت و مرتب‌سازی را انتخاب کنید.',
                style: ParadiseTypography.secondary(palette),
              ),
              label('وضعیت'),
              ParadiseChipRow(
                children: [
                  for (final status in const [
                    ('all', 'همهٔ وضعیت‌ها'),
                    ('draft', 'پیش‌نویس'),
                    ('active', 'فعال'),
                    ('completed', 'تکمیل‌شده'),
                    ('cancelled', 'لغوشده'),
                  ])
                    ParadiseChip(
                      label: status.$2,
                      selected: _statusFilter == status.$1,
                      onSelected: (_) => apply(() => _statusFilter = status.$1),
                    ),
                ],
              ),
              label('مرتب‌سازی'),
              ParadiseChipRow(
                children: [
                  for (final sort in const [
                    ('newest', 'جدیدترین'),
                    ('oldest', 'قدیمی‌ترین'),
                    ('commissionHigh', 'کمیسیون بیشتر'),
                    ('commissionLow', 'کمیسیون کمتر'),
                  ])
                    ParadiseChip(
                      label: sort.$2,
                      selected: _sort == sort.$1,
                      onSelected: (_) => apply(() => _sort = sort.$1),
                    ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.xl),
              Row(
                children: [
                  Expanded(
                    child: ParadiseButton(
                      label: 'حذف فیلترها',
                      variant: ParadiseButtonVariant.outline,
                      fullWidth: true,
                      onPressed: () {
                        setState(() {
                          _statusFilter = 'all';
                          _sort = 'newest';
                        });
                        Navigator.of(sheetContext).pop();
                      },
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: ParadiseButton(
                      label: 'نمایش نتایج',
                      fullWidth: true,
                      onPressed: () => Navigator.of(sheetContext).pop(),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  static const _kindTabs = <(String, String, IconData)>[
    ('all', 'همه', Icons.handshake_outlined),
    ('buy', 'خرید', Icons.shopping_bag_outlined),
    ('sell', 'فروش', Icons.sell_outlined),
    ('rent', 'اجاره', Icons.key_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final visible = _visibleDeals;
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'معامله‌ها',
        subtitle: _loading || _deals.isEmpty
            ? null
            : '${toFaDigits('${_deals.length}')} معامله',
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
              ? const Padding(
                  padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
                  child: ParadiseSkeletonList(itemCount: 5),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.sm,
                        ParadiseSpacing.pagePadding,
                        ParadiseSpacing.md,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: ParadiseSegmentedTabs(
                              tabs: [
                                for (final kind in _kindTabs)
                                  ParadiseSegmentedTab(
                                    label: kind.$2,
                                    icon: kind.$3,
                                  ),
                              ],
                              selectedIndex: _kindTabs
                                  .indexWhere((k) => k.$1 == _kindFilter),
                              onChanged: (index) => setState(
                                () => _kindFilter = _kindTabs[index].$1,
                              ),
                            ),
                          ),
                          const SizedBox(width: ParadiseSpacing.sm),
                          ParadiseFilterButton(
                            activeCount: _activeFilterCount,
                            onPressed: _openFilterSheet,
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: visible.isEmpty
                          ? LayoutBuilder(
                              builder: (context, constraints) {
                                return SingleChildScrollView(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: constraints.maxHeight,
                                    ),
                                    child: Center(
                                      child: ParadiseEmptyState(
                                        icon: Icons.handshake_outlined,
                                        title: _deals.isEmpty
                                            ? 'معامله‌ای نیست'
                                            : 'معامله‌ای با این فیلتر نیست',
                                        message: _deals.isEmpty
                                            ? 'اولین معامله را از همین‌جا ثبت کنید.'
                                            : 'فیلترها را تغییر دهید تا معامله‌های بیشتری دیده شوند.',
                                        actionLabel: _deals.isEmpty
                                            ? 'معاملهٔ جدید'
                                            : 'حذف فیلترها',
                                        onAction: _deals.isEmpty
                                            ? _openForm
                                            : () => setState(() {
                                                  _kindFilter = 'all';
                                                  _statusFilter = 'all';
                                                  _sort = 'newest';
                                                }),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            )
                          : ListView.builder(
                              padding: const EdgeInsetsDirectional.fromSTEB(
                                ParadiseSpacing.pagePadding,
                                0,
                                ParadiseSpacing.pagePadding,
                                ParadiseSpacing.fabClearance,
                              ),
                              itemCount: visible.length,
                              itemBuilder: (context, index) {
                                final deal = visible[index];
                                // Zero commission is not 100% received
                                // (audit F-41): the donut stays empty
                                // and shows a dash.
                                final received = deal.totalCommissionRial == 0
                                    ? 0.0
                                    : deal.receivedCommissionRial /
                                        deal.totalCommissionRial;
                                return ParadiseStaggeredEntrance(
                                  index: index % 8,
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: ParadiseSpacing.cardGap,
                                    ),
                                    child: ParadiseCard(
                                      onTap: () => _openDetail(deal),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              // Commission donut (old R-098).
                                              SizedBox(
                                                width: 52,
                                                height: 52,
                                                child: Stack(
                                                  alignment: Alignment.center,
                                                  children: [
                                                    CircularProgressIndicator(
                                                      value: received
                                                          .clamp(0, 1)
                                                          .toDouble(),
                                                      color: palette.primary,
                                                      backgroundColor:
                                                          palette.surface2,
                                                      strokeWidth: 6,
                                                    ),
                                                    Text(
                                                      deal.totalCommissionRial ==
                                                              0
                                                          ? '—'
                                                          : toFaDigits(
                                                              '${(received.clamp(0, 1) * 100).round()}٪',
                                                            ),
                                                      style: ParadiseTypography
                                                              .caption(palette)
                                                          .copyWith(
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(
                                                width: ParadiseSpacing.md,
                                              ),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      '${_kindLabels[deal.kind] ?? deal.kind} — فایل ${toFaDigits(deal.propertyCode)}',
                                                      style: ParadiseTypography
                                                          .cardTitle(palette),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                    const SizedBox(
                                                      height: ParadiseSpacing
                                                          .hairline,
                                                    ),
                                                    Text(
                                                      phase5Date(
                                                        deal.createdAtMillis,
                                                      ),
                                                      style: ParadiseTypography
                                                          .caption(palette),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(
                                                width: ParadiseSpacing.sm,
                                              ),
                                              ParadiseTag(
                                                label:
                                                    _statusLabel(deal.status),
                                                role: _statusRole(deal.status),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(
                                            height: ParadiseSpacing.md,
                                          ),
                                          const Divider(height: 1),
                                          const SizedBox(
                                            height: ParadiseSpacing.sm,
                                          ),
                                          _dealMoneyRow(
                                            context,
                                            'قیمت نهایی',
                                            ParadiseBalanceText(
                                              amountRial: deal.finalPriceRial,
                                              style: ParadiseTypography.body(
                                                palette,
                                              ).copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          _dealMoneyRow(
                                            context,
                                            'کمیسیون دریافتی',
                                            Wrap(
                                              children: [
                                                ParadiseBalanceText(
                                                  amountRial: deal
                                                      .receivedCommissionRial,
                                                  style:
                                                      ParadiseTypography.body(
                                                    palette,
                                                  ).copyWith(
                                                    color: palette.success,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                                Text(
                                                  ' از ',
                                                  style: ParadiseTypography
                                                      .caption(palette),
                                                ),
                                                ParadiseBalanceText(
                                                  amountRial:
                                                      deal.totalCommissionRial,
                                                  style:
                                                      ParadiseTypography.body(
                                                    palette,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
      // The centred gradient pill FAB, like files/obligations.
      // Hidden while genuinely empty — the empty state carries
      // the one «معاملهٔ جدید» CTA.
      floatingActionButton: _loading || _deals.isEmpty
          ? null
          : ParadisePillFab(label: 'معاملهٔ جدید', onPressed: _openForm),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }
}

/// Label + value row inside a deal card (label at the reading
/// start, value after it, wrapping instead of overflowing).
Widget _dealMoneyRow(BuildContext context, String label, Widget value) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: ParadiseTypography.label(context.paradisePalette),
          ),
        ),
        Expanded(child: value),
      ],
    ),
  );
}

/// Deal form (old R-097, R-042, R-102, R-103).
///
/// Creates a new deal, or edits an existing draft: the total
/// commission stays editable on a draft (old R-103), so a partial
/// SMS commission can grow to its real total. The deal date is
/// settable with a picker (old R-042) instead of always "now".
/// The owner can also pick an unlinked accepted commission
/// transaction from the ledger (old R-102, reverse flow): the
/// picked transaction becomes the deal's first bank receipt and is
/// linked to the deal, instead of always creating a new draft
/// from an SMS.
class DealFormPage extends StatefulWidget {
  const DealFormPage({
    super.key,
    required this.store,
    required this.properties,
    this.existing,
    this.ledger,
    this.now,
  });

  final Phase5Store store;
  final List<PropertyFile> properties;

  /// The draft being edited; null for a new deal.
  final Deal? existing;

  /// Ledger for the commission-transaction picker. Defaults to the
  /// SharedPreferences-backed store.
  final LedgerStore? ledger;

  /// Clock for the default deal date (old R-042's "today").
  /// Injectable so tests and the golden harness can pin "today" —
  /// the same pattern as the dashboard, obligations and assets
  /// pages; the deal_form goldens used to bake in whatever the
  /// real clock said and went stale the day the calendar moved
  /// (found by CI 2026-12-13, R-336 round). Null is the real clock.
  final DateTime Function()? now;

  @override
  State<DealFormPage> createState() => _DealFormPageState();
}

class _DealFormPageState extends State<DealFormPage> {
  late String _propertyId;
  String _kind = 'sell';
  final _finalPrice = TextEditingController();
  final _commission = TextEditingController();

  // Exact Rial seeds behind the money fields: the fields show
  // Toman truncated for display, and an untouched field must
  // re-save the exact stored Rial, never truncated-Toman x 10.
  // Picking a commission transaction re-seeds the commission
  // field with that transaction's exact Rial amount.
  String _finalPriceSeedText = '';
  int? _finalPriceSeedRial;
  String _commissionSeedText = '';
  int? _commissionSeedRial;
  final _buyer = TextEditingController();
  final _seller = TextEditingController();
  final _notes = TextEditingController();
  bool _saving = false;

  /// The deal date (old R-042): settable, defaults to today (or
  /// the draft's date when editing).
  late DateTime _dealDate;

  /// The ledger transaction picked as this deal's commission
  /// (old R-102, reverse flow); null when none is picked.
  LedgerDocument? _linkedDoc;

  LedgerStore get _ledger => widget.ledger ?? LedgerStore(backend: JsonStore());

  /// The file this deal belongs to, or null when it is not in the
  /// list the form was opened with (R-340). There is deliberately
  /// NO fallback to the first file: a deal whose file is missing
  /// must fail visibly, never silently attach to another file.
  PropertyFile? get _selectedProperty => widget.properties
      .where((p) => p.id == (widget.existing?.propertyId ?? _propertyId))
      .firstOrNull;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    // A new deal starts on the first available file (the dropdown
    // shows it, so the choice is visible). An empty list leaves
    // the id empty and the form reports the missing file instead
    // of crashing or silently picking another file (R-340).
    _propertyId = existing?.propertyId ??
        (widget.properties.isEmpty ? '' : widget.properties.first.id);
    _kind = existing?.kind ?? 'sell';
    _dealDate = existing == null
        ? (widget.now?.call() ?? DateTime.now())
        : DateTime.fromMillisecondsSinceEpoch(existing.createdAtMillis);
    if (existing != null) {
      _finalPrice.text = (existing.finalPriceRial ~/ 10).toString();
      _commission.text = (existing.totalCommissionRial ~/ 10).toString();
      _buyer.text = existing.buyerName;
      _seller.text = existing.sellerName;
      _notes.text = existing.notes;
    }
    _finalPriceSeedText = _finalPrice.text;
    _finalPriceSeedRial = existing?.finalPriceRial;
    _commissionSeedText = _commission.text;
    _commissionSeedRial = existing?.totalCommissionRial;
  }

  @override
  void dispose() {
    _finalPrice.dispose();
    _commission.dispose();
    _buyer.dispose();
    _seller.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// Picks an unlinked accepted commission transaction from the
  /// ledger (old R-102): the picked amount seeds the total
  /// commission, which stays editable afterwards (old R-103).
  Future<void> _pickCommissionTransaction() async {
    final docs = await _ledger.loadUnlinkedCommissionTransactions();
    if (!mounted) return;
    if (docs.isEmpty) {
      showParadiseSnackBar(
        context,
        'تراکنش کمیسیونِ بدون اتصال نیست.',
        isError: true,
      );
      return;
    }
    final picked = await showParadiseDialog<LedgerDocument>(
      context: context,
      builder: (context) => ParadiseDialog(
        title: 'تراکنش کمیسیون',
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: docs.length,
            itemBuilder: (context, index) {
              final doc = docs[index];
              return ParadisePickerRow(
                icon: Icons.receipt_long_outlined,
                title: formatTomanWithUnit(doc.amountRial),
                subtitle: ('${phase5Date(doc.smsDateMillis ?? doc.createdAtMillis)}'
                    '${doc.reason.isNotEmpty ? ' • ${doc.reason}' : ''}'
                    // R-270: a stored English description key shows
                    // its Persian title here, like everywhere else.
                    '${doc.description.isNotEmpty ? ' • ${displayTransactionTitle(doc.description, kind: doc.kind)}' : ''}'),
                onTap: () => Navigator.of(context).pop(doc),
              );
            },
          ),
        ),
        actions: [
          ParadiseButton(
            label: 'انصراف',
            variant: ParadiseButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
    if (picked == null) return;
    setState(() {
      _linkedDoc = picked;
      _commission.text = (picked.amountRial ~/ 10).toString();
      _commissionSeedText = _commission.text;
      _commissionSeedRial = picked.amountRial;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final finalPrice = readTomanFieldPreserving(
      context,
      _finalPrice,
      seededText: _finalPriceSeedText,
      seededRial: _finalPriceSeedRial,
    );
    if (finalPrice == null) return;
    final commission = readTomanFieldPreserving(
      context,
      _commission,
      seededText: _commissionSeedText,
      seededRial: _commissionSeedRial,
    );
    if (commission == null) return;
    final existing = widget.existing;
    final now = DateTime.now().millisecondsSinceEpoch;
    final dealDateMillis =
        DateTime(_dealDate.year, _dealDate.month, _dealDate.day)
            .millisecondsSinceEpoch;
    // The total can never drop below what was already received
    // (old R-103).
    final alreadyReceived = existing?.receivedCommissionRial ?? 0;
    if (commission < alreadyReceived) {
      showParadiseSnackBar(
        context,
        'کمیسیون کل نمی‌تواند کمتر از دریافتی باشد.',
        isError: true,
      );
      return;
    }
    final linked = _linkedDoc;
    if (linked != null && linked.amountRial > commission - alreadyReceived) {
      showParadiseSnackBar(
        context,
        'مبلغ تراکنش انتخاب‌شده بیشتر از ماندهٔ کمیسیون است.',
        isError: true,
      );
      return;
    }
    final property = _selectedProperty;
    if (property == null) {
      // R-340: never attach the deal to a different file.
      showParadiseSnackBar(
        context,
        'فایل این معامله پیدا نشد.',
        isError: true,
      );
      return;
    }
    final receipts = <CommissionReceipt>[
      ...?existing?.receipts,
      if (linked != null)
        CommissionReceipt(
          id: newPhase5Id('rcpt'),
          amountRial: linked.amountRial,
          dateMillis: linked.smsDateMillis ?? now,
          kind: 'bank',
          transactionId: linked.id,
        ),
    ];
    setState(() => _saving = true);
    final deal = existing?.copyWith(
          kind: _kind,
          finalPriceRial: finalPrice,
          totalCommissionRial: commission,
          buyerName: _buyer.text.trim(),
          // Rename keeps identity; first name mints it (F-28).
          buyerPersonId: _buyer.text.trim().isEmpty
              ? ''
              : existing.buyerPersonId.isNotEmpty
                  ? existing.buyerPersonId
                  : personIdForName(_buyer.text.trim()),
          sellerName: _seller.text.trim(),
          sellerPersonId: _seller.text.trim().isEmpty
              ? ''
              : existing.sellerPersonId.isNotEmpty
                  ? existing.sellerPersonId
                  : personIdForName(_seller.text.trim()),
          notes: _notes.text.trim(),
          // Saving a draft's supplementary info activates it
          // (R-351): a draft must never be a dead end.
          status: existing.status == 'draft' ? 'active' : existing.status,
          receipts: receipts,
          createdAtMillis: dealDateMillis,
          updatedAtMillis: now,
        ) ??
        Deal(
          id: newPhase5Id('deal'),
          propertyId: property.id,
          propertyCode: property.code,
          kind: _kind,
          finalPriceRial: finalPrice,
          totalCommissionRial: commission,
          buyerName: _buyer.text.trim(),
          buyerPersonId: personIdForName(_buyer.text.trim()),
          sellerName: _seller.text.trim(),
          sellerPersonId: personIdForName(_seller.text.trim()),
          notes: _notes.text.trim(),
          status: 'active',
          receipts: receipts,
          createdAtMillis: dealDateMillis,
          updatedAtMillis: now,
        );
    await widget.store.upsertDeal(deal);
    if (linked != null) {
      await _ledger.setDocumentLink(linked.id, dealId: deal.id);
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final property = _selectedProperty;
    final commission = parseTomanInput(_commission.text);
    // Local copy of the linked transaction (same pattern as the
    // save path below): a nullable field is not promoted across
    // the widget tree, so the null check below reads the local.
    final linkedDoc = _linkedDoc;
    final (firstHalf, secondHalf) = commission == null
        ? (0, 0)
        : Deal(
            id: '',
            propertyId: '',
            propertyCode: '',
            kind: _kind,
            finalPriceRial: 0,
            totalCommissionRial: commission,
          ).commissionSplit();
    return Scaffold(
      appBar: ParadiseAppBar(
        title: existing == null ? 'معاملهٔ جدید' : 'ویرایش پیش‌نویس معامله',
      ),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          const ParadiseSectionHeader(title: 'مشخصات معامله'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (existing == null)
            // The property dropdown shows the file title + code; a long
            // title sizes an unexpanded dropdown to its widest item
            // (700 px on a 360 px phone). isExpanded pins the button
            // to the available width and the selected value is a
            // one-line ellipsis; the menu itself keeps the full titles
            // (see docs/SCREENSHOT_REVIEW.md).
            DropdownButtonFormField<String>(
              // Null when the selected file is not in the list
              // (R-340): the field then shows no file instead of
              // silently showing the first one.
              value: property?.id,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'فایل ملکی'),
              items: widget.properties
                  .map(
                    (p) => DropdownMenuItem(
                      value: p.id,
                      child: Text(
                        '${p.title.isEmpty ? p.type : p.title} — ${toFaDigits(p.code)}',
                      ),
                    ),
                  )
                  .toList(),
              selectedItemBuilder: (context) => widget.properties
                  .map(
                    (p) => Text(
                      '${p.title.isEmpty ? p.type : p.title} — ${toFaDigits(p.code)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                  .toList(),
              onChanged: (v) => setState(() => _propertyId = v ?? _propertyId),
            )
          else if (property != null)
            Text(
              'فایل: ${property.title.isEmpty ? property.type : property.title} — ${toFaDigits(property.code)}',
              style: ParadiseTypography.body(context.paradisePalette),
            )
          else
            // R-340: the deal's file is missing — say so plainly
            // instead of naming a different file.
            Text(
              'فایل این معامله پیدا نشد.',
              style: ParadiseTypography.body(context.paradisePalette)
                  .copyWith(color: context.paradisePalette.danger),
            ),
          const SizedBox(height: ParadiseSpacing.md),
          Text(
            'نوع معامله',
            style: ParadiseTypography.label(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseSegmentedTabs(
            tabs: const [
              ParadiseSegmentedTab(
                label: 'خرید',
                icon: Icons.shopping_bag_outlined,
              ),
              ParadiseSegmentedTab(
                label: 'فروش',
                icon: Icons.sell_outlined,
              ),
              ParadiseSegmentedTab(
                label: 'اجاره',
                icon: Icons.key_outlined,
              ),
            ],
            selectedIndex: const ['buy', 'sell', 'rent'].indexOf(_kind),
            onChanged: (index) =>
                setState(() => _kind = const ['buy', 'sell', 'rent'][index]),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          // Deal date (old R-042): settable with a picker, in a
          // card row like the other detail rows.
          ParadiseCard(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: ParadiseSpacing.md,
              vertical: ParadiseSpacing.sm,
            ),
            child: Row(
              children: [
                const ParadiseIconTile(icon: Icons.calendar_month_outlined),
                const SizedBox(width: ParadiseSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'تاریخ معامله',
                        style: ParadiseTypography.caption(
                          context.paradisePalette,
                        ),
                      ),
                      Text(
                        phase5Date(_dealDate.millisecondsSinceEpoch),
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
                      initialDate: _dealDate,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                    );
                    if (picked != null) {
                      setState(() => _dealDate = picked);
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'مبلغ و کمیسیون'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseTextField(
            label: 'قیمت نهایی (تومان)',
            controller: _finalPrice,
            keyboardType: TextInputType.number,
            normalizeDigits: true,
          ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            label: 'کمیسیون کل (تومان)',
            controller: _commission,
            keyboardType: TextInputType.number,
            normalizeDigits: true,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          // Automatic half split (old R-097), shown live. A Wrap,
          // not a Row: the two halves do not fit beside the label
          // on a narrow phone — same overflow as the detail page
          // (see docs/SCREENSHOT_REVIEW.md).
          if (commission == null)
            Text(
              'سهم هر طرف پس از وارد کردن کمیسیون نمایش داده می‌شود.',
              style: ParadiseTypography.caption(context.paradisePalette),
            )
          else
            Wrap(
              children: [
                // P-6: the "+" is glued to the FIRST half inside
                // one Row, so a wrap drops the second half to its
                // own line and the "+" never strands at the start
                // of a line.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'تقسیم خودکار: ',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                    ParadiseBalanceText(
                      amountRial: firstHalf,
                      style: ParadiseTypography.body(
                        context.paradisePalette,
                      ),
                    ),
                    Text(
                      ' +',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                  ],
                ),
                ParadiseBalanceText(
                  amountRial: secondHalf,
                  style: ParadiseTypography.body(context.paradisePalette),
                ),
              ],
            ),
          if (existing != null) ...[
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              'دریافتی تا اینجا: ${formatTomanWithUnit(existing.receivedCommissionRial)}؛ کمیسیون کل نمی‌تواند کمتر از آن باشد.',
              style: ParadiseTypography.caption(context.paradisePalette),
            ),
          ],
          const SizedBox(height: ParadiseSpacing.md),
          // Reverse commission link (old R-102): pick an unlinked
          // accepted commission transaction from the ledger.
          if (linkedDoc == null)
            ParadiseButton(
              label: 'انتخاب تراکنش کمیسیون از دفتر',
              icon: Icons.account_balance_outlined,
              variant: ParadiseButtonVariant.secondary,
              fullWidth: true,
              onPressed: _pickCommissionTransaction,
            )
          else
            Row(
              children: [
                Expanded(
                  child: Text(
                    'تراکنش متصل: ${formatTomanWithUnit(linkedDoc.amountRial)} • ${phase5Date(linkedDoc.smsDateMillis ?? linkedDoc.createdAtMillis)}',
                    style: ParadiseTypography.body(context.paradisePalette),
                  ),
                ),
                ParadiseTextButton(
                  label: 'حذف اتصال',
                  onPressed: () => setState(() => _linkedDoc = null),
                ),
              ],
            ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'طرف‌های معامله'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseTextField(label: 'نام خریدار', controller: _buyer),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(label: 'نام فروشنده', controller: _seller),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            label: 'یادداشت',
            controller: _notes,
            maxLines: 3,
          ),
          if (property != null) ...[
            const SizedBox(height: ParadiseSpacing.sm),
            Text(
              'فایل «${property.title.isEmpty ? property.type : property.title}» پس از تکمیل معامله بایگانی می‌شود.',
              style: ParadiseTypography.caption(context.paradisePalette),
            ),
          ],
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseButton(
            label: 'ثبت معامله',
            onPressed: _save,
            loading: _saving,
            fullWidth: true,
          ),
        ],
      ),
    );
  }
}

/// Deal detail: receipts, the remaining commission as a cheque or
/// installment plan, complete and cancel (old R-099, R-100, R-103,
/// R-169).
class DealDetailPage extends StatefulWidget {
  const DealDetailPage({super.key, required this.store, required this.deal});

  final Phase5Store store;
  final Deal deal;

  @override
  State<DealDetailPage> createState() => _DealDetailPageState();
}

class _DealDetailPageState extends State<DealDetailPage> {
  late Deal _deal;
  List<LedgerDocument> _linkedTransactions = const [];

  @override
  void initState() {
    super.initState();
    _deal = widget.deal;
    _loadLinked();
  }

  Future<void> _loadLinked() async {
    final ledger = LedgerStore(backend: JsonStore());
    final documents = await ledger.loadDocuments();
    if (!mounted) return;
    setState(
      () => _linkedTransactions = transactionsForDeal(documents, _deal),
    );
  }

  Future<void> _addReceipt() async {
    final amountController = TextEditingController();
    String kind = 'receipt';
    String? error;
    final saved = await showParadiseDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDirtyGuard(
          controllers: [amountController],
          extraDirty: () => kind != 'receipt',
          resultOnDiscard: false,
          child: ParadiseDialog(
            title: 'ثبت دریافت کمیسیون',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ParadiseTextField(
                  label: 'مبلغ دریافتی (تومان)',
                  controller: amountController,
                  keyboardType: TextInputType.number,
                  normalizeDigits: true,
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Text(
                  'نوع دریافت',
                  style: ParadiseTypography.label(context.paradisePalette),
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseChipRow(
                  children: [
                    for (final option in const [
                      ('receipt', 'نقد / رسید'),
                      ('bank', 'بانکی'),
                      ('cheque', 'چک'),
                      ('installment', 'قسط'),
                    ])
                      ParadiseChip(
                        label: option.$2,
                        selected: kind == option.$1,
                        onSelected: (_) =>
                            setDialogState(() => kind = option.$1),
                      ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                Row(
                  children: [
                    Text(
                      'ماندهٔ کمیسیون: ',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                    ParadiseBalanceText(
                      amountRial: _deal.remainingCommissionRial,
                      style: ParadiseTypography.body(
                        context.paradisePalette,
                      ),
                    ),
                  ],
                ),
                if (error != null) ...[
                  const SizedBox(height: ParadiseSpacing.sm),
                  Text(
                    error!,
                    style: ParadiseTypography.caption(
                      context.paradisePalette,
                    ).copyWith(color: context.paradisePalette.danger),
                  ),
                ],
              ],
            ),
            actions: [
              ParadiseButton(
                label: 'انصراف',
                variant: ParadiseButtonVariant.secondary,
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: kind != 'receipt' || amountController.text.isNotEmpty,
                  result: false,
                ),
              ),
              ParadiseButton(
                label: 'ثبت',
                onPressed: () {
                  // Validate inside (audit F-20): invalid or
                  // over-remaining keeps the form and its fields.
                  final checked = validateTomanField(amountController);
                  if (checked.error != null) {
                    setDialogState(() => error = checked.error);
                    return;
                  }
                  if (!_deal.canAddReceipt(checked.rial!)) {
                    setDialogState(
                        () => error = 'مبلغ بیشتر از ماندهٔ کمیسیون است.');
                    return;
                  }
                  Navigator.of(context).pop(true);
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true) return;
    if (!mounted) return;
    final amount = validateTomanField(amountController).rial;
    if (amount == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final updated = _deal.copyWith(
      receipts: [
        ..._deal.receipts,
        CommissionReceipt(
          id: newPhase5Id('rcpt'),
          amountRial: amount,
          dateMillis: now,
          kind: kind,
        ),
      ],
      updatedAtMillis: now,
    );
    await widget.store.upsertDeal(updated);
    setState(() => _deal = updated);
  }

  /// Schedules the remaining commission as a cheque or an
  /// installment plan (old R-103).
  Future<void> _scheduleRemainder() async {
    if (_deal.remainingCommissionRial <= 0) return;
    String kind = 'cheque';
    DateTime due = DateTime.now().add(const Duration(days: 30));
    final initialDue = due;
    bool dirty() => kind != 'cheque' || due != initialDue;
    final saved = await showParadiseDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ParadiseDirtyGuard(
          extraDirty: dirty,
          resultOnDiscard: false,
          child: ParadiseDialog(
            title: 'زمان‌بندی ماندهٔ کمیسیون',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ParadiseSegmentedTabs(
                  tabs: const [
                    ParadiseSegmentedTab(
                      label: 'چک',
                      icon: Icons.receipt_outlined,
                    ),
                    ParadiseSegmentedTab(
                      label: 'قسط',
                      icon: Icons.calendar_month_outlined,
                    ),
                  ],
                  selectedIndex: kind == 'installment' ? 1 : 0,
                  onChanged: (index) => setDialogState(
                    () => kind = index == 1 ? 'installment' : 'cheque',
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'سررسید: ${phase5Date(due.millisecondsSinceEpoch)}',
                      ),
                    ),
                    ParadiseTextButton(
                      label: 'تغییر',
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: due,
                          firstDate: DateTime.now(),
                          lastDate:
                              DateTime.now().add(const Duration(days: 3650)),
                        );
                        if (picked != null) setDialogState(() => due = picked);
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
                onPressed: () => popGuardedForm<bool>(
                  context,
                  dirty: dirty(),
                  result: false,
                ),
              ),
              ParadiseButton(
                label: 'ثبت',
                onPressed: () => Navigator.of(context).pop(true),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved != true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await widget.store.upsertObligation(
      Obligation(
        id: newPhase5Id('obl'),
        kind: kind,
        title: 'ماندهٔ کمیسیون معاملهٔ فایل ${toFaDigits(_deal.propertyCode)}',
        amountRial: _deal.remainingCommissionRial,
        dueDateMillis: due.millisecondsSinceEpoch,
        dealId: _deal.id,
        direction: 'receivable',
        createdAtMillis: now,
        updatedAtMillis: now,
      ),
    );
    if (!mounted) return;
    showParadiseSnackBar(context, 'در صفحهٔ تعهدات ثبت شد.');
  }

  Future<void> _complete() async {
    if (!_deal.canComplete) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final completed = _deal.copyWith(
      status: 'completed',
      updatedAtMillis: now,
      completedAtMillis: now,
    );
    await widget.store.upsertDeal(completed);
    // Completing archives the file (old R-100, R-169).
    final files = await widget.store.loadProperties();
    final file = files.where((f) => f.id == _deal.propertyId).firstOrNull;
    if (file != null) {
      await widget.store.upsertProperty(
        file.copyWith(status: 'archived', updatedAtMillis: now),
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _cancel() async {
    final confirmed = await confirmDelete(context, 'لغو معامله');
    if (!confirmed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cancelled = _deal.copyWith(status: 'cancelled', updatedAtMillis: now);
    await widget.store.upsertDeal(cancelled);
    // Cancelling returns the file to available (old R-100).
    final files = await widget.store.loadProperties();
    final file = files.where((f) => f.id == _deal.propertyId).firstOrNull;
    if (file != null) {
      await widget.store.upsertProperty(
        file.copyWith(status: 'available', updatedAtMillis: now),
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  /// Opens the form to edit this draft (old R-103): the total
  /// commission stays editable, so a partial SMS commission can
  /// grow to its real total.
  Future<void> _editDraft() async {
    final files = await widget.store.loadProperties();
    final file = files.where((f) => f.id == _deal.propertyId).firstOrNull;
    if (file == null) {
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'فایل این معامله پیدا نشد.',
        isError: true,
      );
      return;
    }
    if (!mounted) return;
    final changed = await Navigator.of(context).push<bool>(
      paradisePageRoute(
        (_) => DealFormPage(
          store: widget.store,
          properties: [file],
          existing: _deal,
        ),
      ),
    );
    if (changed != true) return;
    final deals = await widget.store.loadDeals();
    final updated = deals.where((d) => d.id == _deal.id).firstOrNull;
    if (updated == null || !mounted) return;
    setState(() => _deal = updated);
  }

  @override
  Widget build(BuildContext context) {
    final (firstHalf, secondHalf) = _deal.commissionSplit();
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: ParadiseAppBar(
        title:
            '${_kindLabels[_deal.kind] ?? _deal.kind} — فایل ${toFaDigits(_deal.propertyCode)}',
        actions: [
          if (_deal.status == 'draft')
            ParadiseIconButton(
              icon: Icons.edit_outlined,
              tooltip: 'ویرایش پیش‌نویس',
              onPressed: _editDraft,
            ),
          ParadiseIconButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف معامله',
            onPressed: () async {
              final confirmed = await confirmDelete(context, 'حذف معامله');
              if (!confirmed) return;
              await widget.store.deleteDeal(_deal, '');
              if (context.mounted) Navigator.of(context).pop(true);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          ParadiseCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ParadiseTag(
                      label: _statusLabel(_deal.status),
                      role: _statusRole(_deal.status),
                    ),
                    const SizedBox(width: ParadiseSpacing.sm),
                    Text(
                      phase5Date(_deal.createdAtMillis),
                      style: ParadiseTypography.caption(palette),
                    ),
                  ],
                ),
                const SizedBox(height: ParadiseSpacing.md),
                const Divider(height: 1),
                const SizedBox(height: ParadiseSpacing.sm),
                _moneyRow(
                  context,
                  'قیمت نهایی',
                  _deal.finalPriceRial,
                ),
                _moneyRow(
                  context,
                  'کمیسیون کل',
                  _deal.totalCommissionRial,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          'تقسیم خودکار',
                          style: ParadiseTypography.label(palette),
                        ),
                      ),
                      // The two halves as a Wrap, not a Row: two
                      // money figures do not fit in the remaining
                      // width beside the 110 px label on a narrow
                      // phone — the second half drops to its own
                      // line instead of overflowing (see
                      // docs/SCREENSHOT_REVIEW.md). P-6: the "+"
                      // is glued to the FIRST half, so a wrap
                      // drops the second half alone and the "+"
                      // never strands at the start of a line.
                      Expanded(
                        child: Wrap(
                          children: [
                            // The pair is a few pixels wider than
                            // the column on a narrow phone, so the
                            // first group scales down ~1% instead
                            // of overflowing (the old FittedBox did
                            // the same for the second half).
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ParadiseBalanceText(amountRial: firstHalf),
                                  Text(
                                    ' +',
                                    style: ParadiseTypography.body(palette),
                                  ),
                                ],
                              ),
                            ),
                            ParadiseBalanceText(amountRial: secondHalf),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                _moneyRow(
                  context,
                  'دریافتی',
                  _deal.receivedCommissionRial,
                  color: palette.success,
                ),
                if (_deal.overReceivedCommissionRial > 0)
                  _moneyRow(
                    context,
                    'اضافه‌دریافتی',
                    _deal.overReceivedCommissionRial,
                    color: palette.warning,
                  ),
                if (_deal.paidCommissionRial > 0)
                  _moneyRow(
                    context,
                    'پرداخت‌شده به همکار',
                    _deal.paidCommissionRial,
                  ),
                _moneyRow(
                  context,
                  'مانده',
                  _deal.remainingCommissionRial,
                  color: _deal.remainingCommissionRial > 0
                      ? palette.warning
                      : palette.success,
                ),
                if (_deal.buyerName.isNotEmpty)
                  phase5InfoRow('خریدار', _deal.buyerName),
                if (_deal.sellerName.isNotEmpty)
                  phase5InfoRow('فروشنده', _deal.sellerName),
                if (_deal.notes.isNotEmpty)
                  phase5InfoRow('یادداشت', _deal.notes),
              ],
            ),
          ),
          const SizedBox(height: ParadiseSpacing.cardGap),
          const ParadiseSectionHeader(title: 'رسیدها'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_deal.receipts.isEmpty)
            ParadiseEmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'هنوز رسیدی ثبت نشده است.',
              actionLabel:
                  _deal.status == 'active' ? 'ثبت دریافت کمیسیون' : null,
              onAction: _deal.status == 'active' ? _addReceipt : null,
            )
          else
            ParadiseListGroup(
              children: [
                for (var i = 0; i < _deal.receipts.length; i++)
                  Padding(
                    padding: const EdgeInsetsDirectional.symmetric(
                      horizontal: ParadiseSpacing.lg,
                      vertical: ParadiseSpacing.md,
                    ),
                    child: Row(
                      children: [
                        ParadiseIconTile(
                          icon: _deal.receipts[i].kind == 'cheque'
                              ? Icons.receipt_outlined
                              : _deal.receipts[i].kind == 'installment'
                                  ? Icons.calendar_month_outlined
                                  : _deal.receipts[i].kind == 'bank'
                                      ? Icons.account_balance_outlined
                                      : Icons.payments_outlined,
                          tone: ParadiseTileTone.success,
                        ),
                        const SizedBox(width: ParadiseSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _deal.receipts[i].kind == 'cheque'
                                    ? 'چک'
                                    : _deal.receipts[i].kind == 'installment'
                                        ? 'قسط'
                                        : _deal.receipts[i].kind == 'bank'
                                            ? 'بانکی'
                                            : _deal.receipts[i].kind == 'paid'
                                                ? 'کمیسیون پرداخت‌شده'
                                                : 'رسید',
                                style: ParadiseTypography.cardTitle(palette),
                              ),
                              Text(
                                phase5Date(_deal.receipts[i].dateMillis),
                                style: ParadiseTypography.caption(palette),
                              ),
                            ],
                          ),
                        ),
                        ParadiseBalanceText(
                          amountRial: _deal.receipts[i].amountRial,
                          style: ParadiseTypography.body(palette).copyWith(
                            color: _deal.receipts[i].kind == 'paid'
                                ? palette.danger
                                : palette.success,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          const SizedBox(height: ParadiseSpacing.lg),
          LinkedTransactionsSection(
            transactions: _linkedTransactions,
            ledger: LedgerStore(backend: JsonStore()),
            phase5Store: widget.store,
            onChanged: () async {
              final deals = await widget.store.loadDeals();
              if (!mounted) return;
              for (final d in deals) {
                if (d.id == _deal.id) setState(() => _deal = d);
              }
              await _loadLinked();
            },
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          if (_deal.status == 'active' || _deal.status == 'draft') ...[
            ParadiseButton(
              label: 'ثبت دریافت کمیسیون',
              icon: Icons.receipt_long_outlined,
              onPressed: _addReceipt,
              fullWidth: true,
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            if (_deal.remainingCommissionRial > 0)
              ParadiseButton(
                label: 'مانده را به‌صورت چک / قسط زمان‌بندی کن',
                icon: Icons.schedule_outlined,
                variant: ParadiseButtonVariant.secondary,
                onPressed: _scheduleRemainder,
                fullWidth: true,
              ),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseButton(
              label: 'تکمیل معامله و بایگانی فایل',
              icon: Icons.check_circle_outline,
              variant: ParadiseButtonVariant.outline,
              onPressed: _deal.canComplete ? _complete : null,
              fullWidth: true,
            ),
            if (!_deal.canComplete)
              Padding(
                padding: const EdgeInsets.only(top: ParadiseSpacing.sm),
                child: Text(
                  'تکمیل فقط وقتی ممکن است که کمیسیون کامل دریافت شده باشد.',
                  style: ParadiseTypography.caption(palette),
                ),
              ),
            const SizedBox(height: ParadiseSpacing.sm),
            Center(
              child: ParadiseTextButton(
                label: 'لغو معامله (بازگرداندن فایل)',
                danger: true,
                onPressed: _cancel,
              ),
            ),
          ] else
            ParadiseBanner(
              message: _deal.status == 'completed'
                  ? 'این معامله تکمیل و فایل آن بایگانی شده است.'
                  : 'این معامله لغو شده و فایل آن به حالت فعال برگشته است.',
              isWarning: false,
            ),
        ],
      ),
    );
  }
}

/// Label + money row matching the [phase5InfoRow] label width.
Widget _moneyRow(
  BuildContext context,
  String label,
  int amountRial, {
  Color? color,
}) {
  final palette = context.paradisePalette;
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: ParadiseTypography.label(palette),
          ),
        ),
        Expanded(
          child: ParadiseBalanceText(
            amountRial: amountRial,
            style: color == null
                ? ParadiseTypography.body(palette)
                : ParadiseTypography.body(palette).copyWith(color: color),
          ),
        ),
      ],
    ),
  );
}
