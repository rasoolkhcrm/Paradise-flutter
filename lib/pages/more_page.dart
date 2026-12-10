// More tab (old R-201: the fifth bottom-navigation tab) and the
// trash page (old R-047).
//
// More gathers the modules that are not top-level tabs: people,
// deals, accounting and reports, trash, and settings. Trash lists
// everything deleted, lets the owner restore it, and purges records
// older than one month automatically when the page opens.
library;

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/people_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_ui.dart';

const Map<String, String> _trashKindLabels = {
  'property': 'فایل ملکی',
  'person': 'شخص',
  'deal': 'معامله',
  'obligation': 'تعهد',
  'asset': 'دارایی',
  'journal': 'تراکنش',
};

class MorePage extends StatelessWidget {
  const MorePage({super.key, required this.store});

  final Phase5Store store;

  @override
  Widget build(BuildContext context) {
    final entries = [
      (
        Icons.people_outlined,
        'اشخاص',
        'خریدار، فروشنده و مالک',
        () => PeoplePage(store: store),
      ),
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
        'تغییر رمز (PIN) و سایر تنظیمات',
        () => SettingsPage(store: store),
      ),
    ];
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'بیشتر'),
      body: ListView.builder(
        padding: const EdgeInsetsDirectional.all(
          ParadiseSpacing.pagePadding,
        ),
        itemCount: entries.length,
        itemBuilder: (context, index) {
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
          Icon(icon, color: palette.primary),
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
          const ParadiseForwardChevron(),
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
    return '${_trashKindLabels[record.kind] ?? record.kind} ${name is String ? name : ''}'.trim();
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
                              Text(
                                _titleOf(record),
                                style: ParadiseTypography.cardTitle(palette),
                              ),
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
                              Row(
                                children: [
                                  ParadiseButton(
                                    label: 'بازیابی',
                                    icon: Icons.restore_outlined,
                                    onPressed: () async {
                                      final ok = await widget.store
                                          .restoreTrash(record.id);
                                      if (!mounted) return;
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
