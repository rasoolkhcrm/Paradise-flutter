// More tab (old R-201: the fifth bottom-navigation tab) and the
// trash page (old R-047).
//
// More gathers the modules that are not top-level tabs: deals,
// accounting and reports, trash, and settings. Trash lists
// everything deleted, lets the owner restore it, and purges records
// older than one month automatically when the page opens.
library;

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/accounting_page.dart';
import 'package:paradise/pages/data_wipe_page.dart';
import 'package:paradise/pages/deals_page.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/pages/settings_page.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/supabase_service.dart';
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

/// The owner's display name, as approved in the R-332 prototype.
/// The app stores no editable profile name (single-manager app),
/// so the profile card shows the owner's name exactly as the
/// approved design does.
const String _ownerName = 'میلاد';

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

  /// Real app version (e.g. "1.8.1") from the package info;
  /// empty until loaded, and the version line stays hidden
  /// rather than showing a wrong number.
  String _version = '';

  /// Whether this device is registered on the server. The
  /// profile subtitle is honest: it claims active sync only
  /// when the app is really connected AND registered.
  bool _deviceRegistered = false;

  @override
  void initState() {
    super.initState();
    widget.scrollToTopSignal?.addListener(_scrollToTop);
    SupabaseService.isConnected.addListener(_onSyncChanged);
    _loadInfo();
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    SupabaseService.isConnected.removeListener(_onSyncChanged);
    _scroll.dispose();
    super.dispose();
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
    _loadInfo();
  }

  Future<void> _loadInfo() async {
    String version = '';
    bool registered = false;
    try {
      final info = await PackageInfo.fromPlatform();
      version = info.version;
    } catch (_) {
      // Best-effort: no version line beats a wrong version.
    }
    try {
      registered = await DeviceAuth().isRegistered;
    } catch (_) {
      // Best-effort: unregistered is the honest default.
    }
    if (!mounted) return;
    setState(() {
      _version = version;
      _deviceRegistered = registered;
    });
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
    final palette = context.paradisePalette;
    final store = widget.store;
    // R-332 stage 7 (approved prototype, 06-more): profile card,
    // ONE menu list card with hairline dividers and chevrons,
    // the danger zone as its own white card, version line last.
    // Every previous entry stays: deals, accounting, trash and
    // settings are the four rows; photo cleanup and the sync
    // diagnostics entry live inside Settings (as before);
    // bank-SMS review stays on Home/Assets and share
    // links on the property file (as before); the single
    // device+cloud wipe is the danger-zone card.
    final entries = [
      (
        Icons.handshake_outlined,
        'معامله‌ها',
        'دفتر معامله‌ها و کمیسیون‌ها',
        () => DealsPage(store: store),
      ),
      (
        Icons.bar_chart_outlined,
        'حسابداری و گزارش‌ها',
        'تراکنش‌ها، کمیسیون، جریان نقد و سررسیدها',
        () => AccountingPage(store: store),
      ),
      (
        Icons.delete_outline,
        'سطل زباله',
        'بازیابی موارد حذف‌شده',
        () => TrashPage(store: store),
      ),
      (
        Icons.settings_outlined,
        'تنظیمات',
        'رمز عبور، اثر انگشت و سایر تنظیمات',
        () => SettingsPage(store: store),
      ),
    ];
    return Scaffold(
      body: ListView(
        controller: _scroll,
        padding: ParadiseSafeZone.pageInsets(context),
        children: [
          // Page head (prototype .page-head): title at the
          // reading start, no app bar on a tab page.
          Text('بیشتر', style: ParadiseTypography.title(palette)),
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseStaggeredEntrance(index: 0, child: _profileCard(context)),
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseStaggeredEntrance(
            index: 1,
            child: ParadiseListGroup(
              children: [
                for (final entry in entries)
                  _menuRow(
                    context,
                    entry.$1,
                    entry.$2,
                    entry.$3,
                    () => Navigator.of(context).push(
                      paradisePageRoute((_) => entry.$4()),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 26),
          ParadiseStaggeredEntrance(index: 2, child: _dangerZone(context)),
          if (_version.isNotEmpty) ...[
            const SizedBox(height: 22),
            Text(
              'Paradise · نسخهٔ ${toFaDigits(_version).replaceAll('.', '٫')}',
              textAlign: TextAlign.center,
              style: ParadiseTypography.caption(
                palette,
              ).copyWith(color: palette.textTertiary),
            ),
          ],
        ],
      ),
    );
  }

  /// Profile card (prototype .profile): green-gradient avatar
  /// with the name's first letter, the owner's name, and an
  /// honest sync subtitle with its status dot. Tapping opens
  /// Settings (the app has no separate profile page).
  Widget _profileCard(BuildContext context) {
    final palette = context.paradisePalette;
    final connected = SupabaseService.isConnected.value;
    final (subtitle, dotColor) = switch ((connected, _deviceRegistered)) {
      (true, true) => ('حساب شخصی · همگام‌سازی فعال', palette.success),
      (true, false) => (
          'حساب شخصی · دستگاه ثبت نشده است',
          palette.warning,
        ),
      (false, _) => ('حساب شخصی · آفلاین', palette.danger),
    };
    return ParadiseCard(
      onTap: () => Navigator.of(context).push(
        paradisePageRoute((_) => SettingsPage(store: widget.store)),
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: ParadiseColors.loginLogoGradient,
              border: Border.fromBorderSide(
                BorderSide(color: palette.primarySoft, width: 3),
              ),
              boxShadow: ParadiseElevation.hero,
            ),
            child: Text(
              _ownerName.characters.first,
              style: const TextStyle(
                fontFamily: ParadiseTypography.fontFamily,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _ownerName,
                  style: ParadiseTypography.cardTitle(
                    palette,
                  ).copyWith(fontSize: 15.5, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        subtitle,
                        style: ParadiseTypography.secondary(palette),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right,
            size: 18,
            color: palette.textTertiary,
          ),
        ],
      ),
    );
  }

  /// The danger zone (prototype .danger-zone): red section
  /// title, then a white menu card whose row is red with a pink
  /// warning tile. Opens the wipe confirmation flow; the wipe
  /// itself never starts from here.
  Widget _dangerZone(BuildContext context) {
    final palette = context.paradisePalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 2, bottom: 10),
          child: Text(
            'منطقهٔ خطر',
            style: ParadiseTypography.body(palette).copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: palette.danger,
            ),
          ),
        ),
        ParadiseListGroup(
          children: [
            _menuRow(
              context,
              Icons.warning_amber_outlined,
              'پاک کردن همهٔ اطلاعات',
              'حذف همهٔ اطلاعات از دستگاه و فضای ابری — غیرقابل بازگشت',
              () => Navigator.of(context).push(
                paradisePageRoute((_) => const DataWipePage()),
              ),
              danger: true,
            ),
          ],
        ),
      ],
    );
  }

  /// One menu row (prototype .menu-row): tinted icon square,
  /// title + short description, chevron at the far side. The
  /// whole row is the tap target (at least 44 dp tall).
  Widget _menuRow(
    BuildContext context,
    IconData icon,
    String title,
    String subtitle,
    VoidCallback onTap, {
    bool danger = false,
  }) {
    final palette = context.paradisePalette;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: ParadiseSpacing.lg,
              vertical: 13,
            ),
            child: Row(
              children: [
                ParadiseIconTile(
                  icon: icon,
                  tone: danger
                      ? ParadiseTileTone.danger
                      : ParadiseTileTone.primary,
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: ParadiseTypography.cardTitle(palette).copyWith(
                          fontSize: 14.5,
                          color: danger ? palette.danger : null,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: ParadiseTypography.caption(
                          palette,
                        ).copyWith(fontSize: 12, color: palette.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: ParadiseSpacing.sm),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: palette.textTertiary,
                ),
              ],
            ),
          ),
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
  String? _loadError;
  int _purged = 0;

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
      appBar: ParadiseAppBar(
        title: 'سطل زباله',
        subtitle: _loading || _trash.isEmpty
            ? 'موارد حذف‌شده تا یک ماه قابل بازیابی‌اند'
            : '${toFaDigits('${_trash.length}')} مورد حذف‌شده',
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
                            message:
                                'موردی حذف نشده است؛ موارد حذف‌شده تا یک ماه اینجا می‌مانند و قابل بازیابی‌اند.',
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
                                      style:
                                          ParadiseTypography.caption(palette),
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
                                        Expanded(
                                          child: ParadiseButton(
                                            label: 'بازیابی',
                                            icon: Icons.restore_outlined,
                                            variant:
                                                ParadiseButtonVariant.secondary,
                                            fullWidth: true,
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
