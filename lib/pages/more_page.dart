// More tab (old R-201: the fifth bottom-navigation tab) and the
// trash page (old R-047).
//
// More gathers the modules that are not top-level tabs: deals,
// accounting and reports, trash, and settings. Trash lists
// everything deleted, lets the owner restore it, and purges records
// older than one month automatically when the page opens.
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/data_wipe_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/ui/paradise_ui.dart';

const Map<String, String> _trashKindLabels = {
  'property': 'فایل ملکی',
  'person': 'شخص',
  'deal': 'معامله',
  'obligation': 'تعهد',
  'asset': 'دارایی',
  'journal': 'تراکنش',
};

/// Leading icon per trash kind — the tile motif makes the kind
/// readable before the label is.
const Map<String, IconData> _trashKindIcons = {
  'property': Icons.home_work_outlined,
  'person': Icons.person_off_outlined,
  'deal': Icons.handshake_outlined,
  'obligation': Icons.assignment_outlined,
  'asset': Icons.account_balance_wallet_outlined,
  'journal': Icons.receipt_long_outlined,
};

class MorePage extends StatefulWidget {
  const MorePage({super.key, required this.store, this.scrollToTopSignal});

  final Phase5Store store;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  @override
  State<MorePage> createState() => _MorePageState();
}

class _MorePageState extends State<MorePage> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.scrollToTopSignal?.addListener(_scrollToTop);
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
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

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final entries = [
      (
        Icons.handshake_outlined,
        'معامله‌ها',
        'دفتر معامله‌ها و کمیسیون‌ها',
        () => DealsPage(store: store),
      ),
      (
        Icons.account_balance_wallet_outlined,
        'حسابداری و گزارش‌ها',
        'تراکنش‌ها، کمیسیون، جریان نقد و سررسیدها',
        () => AccountingPage(store: store),
      ),
      (
        Icons.delete_outline,
        'سطل زباله',
        'بازیابی موارد حذف‌شده؛ حذف دائمی پس از یک ماه',
        () => TrashPage(store: store),
      ),
      (
        Icons.settings_outlined,
        'تنظیمات',
        'تغییر رمز عبور و سایر تنظیمات',
        () => SettingsPage(store: store),
      ),
    ];
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'بیشتر'),
      body: ListView.builder(
        controller: _scroll,
        padding: ParadiseSafeZone.pageInsets(context),
        // One extra row after the normal menu: the danger zone,
        // clearly separated from the everyday rows.
        itemCount: entries.length + 1,
        itemBuilder: (context, index) {
          if (index == entries.length) {
            return _dangerZone(context);
          }
          final entry = entries[index];
          return ParadiseStaggeredEntrance(
            index: index > 8 ? 8 : index,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                bottom: ParadiseSpacing.cardGap,
              ),
              child: _menuRow(
                context,
                entry.$1,
                entry.$2,
                entry.$3,
                () => Navigator.of(context).push(
                  paradisePageRoute((_) => entry.$4()),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The danger zone: one red card, separated from the normal
  /// menu rows, opening the wipe-all-data confirmation flow. The
  /// wipe itself never starts from here — the page it opens asks
  /// for the warning, the explicit confirmation and the PIN first.
  Widget _dangerZone(BuildContext context) {
    final palette = context.paradisePalette;
    return ParadiseStaggeredEntrance(
      index: 5,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          top: ParadiseSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'منطقهٔ خطر',
              style: ParadiseTypography.caption(
                palette,
              ).copyWith(color: palette.danger),
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseCard(
              onTap: () => Navigator.of(context).push(
                paradisePageRoute((_) => const DataWipePage()),
              ),
              child: Row(
                children: [
                  const ParadiseIconTile(
                    icon: Icons.warning_amber_outlined,
                    tone: ParadiseTileTone.danger,
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'پاک کردن همهٔ اطلاعات',
                          style: ParadiseTypography.cardTitle(
                            palette,
                          ).copyWith(color: palette.danger),
                        ),
                        Text(
                          'حذف همهٔ اطلاعات از دستگاه و سوپابیس — غیرقابل بازگشت',
                          style: ParadiseTypography.caption(palette),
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

  Widget _menuRow(
    BuildContext context,
    IconData icon,
    String title,
    String subtitle,
    VoidCallback onTap,
  ) {
    final palette = context.paradisePalette;
    return ParadiseCard(
      onTap: onTap,
      child: Row(
        children: [
          // The shared tile motif (Trigen visual structure): a
          // soft-tinted square so the eye scans rows by colour and
          // shape. The whole card is the tap target; no chevron
          // follows (R-249).
          ParadiseIconTile(icon: icon),
          const SizedBox(width: ParadiseSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: ParadiseTypography.cardTitle(palette),
                ),
                Text(
                  subtitle,
                  style: ParadiseTypography.caption(palette),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashRecord> _trash = [];
  bool _loading = true;
  int _purged = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Purge expired trash on open (old R-047).
    final purged = await widget.store.purgeExpired();
    final trash = await widget.store.loadTrash();
    if (!mounted) return;
    setState(() {
      _trash = trash;
      _purged = purged;
      _loading = false;
    });
  }

  String _titleOf(TrashRecord record) {
    final data = record.data;
    final name = data['title'] ?? data['name'] ?? data['propertyCode'] ?? '';
    // M-4: the fallback is a file code, which is stored in Latin
    // digits — display it Persian like every other file code.
    final shown = name is String ? toFaDigits(name) : '';
    return '${_trashKindLabels[record.kind] ?? record.kind} $shown'.trim();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'سطل زباله'),
      body: _loading
          ? ListView(
              padding: const EdgeInsetsDirectional.all(
                ParadiseSpacing.pagePadding,
              ),
              children: const [ParadiseSkeletonList()],
            )
          : _trash.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ParadiseEmptyState(
                        icon: Icons.delete_outline,
                        title: 'سطل زباله خالی است',
                      ),
                      if (_purged > 0)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            top: ParadiseSpacing.md,
                          ),
                          child: Text(
                            '${toFaDigits('$_purged')} مورد قدیمی‌تر از یک ماه برای همیشه حذف شد.',
                            style: ParadiseTypography.caption(palette),
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsetsDirectional.all(
                    ParadiseSpacing.pagePadding,
                  ),
                  itemCount: _trash.length,
                  itemBuilder: (context, index) {
                    final record = _trash[index];
                    return ParadiseStaggeredEntrance(
                      index: index > 8 ? 8 : index,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          bottom: ParadiseSpacing.cardGap,
                        ),
                        child: ParadiseCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  ParadiseIconTile(
                                    icon: _trashKindIcons[record.kind] ??
                                        Icons.delete_outline,
                                    tone: record.kind == 'person'
                                        ? ParadiseTileTone.neutral
                                        : ParadiseTileTone.primary,
                                  ),
                                  const SizedBox(width: ParadiseSpacing.md),
                                  Expanded(
                                    child: Text(
                                      _titleOf(record),
                                      style: ParadiseTypography.cardTitle(
                                        palette,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: ParadiseSpacing.sm),
                              Text(
                                'حذف‌شده در ${phase5Date(record.deletedAtMillis)}',
                                style: ParadiseTypography.caption(palette),
                              ),
                              if (record.reason.isNotEmpty)
                                Text(
                                  'دلیل: ${record.reason}',
                                  style: ParadiseTypography.caption(palette),
                                ),
                              const SizedBox(height: ParadiseSpacing.sm),
                              // The People section was removed by
                              // owner order: old trashed person
                              // rows cannot be restored — they
                              // stay listed until the 30-day
                              // purge removes them for good.
                              if (record.kind == 'person')
                                Text(
                                  'بخش اشخاص حذف شده است؛ این مورد پس از یک ماه برای همیشه پاک می‌شود.',
                                  style: ParadiseTypography.caption(
                                    palette,
                                  ),
                                )
                              else
                                Row(
                                  children: [
                                    ParadiseButton(
                                      label: 'بازیابی',
                                      icon: Icons.restore_outlined,
                                      onPressed: () async {
                                        final ok = await widget.store
                                            .restoreTrash(record.id);
                                        if (!context.mounted) return;
                                        showParadiseSnackBar(
                                          context,
                                          ok
                                              ? 'بازیابی شد.'
                                              : 'بازیابی ممکن نشد.',
                                          isError: !ok,
                                        );
                                        await _load();
                                      },
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
