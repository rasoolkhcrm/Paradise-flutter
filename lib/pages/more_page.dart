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
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/people_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/settings_page.dart';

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
    return Scaffold(
      appBar: AppBar(title: const Text('بیشتر')),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          _menuRow(
            context,
            Icons.people_outlined,
            'اشخاص',
            'خریدار، فروشنده و مالک',
            () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => PeoplePage(store: store),
              ),
            ),
          ),
          _menuRow(
            context,
            Icons.handshake_outlined,
            'معامله‌ها',
            'دفتر معامله‌ها و کمیسیون‌ها',
            () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DealsPage(store: store),
              ),
            ),
          ),
          _menuRow(
            context,
            Icons.account_balance_wallet_outlined,
            'حسابداری و گزارش‌ها',
            'تراکنش‌ها، کمیسیون، جریان نقد و سررسیدها',
            () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => AccountingPage(store: store),
              ),
            ),
          ),
          _menuRow(
            context,
            Icons.delete_outline,
            'سطل زباله',
            'بازیابی موارد حذف‌شده؛ حذف دائمی پس از یک ماه',
            () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => TrashPage(store: store),
              ),
            ),
          ),
          _menuRow(
            context,
            Icons.settings_outlined,
            'تنظیمات',
            'تغییر رمز (PIN) و سایر تنظیمات',
            () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => SettingsPage(store: store),
              ),
            ),
          ),
        ],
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
    return Padding(
      padding: const EdgeInsets.only(bottom: ParadiseSpacing.sm),
      child: ParadiseCard(
        onTap: onTap,
        child: Row(
          children: [
            Icon(icon, color: context.paradisePalette.primary),
            const SizedBox(width: ParadiseSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: ParadiseTypography.cardTitle(context.paradisePalette)),
                  Text(subtitle, style: ParadiseTypography.caption(context.paradisePalette)),
                ],
              ),
            ),
            const Icon(Icons.chevron_left),
          ],
        ),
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
    return Scaffold(
      appBar: AppBar(title: const Text('سطل زباله')),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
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
                        Text(
                          '${toFaDigits('$_purged')} مورد قدیمی‌تر از یک ماه برای همیشه حذف شد.',
                          style: ParadiseTypography.caption(context.paradisePalette),
                        ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
                  itemCount: _trash.length,
                  itemBuilder: (context, index) {
                    final record = _trash[index];
                    return Padding(
                      padding: const EdgeInsets.only(
                        bottom: ParadiseSpacing.sm,
                      ),
                      child: ParadiseCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _titleOf(record),
                              style: ParadiseTypography.cardTitle(context.paradisePalette),
                            ),
                            Text(
                              'حذف‌شده در ${phase5Date(record.deletedAtMillis)}',
                              style: ParadiseTypography.caption(context.paradisePalette),
                            ),
                            if (record.reason.isNotEmpty)
                              Text(
                                'دلیل: ${record.reason}',
                                style: ParadiseTypography.caption(context.paradisePalette),
                              ),
                            const SizedBox(height: ParadiseSpacing.sm),
                            Row(
                              children: [
                                FilledButton(
                                  onPressed: () async {
                                    final ok = await widget.store
                                        .restoreTrash(record.id);
                                    if (!mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ok
                                              ? 'بازیابی شد.'
                                              : 'بازیابی ممکن نشد.',
                                        ),
                                      ),
                                    );
                                    await _load();
                                  },
                                  child: const Text('بازیابی'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
