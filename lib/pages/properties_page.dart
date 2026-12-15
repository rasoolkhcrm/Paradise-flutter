// Properties module (R-015; old R-039..R-041, R-080..R-083, R-085,
// R-086, R-089, R-091, R-095, R-096, R-120, R-131, R-136, R-162,
// R-176, R-205).
//
// List (R-332 stage 5, owner-approved prototype 04-files):
// title + live file count header (no trash icon — the trash
// lives in the filter sheet), search at the top (old R-081)
// beside the filter button, exactly three deal chips
// همه/فروش/اجاره (old R-096/R-176) with type/status/sort in the
// filter sheet, large photo cards, a centred «+ فایل جدید» pill
// FAB, endless list with no numbered pagination (old R-089). Form: fields vary by property type, all optional
// (old R-039, R-082); province defaults to Ardabil, city to Sarein,
// one address field (old R-085); price two-way per-metre or total
// (old R-083); a random 6-digit code is generated automatically
// (old R-086). Detail is preview-first (old R-093, R-120): the
// customer face opens first and never shows owner, code, street or
// coordinates; the owner/admin fields live only in the edit form.
// Photos: JPEG/PNG/WebP only by magic bytes (old R-136), full-screen
// viewer with previous/next (old R-162). Deleted files go to trash
// and purge after one month (old R-047).
//
// Location (old R-041, R-085; D-024 superseded by the owner
// decision 2026-12-10): coordinates come ONLY from tapping the
// map picker (lib/pages/map_picker_page.dart, OpenStreetMap tiles,
// Sarein default) — there is no manual latitude/longitude input
// anywhere in the form. The picked point is kept as two plain
// doubles on the form state and stored on the model the same way
// as before. The map tiles need the internet: when offline the
// form and the picker ask the owner to go online and retry,
// instead of offering manual entry.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/reason_system.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/pages/map_picker_page.dart';
import 'package:paradise/pages/reason_sheet.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/share_page.dart';
import 'package:paradise/sync/online_check.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/share_links.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/storage/paradise_paths.dart';

const Map<String, String> _typeLabels = {
  'apartment': 'آپارتمان',
  'house': 'خانه / ویلا',
  'land': 'زمین',
  'shop': 'مغازه',
  'office': 'دفتر',
  'garden': 'باغ',
  'other': 'سایر',
};

/// Land-kind labels (old R-091), shown on the card subtitle.
const Map<String, String> _landKindLabels = {
  'residential': 'مسکونی',
  'commercial': 'تجاری',
  'agricultural': 'کشاورزی',
  'garden': 'باغ',
};

/// Apartment-scope labels (old R-091), shown on the card subtitle.
const Map<String, String> _apartmentScopeLabels = {
  'residential': 'مسکونی',
  'commercial': 'تجاری',
  'office': 'اداری',
};

/// Per-kind card icon with its own colour (old R-131): every kind
/// differs, not only land. The photo still wins when one exists —
/// this icon is only the no-photo fallback.
({IconData icon, Color color, Color softBg}) _kindIcon(
  String type,
  ParadisePalette palette,
) {
  return switch (type) {
    'apartment' => (
        icon: Icons.apartment_outlined,
        color: palette.primary,
        softBg: palette.primarySoft,
      ),
    'house' => (
        icon: Icons.house_outlined,
        color: palette.gold,
        softBg: palette.goldSoft,
      ),
    'land' => (
        icon: Icons.landscape_outlined,
        color: palette.warning,
        softBg: palette.warningSoft,
      ),
    'shop' => (
        icon: Icons.store_outlined,
        color: palette.danger,
        softBg: palette.dangerSoft,
      ),
    'office' => (
        icon: Icons.business_outlined,
        color: palette.info,
        softBg: palette.infoSoft,
      ),
    'garden' => (
        icon: Icons.park_outlined,
        color: palette.success,
        softBg: palette.successSoft,
      ),
    _ => (
        icon: Icons.category_outlined,
        color: palette.textSecondary,
        softBg: palette.surface2,
      ),
  };
}

String _statusLabel(String status) {
  return switch (status) {
    'available' => 'فعال',
    'archived' => 'بایگانی',
    'sold' => 'فروخته‌شده',
    _ => 'اجاره‌داده‌شده',
  };
}

class PropertiesPage extends StatefulWidget {
  const PropertiesPage(
      {super.key, required this.store, this.scrollToTopSignal});

  final Phase5Store store;

  /// Bumped by the home shell whenever its tab is tapped (R-212f):
  /// the page scrolls its list to the top.
  final ValueNotifier<int>? scrollToTopSignal;

  @override
  State<PropertiesPage> createState() => _PropertiesPageState();
}

class _PropertiesPageState extends State<PropertiesPage> {
  final _scroll = ScrollController();
  List<PropertyFile> _files = [];
  String _tab = 'all';
  String _query = '';
  String _sort = 'newest';

  /// Type and status filters (old R-176): 'all' or one of the
  /// property types / statuses.
  String _typeFilter = 'all';
  String _statusFilter = 'all';

  /// Local ids of files with at least one usable share link (old
  /// R-176): loaded best-effort after the list, so an offline
  /// device just shows no tag instead of an error.
  Set<String> _sharedIds = {};
  bool _loading = true;
  String? _loadError;
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.scrollToTopSignal?.addListener(_scrollToTop);
    _load();
  }

  @override
  void dispose() {
    widget.scrollToTopSignal?.removeListener(_scrollToTop);
    _scroll.dispose();
    _searchController.dispose();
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
    final files = await widget.store.loadProperties();
    if (!mounted) return;
    setState(() {
      _files = files;
      _loading = false;
    });
    // Share-link status loads after the list paints; one
    // best-effort lookup per file, failures silently skipped.
    unawaited(_loadSharedIds(files));
  }

  Future<void> _loadSharedIds(List<PropertyFile> files) async {
    final shared = <String>{};
    for (final file in files) {
      try {
        final links = await ShareLinkService().listLinks(file.id);
        if (links.any((link) => link.isUsable)) {
          shared.add(file.id);
        }
      } catch (_) {
        // Offline or sharing unconfigured: no tag, never an error.
      }
    }
    if (!mounted) return;
    setState(() => _sharedIds = shared);
  }

  List<PropertyFile> get _visible {
    final filtered = filterProperties(
      _files,
      _tab,
      _query,
      type: _typeFilter,
      status: _statusFilter,
    );
    return sortProperties(filtered, _sort);
  }

  Future<void> _openForm([PropertyFile? existing]) async {
    final changed = await Navigator.of(context).push<bool>(
      paradisePageRoute(
        (_) => PropertyFormPage(store: widget.store, existing: existing),
      ),
    );
    if (changed == true) await _load();
  }

  Future<void> _openDetail(PropertyFile file) async {
    final changed = await Navigator.of(context).push<bool>(
      paradisePageRoute(
        (_) => PropertyDetailPage(store: widget.store, file: file),
      ),
    );
    if (changed == true) await _load();
  }

  /// How many sheet filters are narrowing the list right now
  /// (type, status, a non-default sort): the count badge on the
  /// filter button (prototype .filter-btn .cnt).
  int get _activeFilterCount =>
      (_typeFilter != 'all' ? 1 : 0) +
      (_statusFilter != 'all' ? 1 : 0) +
      (_sort != 'newest' ? 1 : 0);

  /// The filter sheet (R-332 stage 5, prototype «فیلتر فایل‌ها»):
  /// every filter that is not one of the three deal chips lives
  /// here — property type, status and sort — plus the deleted
  /// files entry, which used to sit on the old sort strip. The
  /// header itself carries no trash icon. Choices apply live;
  /// «نمایش نتایج» just closes the sheet, «حذف فیلترها» clears
  /// the sheet filters and closes (the prototype behaviour).
  Future<void> _openFilterSheet() async {
    await showParadiseSheet<void>(
      context: context,
      title: 'فیلتر فایل‌ها',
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
                'نوع ملک و وضعیت را انتخاب کنید.',
                style: ParadiseTypography.secondary(palette),
              ),
              label('نوع ملک'),
              ParadiseChipRow(
                children: [
                  ParadiseChip(
                    label: 'همهٔ نوع‌ها',
                    selected: _typeFilter == 'all',
                    onSelected: (_) => apply(() => _typeFilter = 'all'),
                  ),
                  for (final entry in _typeLabels.entries)
                    ParadiseChip(
                      label: entry.value,
                      selected: _typeFilter == entry.key,
                      onSelected: (_) => apply(() => _typeFilter = entry.key),
                    ),
                ],
              ),
              label('وضعیت'),
              ParadiseChipRow(
                children: [
                  for (final status in const [
                    ('all', 'همهٔ وضعیت‌ها'),
                    ('available', 'فعال'),
                    ('sold', 'فروخته‌شده'),
                    ('rented', 'اجاره‌داده‌شده'),
                    ('archived', 'بایگانی'),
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
                    ('priceAsc', 'ارزان‌ترین'),
                    ('priceDesc', 'گران‌ترین'),
                    ('areaDesc', 'بزرگ‌ترین'),
                  ])
                    ParadiseChip(
                      label: sort.$2,
                      selected: _sort == sort.$1,
                      onSelected: (_) => apply(() => _sort = sort.$1),
                    ),
                ],
              ),
              const SizedBox(height: ParadiseSpacing.lg),
              const Divider(height: 1),
              // Deleted files (R-212e): the way into the trash,
              // kept reachable from here — never in the header.
              Semantics(
                button: true,
                label: 'فایل‌های حذف‌شده',
                child: InkWell(
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).push(
                      paradisePageRoute(
                        (_) => TrashPage(store: widget.store),
                      ),
                    );
                  },
                  borderRadius: const BorderRadius.all(
                    Radius.circular(ParadiseRadii.control),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: ParadiseTargets.min,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline,
                          size: ParadiseIconSizes.md,
                          color: palette.textSecondary,
                        ),
                        const SizedBox(width: ParadiseSpacing.md),
                        Expanded(
                          child: Text(
                            'فایل‌های حذف‌شده',
                            style: ParadiseTypography.body(palette),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              const SizedBox(height: ParadiseSpacing.lg),
              Row(
                children: [
                  Expanded(
                    child: ParadiseButton(
                      label: 'حذف فیلترها',
                      variant: ParadiseButtonVariant.outline,
                      fullWidth: true,
                      onPressed: () {
                        setState(() {
                          _typeFilter = 'all';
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

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final visible = _visible;
    // R-331: with NO files at all the page shows only the header
    // and the clean empty state (icon + copy + one CTA); search,
    // chips and the FAB all return once files exist. A search or
    // filter that narrows a non-empty list to zero is a different
    // state and keeps everything (no-results copy).
    final bool genuinelyEmpty = !_loading && _files.isEmpty;
    final bool filteredEmpty =
        !_loading && _files.isNotEmpty && visible.isEmpty;
    // Wide windows keep the prototype column centred (the Assets
    // stage-4 pattern) instead of stretching photo cards edge to
    // edge.
    final double sidePadding = () {
      final width = MediaQuery.sizeOf(context).width;
      final extra = (width - 820) / 2;
      return extra > ParadiseSpacing.pagePadding
          ? extra
          : ParadiseSpacing.pagePadding;
    }();
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              sidePadding,
              ParadiseSpacing.pagePadding + MediaQuery.paddingOf(context).top,
              sidePadding,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Page head (prototype .page-head): the title with
                // the live file count under it. No trash icon here
                // — the trash lives in the filter sheet.
                Text(
                  'فایل‌های ملکی',
                  style: ParadiseTypography.title(palette),
                ),
                const SizedBox(height: 2),
                Text(
                  '${toFaDigits('${visible.length}')} فایل',
                  style: ParadiseTypography.secondary(palette),
                ),
                if (!genuinelyEmpty) ...[
                  const SizedBox(height: ParadiseSpacing.md),
                  // Search + filter button (prototype .search-row):
                  // the button opens the filter sheet and carries
                  // the active-filter count badge.
                  Row(
                    children: [
                      Expanded(
                        child: ParadiseSearchField(
                          controller: _searchController,
                          hint: 'جست‌وجو: عنوان، کد، شهر…',
                          semanticLabel: 'جست‌وجو در فایل‌های ملکی',
                          onChanged: (value) => setState(() => _query = value),
                        ),
                      ),
                      const SizedBox(width: 10),
                      ParadiseFilterButton(
                        activeCount: _activeFilterCount,
                        onPressed: _openFilterSheet,
                      ),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  // Exactly three deal chips (prototype
                  // #dealChips): همه / فروش / اجاره. Every other
                  // filter lives in the sheet — no chip wall.
                  ParadiseChipRow(
                    children: [
                      for (final tab in const [
                        ('all', 'همه'),
                        ('sale', 'فروش'),
                        ('rent', 'اجاره'),
                      ])
                        ParadiseChip(
                          label: tab.$2,
                          selected: _tab == tab.$1,
                          onSelected: (_) => setState(() => _tab = tab.$1),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _loadError != null && !_loading
                ? Center(
                    child: Padding(
                      padding:
                          const EdgeInsets.all(ParadiseSpacing.pagePadding),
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
                    ? Padding(
                        padding: EdgeInsetsDirectional.fromSTEB(
                          sidePadding,
                          ParadiseSpacing.lg,
                          sidePadding,
                          0,
                        ),
                        child: const ParadiseSkeletonList(itemCount: 4),
                      )
                    : visible.isEmpty
                        ? LayoutBuilder(
                            builder: (context, constraints) {
                              // The empty state scrolls when it does not
                              // fit; the minHeight keeps it centred
                              // when there IS room (safe-zone scan
                              // R-242).
                              return SingleChildScrollView(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: constraints.maxHeight,
                                  ),
                                  child: Center(
                                    child: Padding(
                                      padding: EdgeInsetsDirectional.fromSTEB(
                                        sidePadding,
                                        ParadiseSpacing.lg,
                                        sidePadding,
                                        ParadiseSpacing.lg,
                                      ),
                                      child: SizedBox(
                                        width: double.infinity,
                                        child: filteredEmpty
                                            ? ParadiseEmptyState(
                                                icon: Icons.folder_outlined,
                                                title: 'فایلی پیدا نشد',
                                                message:
                                                    'جست‌وجو یا فیلترها را تغییر دهید، یا فایل تازه‌ای بسازید.',
                                                actionLabel: 'برداشتن فیلترها',
                                                onAction: () {
                                                  _searchController.clear();
                                                  setState(() {
                                                    _query = '';
                                                    _tab = 'all';
                                                    _typeFilter = 'all';
                                                    _statusFilter = 'all';
                                                    _sort = 'newest';
                                                  });
                                                },
                                              )
                                            : ParadiseEmptyState(
                                                icon: Icons.home_outlined,
                                                title: 'فایلی نیست',
                                                message:
                                                    'اولین فایل ملکی خود را بسازید.',
                                                actionLabel: 'فایل جدید',
                                                onAction: () => _openForm(),
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          )
                        // Endless list (old R-089): every file is
                        // shown, no numbered pages. Large photo
                        // cards (prototype .file-card). No
                        // pull-to-refresh (stage 8): the list
                        // reloads itself after every change.
                        : ListView.builder(
                            controller: _scroll,
                            padding: EdgeInsetsDirectional.fromSTEB(
                              sidePadding,
                              ParadiseSpacing.lg,
                              sidePadding,
                              ParadiseSpacing.pagePadding +
                                  ParadiseSpacing.fabClearance +
                                  MediaQuery.paddingOf(context).bottom,
                            ),
                            itemCount: visible.length,
                            itemBuilder: (context, index) {
                              final file = visible[index];
                              return ParadiseStaggeredEntrance(
                                index: index,
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: ParadiseSpacing.lg,
                                  ),
                                  child: _PropertyFileCard(
                                    file: file,
                                    shared: _sharedIds.contains(file.id),
                                    onTap: () => _openDetail(file),
                                  ),
                                ),
                              );
                            },
                          ),
          ),
        ],
      ),
      // The prototype FAB: a centred dark-green pill
      // «+ فایل جدید» floating over the list. Hidden while
      // genuinely empty (R-331): the empty state already carries
      // the one «فایل جدید» CTA.
      floatingActionButton: genuinelyEmpty || _loading
          ? null
          : ParadisePillFab(label: 'فایل جدید', onPressed: () => _openForm()),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }
}

/// One property file as the prototype's large photo card
/// (.file-card): full-width photo with the status badge on the
/// start side, the deal badge on the end side, title and
/// city/district + code on the dark gradient at the photo
/// bottom; under the photo, specs on the start side and the
/// compact price on the end side.
class _PropertyFileCard extends StatelessWidget {
  const _PropertyFileCard({
    required this.file,
    required this.shared,
    required this.onTap,
  });

  final PropertyFile file;

  /// An active share link exists for this file (old R-176).
  final bool shared;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final photo = file.photoPaths.isNotEmpty
        ? file.photoPaths.first
        : file.photoUrls.isNotEmpty
            ? file.photoUrls.first
            : null;
    final title =
        file.title.isEmpty ? (_typeLabels[file.type] ?? file.type) : file.title;
    // Land kind / apartment scope ride on the type spec (old
    // R-091): «زمین کشاورزی», «آپارتمان اداری».
    final refinement = file.type == 'land'
        ? _landKindLabels[file.landKind]
        : file.type == 'apartment'
            ? _apartmentScopeLabels[file.apartmentScope]
            : null;
    final typeLabel = [
      _typeLabels[file.type] ?? file.type,
      if (refinement != null) refinement,
    ].join(' ');
    final location = [
      if (file.city.isNotEmpty) file.city,
      if (file.address.isNotEmpty) file.address,
    ].join('، ');
    return Semantics(
      button: true,
      label: title,
      child: Container(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.fileCard),
          ),
          border: Border.fromBorderSide(
            BorderSide(color: palette.border),
          ),
          boxShadow: ParadiseElevation.raised,
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.all(
            Radius.circular(ParadiseRadii.fileCard),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 186,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (photo != null)
                          PropertyPhotoImage(
                            source: photo,
                            fit: BoxFit.cover,
                          )
                        else
                          _PhotoPlaceholder(type: file.type),
                        // Dark gradient at the photo bottom
                        // (prototype .fc-photo::after).
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                Color(0xD108120D),
                                Color(0x6108120D),
                                Color(0x0008120D),
                              ],
                              stops: [0, 0.38, 0.62],
                            ),
                          ),
                        ),
                        PositionedDirectional(
                          top: 12,
                          start: 12,
                          child: _PhotoBadge(
                            label: _statusLabel(file.status),
                            background: _statusBadgeColor(file.status),
                            foreground: _statusBadgeForeground(
                              file.status,
                            ),
                          ),
                        ),
                        PositionedDirectional(
                          top: 12,
                          end: 12,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _PhotoBadge(
                                label:
                                    file.purpose == 'rent' ? 'اجاره' : 'فروش',
                                background: const Color(0xF0FFFFFF),
                                foreground: ParadiseColors.ink,
                              ),
                              // Shared-link tag (old R-176): shown
                              // only while an active link exists.
                              if (shared) ...[
                                const SizedBox(height: ParadiseSpacing.sm),
                                const _PhotoBadge(
                                  label: 'اشتراک‌گذاری‌شده',
                                  background: Color(0xE008120D),
                                  foreground: Colors.white,
                                  icon: Icons.link_outlined,
                                ),
                              ],
                            ],
                          ),
                        ),
                        PositionedDirectional(
                          start: 16,
                          end: 16,
                          bottom: 13,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontFamily: ParadiseTypography.fontFamily,
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w800,
                                  height: 1.65,
                                  color: Colors.white,
                                  shadows: [
                                    Shadow(
                                      color: Color(0x73000000),
                                      blurRadius: 6,
                                      offset: Offset(0, 1),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  const Icon(
                                    Icons.place_outlined,
                                    size: 14,
                                    color: Color(0xE0FFFFFF),
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      location.isEmpty
                                          ? 'کد ${toFaDigits(file.code)}'
                                          : '$location · کد ${toFaDigits(file.code)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontFamily:
                                            ParadiseTypography.fontFamily,
                                        fontSize: 12.5,
                                        height: 1.55,
                                        color: Color(0xE0FFFFFF),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      16,
                      13,
                      16,
                      14,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (file.areaSqm != null)
                                  _SpecItem(
                                    icon: Icons.straighten_outlined,
                                    bold: formatAreaSqm(file.areaSqm!),
                                    rest: ' متر',
                                  ),
                                if (file.rooms != null)
                                  _SpecItem(
                                    icon: Icons.bed_outlined,
                                    bold: toFaDigits('${file.rooms}'),
                                    rest: ' خواب',
                                  ),
                                _SpecItem(
                                  icon: _kindIcon(file.type, palette).icon,
                                  bold: '',
                                  rest: typeLabel,
                                ),
                              ]
                                  .expand(
                                    (item) => [
                                      item,
                                      const SizedBox(
                                        width: ParadiseSpacing.sm,
                                      ),
                                    ],
                                  )
                                  .toList()
                                ..removeLast(),
                            ),
                          ),
                        ),
                        _PriceBlock(file: file),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Status badge colours on the photo (prototype .fc-badge):
/// فعال up-green, اجاره‌داده‌شده amber, فروخته‌شده dark,
/// بایگانی pale. Semantic colours, theme-independent like the
/// photo itself.
Color _statusBadgeColor(String status) {
  return switch (status) {
    'available' => ParadiseColors.up,
    'sold' => const Color(0xE0232B27),
    'archived' => const Color(0xD9FFFFFF),
    _ => const Color(0xFFB97A06),
  };
}

Color _statusBadgeForeground(String status) {
  return status == 'archived' ? const Color(0xFF55645C) : Colors.white;
}

/// A pill badge on the card photo (prototype .fc-badge).
class _PhotoBadge extends StatelessWidget {
  const _PhotoBadge({
    required this.label,
    required this.background,
    required this.foreground,
    this.icon,
  });

  final String label;
  final Color background;
  final Color foreground;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 14,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: const BorderRadius.all(
          Radius.circular(ParadiseRadii.full),
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x38000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: foreground),
            const SizedBox(width: ParadiseSpacing.xs),
          ],
          Text(
            label,
            style: TextStyle(
              fontFamily: ParadiseTypography.fontFamily,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              height: 1.7,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

/// The no-photo card top: an elegant placeholder in the same
/// design language — a soft brand gradient with the kind icon —
/// never a broken image. The caption gradient and badges sit on
/// top exactly as they do on a real photo.
class _PhotoPlaceholder extends StatelessWidget {
  const _PhotoPlaceholder({required this.type});

  final String type;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final kind = _kindIcon(type, palette);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: dark
              ? const [Color(0xFF1E3A2E), Color(0xFF12291F)]
              : const [Color(0xFFDCE9E0), Color(0xFFB9D2C2)],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 44),
          child: Icon(
            kind.icon,
            size: 56,
            color: dark
                ? const Color(0x59FFFFFF)
                : ParadiseColors.brand.withValues(alpha: 0.35),
          ),
        ),
      ),
    );
  }
}

/// One spec on the card foot (prototype .fc-specs): a small brand
/// icon, the value bold in ink, the unit muted. Only specs that
/// exist on the file are built — never invented values.
class _SpecItem extends StatelessWidget {
  const _SpecItem({
    required this.icon,
    required this.bold,
    required this.rest,
  });

  final IconData icon;
  final String bold;
  final String rest;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: palette.primary),
        const SizedBox(width: 4),
        Text.rich(
          TextSpan(
            children: [
              if (bold.isNotEmpty)
                TextSpan(
                  text: bold,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: palette.textHeading,
                  ),
                ),
              TextSpan(text: rest),
            ],
          ),
          style: TextStyle(
            fontFamily: ParadiseTypography.fontFamily,
            fontSize: 11.5,
            height: 1.55,
            color: palette.textSecondary,
          ),
        ),
      ],
    );
  }
}

/// The card price (prototype .fc-price-wrap), end-aligned: the
/// compact price in brand-deep, and under it the per-metre price
/// for a sale or the deposit for a rent, in small muted text.
/// Money stays Rial; every display truncates toward zero —
/// including a per-metre value derived from total and area.
class _PriceBlock extends StatelessWidget {
  const _PriceBlock({required this.file});

  final PropertyFile file;

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final priceColor = dark ? palette.primary : ParadiseColors.brandDeep;
    String? main;
    String? suffix;
    String? under;
    if (file.purpose == 'rent') {
      if (file.monthlyRentRial != null) {
        main = formatCompactToman(file.monthlyRentRial!);
        suffix = ' / ماه';
        if (file.rentDepositRial != null) {
          under = 'ودیعه ${formatCompactToman(file.rentDepositRial!)}';
        }
      } else if (file.rentDepositRial != null) {
        main = 'ودیعه ${formatCompactToman(file.rentDepositRial!)}';
      }
    } else if (file.totalPriceRial != null) {
      main = formatCompactToman(file.totalPriceRial!);
      final perMetre = file.pricePerMetreRial ??
          (file.areaSqm != null && file.areaSqm! > 0
              ? (file.totalPriceRial! / file.areaSqm!).truncate()
              : null);
      if (perMetre != null) {
        under = 'متری ${formatCompactToman(perMetre)}';
      }
    } else if (file.pricePerMetreRial != null) {
      main = 'متری ${formatCompactToman(file.pricePerMetreRial!)}';
    }
    if (main == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: main),
                if (suffix != null)
                  TextSpan(
                    text: suffix,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                    ),
                  ),
              ],
            ),
            maxLines: 1,
            style: TextStyle(
              fontFamily: ParadiseTypography.fontFamily,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              height: 1.6,
              color: priceColor,
            ),
          ),
          if (under != null)
            Text(
              under,
              maxLines: 1,
              style: TextStyle(
                fontFamily: ParadiseTypography.fontFamily,
                fontSize: 11,
                height: 1.55,
                color: palette.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

/// Add/edit form. Section order (old R-095): basic, physical,
/// financial, address and map, images, main owner, internal,
/// description always last. All fields optional (old R-039).
class PropertyFormPage extends StatefulWidget {
  const PropertyFormPage({
    super.key,
    required this.store,
    this.existing,
    this.checkOnline,
  });

  final Phase5Store store;
  final PropertyFile? existing;

  /// Injectable connectivity check, so widget tests can fake
  /// offline/online. Defaults to the real device check.
  final Future<bool> Function()? checkOnline;

  @override
  State<PropertyFormPage> createState() => _PropertyFormPageState();
}

class _PropertyFormPageState extends State<PropertyFormPage> {
  late String _type;
  late String _purpose;
  late String _status;
  final _title = TextEditingController();
  final _province = TextEditingController(text: 'اردبیل');
  final _city = TextEditingController(text: 'سرعین');
  final _address = TextEditingController();
  final _area = TextEditingController();
  final _rooms = TextEditingController();
  final _floor = TextEditingController();
  final _totalFloors = TextEditingController();
  final _unitsPerFloor = TextEditingController();
  final _yearBuilt = TextEditingController();
  final _deedStatus = TextEditingController();
  String _landKind = '';
  String _apartmentScope = '';
  final _perMetre = TextEditingController();
  final _totalPrice = TextEditingController();
  final _deposit = TextEditingController();
  final _monthlyRent = TextEditingController();

  // Exact Rial seeds behind the money fields: the fields show
  // Toman truncated for display, and an untouched field must
  // re-save the exact stored Rial, never truncated-Toman x 10
  // (the Rial remainder would be lost). The two-way pricing
  // recompute updates the derived field's seed to the exact
  // computed Rial for the same reason.
  String _perMetreSeedText = '';
  int? _perMetreSeedRial;
  String _totalPriceSeedText = '';
  int? _totalPriceSeedRial;
  String _depositSeedText = '';
  int? _depositSeedRial;
  String _monthlyRentSeedText = '';
  int? _monthlyRentSeedRial;
  // Coordinates come only from the map picker (R-085): plain
  // doubles, never text fields — there is no manual coordinate
  // input in this form.
  double? _latitude;
  double? _longitude;
  final _ownerName = TextEditingController();
  final _ownerPhone = TextEditingController();
  final _description = TextEditingController();
  List<String> _photoPaths = [];
  bool _saving = false;

  /// Null while the connectivity check is still running.
  bool? _mapOnline;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _type = existing?.type ?? 'apartment';
    _purpose = existing?.purpose ?? 'sale';
    _status = existing?.status ?? 'available';
    if (existing != null) {
      _title.text = existing.title;
      _province.text = existing.province;
      _city.text = existing.city;
      _address.text = existing.address;
      _area.text = existing.areaSqm?.toString() ?? '';
      _rooms.text = existing.rooms?.toString() ?? '';
      _floor.text = existing.floor?.toString() ?? '';
      _totalFloors.text = existing.totalFloors?.toString() ?? '';
      _unitsPerFloor.text = existing.unitsPerFloor?.toString() ?? '';
      _yearBuilt.text = existing.yearBuilt?.toString() ?? '';
      _deedStatus.text = existing.deedStatus;
      _landKind = existing.landKind;
      _apartmentScope = existing.apartmentScope;
      _perMetre.text = existing.pricePerMetreRial == null
          ? ''
          : (existing.pricePerMetreRial! ~/ 10).toString();
      _totalPrice.text = existing.totalPriceRial == null
          ? ''
          : (existing.totalPriceRial! ~/ 10).toString();
      _deposit.text = existing.rentDepositRial == null
          ? ''
          : (existing.rentDepositRial! ~/ 10).toString();
      _monthlyRent.text = existing.monthlyRentRial == null
          ? ''
          : (existing.monthlyRentRial! ~/ 10).toString();
      _latitude = existing.latitude;
      _longitude = existing.longitude;
      _ownerName.text = existing.ownerName;
      _ownerPhone.text = existing.ownerPhone;
      _description.text = existing.description;
      _photoPaths = List.of(existing.photoPaths);
    }
    _perMetreSeedText = _perMetre.text;
    _perMetreSeedRial = existing?.pricePerMetreRial;
    _totalPriceSeedText = _totalPrice.text;
    _totalPriceSeedRial = existing?.totalPriceRial;
    _depositSeedText = _deposit.text;
    _depositSeedRial = existing?.rentDepositRial;
    _monthlyRentSeedText = _monthlyRent.text;
    _monthlyRentSeedRial = existing?.monthlyRentRial;
    _refreshMapOnline();
  }

  Future<void> _refreshMapOnline() async {
    final online = await isDeviceOnline(checkOnline: widget.checkOnline);
    if (mounted) {
      setState(() => _mapOnline = online);
    }
  }

  @override
  void dispose() {
    for (final c in [
      _title,
      _province,
      _city,
      _address,
      _area,
      _rooms,
      _floor,
      _totalFloors,
      _unitsPerFloor,
      _yearBuilt,
      _deedStatus,
      _perMetre,
      _totalPrice,
      _deposit,
      _monthlyRent,
      _ownerName,
      _ownerPhone,
      _description,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  int? _intField(TextEditingController c) {
    final text = normalizeDigits(c.text.trim());
    if (text.isEmpty) return null;
    return int.tryParse(text);
  }

  double? _doubleField(TextEditingController c) {
    final text = normalizeDigits(c.text.trim());
    if (text.isEmpty) return null;
    return double.tryParse(text);
  }

  /// Two-way pricing (old R-083): when the owner edits one price
  /// field, the other recomputes from the area basis.
  void _onPerMetreChanged() {
    final perMetre = readTomanField(context, _perMetre, required: false);
    final area = _doubleField(_area);
    final total = PropertyFile.totalFromPerMetre(perMetre, area);
    if (total != null) {
      _totalPrice.text = (total ~/ 10).toString();
      _totalPriceSeedText = _totalPrice.text;
      _totalPriceSeedRial = total;
    }
  }

  void _onTotalChanged() {
    final total = readTomanField(context, _totalPrice, required: false);
    final area = _doubleField(_area);
    final perMetre = PropertyFile.perMetreFromTotal(total, area);
    if (perMetre != null) {
      _perMetre.text = (perMetre ~/ 10).toString();
      _perMetreSeedText = _perMetre.text;
      _perMetreSeedRial = perMetre;
    }
  }

  Future<void> _pickPhotos() async {
    final picker = ImagePicker();
    final picked = await picker.pickMultiImage();
    if (picked.isEmpty) return;
    // The one canonical photo folder (support directory). Older
    // builds wrote under documents; those files are still shown
    // by absolute path and are deleted by the wipe / corrupt-PIN
    // reset via paradiseAllPhotoDirectories.
    final photosDir = await paradisePhotosDirectory();
    await photosDir.create(recursive: true);
    final added = <String>[];
    for (final image in picked) {
      final bytes = await image.readAsBytes();
      if (!isSupportedImageBytes(bytes)) {
        if (!mounted) return;
        showParadiseSnackBar(
          context,
          'فقط عکس‌های JPEG و PNG و WebP پذیرفته می‌شوند.',
          isError: true,
        );
        continue;
      }
      final ext = image.name.contains('.') ? image.name.split('.').last : 'jpg';
      final target = File(
          '${photosDir.path}/${DateTime.now().millisecondsSinceEpoch}_${added.length}.$ext');
      await target.writeAsBytes(bytes);
      added.add(target.path);
    }
    if (added.isNotEmpty) {
      setState(() => _photoPaths = [..._photoPaths, ...added]);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final file = PropertyFile(
      id: widget.existing?.id ?? newPhase5Id('prop'),
      code: widget.existing?.code ?? randomFileCode(),
      type: _type,
      purpose: _purpose,
      title: _title.text.trim(),
      province:
          _province.text.trim().isEmpty ? 'اردبیل' : _province.text.trim(),
      city: _city.text.trim().isEmpty ? 'سرعین' : _city.text.trim(),
      address: _address.text.trim(),
      areaSqm: _doubleField(_area),
      rooms: _type == 'land' ? null : _intField(_rooms),
      floor: _type == 'land' ? null : _intField(_floor),
      totalFloors: _type == 'land' ? null : _intField(_totalFloors),
      unitsPerFloor: _type == 'land' ? null : _intField(_unitsPerFloor),
      yearBuilt: _type == 'land' ? null : _intField(_yearBuilt),
      deedStatus: _deedStatus.text.trim(),
      landKind: _type == 'land' ? _landKind : '',
      apartmentScope: _type == 'apartment' ? _apartmentScope : '',
      pricePerMetreRial: readTomanFieldPreserving(
        context,
        _perMetre,
        seededText: _perMetreSeedText,
        seededRial: _perMetreSeedRial,
        required: false,
      ),
      totalPriceRial: readTomanFieldPreserving(
        context,
        _totalPrice,
        seededText: _totalPriceSeedText,
        seededRial: _totalPriceSeedRial,
        required: false,
      ),
      rentDepositRial: readTomanFieldPreserving(
        context,
        _deposit,
        seededText: _depositSeedText,
        seededRial: _depositSeedRial,
        required: false,
      ),
      monthlyRentRial: readTomanFieldPreserving(
        context,
        _monthlyRent,
        seededText: _monthlyRentSeedText,
        seededRial: _monthlyRentSeedRial,
        required: false,
      ),
      latitude: _latitude,
      longitude: _longitude,
      ownerName: _ownerName.text.trim(),
      // Rename keeps identity; first name mints it (F-28).
      ownerPersonId: _ownerName.text.trim().isEmpty
          ? ''
          : (widget.existing?.ownerPersonId.isNotEmpty ?? false)
              ? widget.existing!.ownerPersonId
              : personIdForName(_ownerName.text.trim()),
      ownerPhone: normalizeDigits(_ownerPhone.text.trim()),
      description: _description.text.trim(),
      status: _status,
      photoPaths: _photoPaths,
      photoUrls: widget.existing?.photoUrls ?? const [],
      createdAtMillis: widget.existing?.createdAtMillis ?? now,
      updatedAtMillis: now,
    );
    final errors = file.validate();
    if (errors.isNotEmpty) {
      showParadiseSnackBar(
        context,
        'مقدار بعضی فیلدها معتبر نیست.',
        isError: true,
      );
      return;
    }
    setState(() => _saving = true);
    // Photo removal propagation (audit F-30): a photo taken
    // out of the form is tombstoned in the upload queue (so
    // the drain can never re-register it) and its storage
    // reference leaves the property row, so the removal syncs
    // to the other device and the share link; sync-ingest /
    // photo-delete then remove the object itself.
    var toSave = file;
    final existing = widget.existing;
    if (existing != null) {
      final removedPaths = existing.photoPaths
          .where((path) => !_photoPaths.contains(path))
          .toList();
      if (removedPaths.isNotEmpty) {
        final removedRefs = <String>{};
        for (final path in removedPaths) {
          final ref = await PhotoUploadQueue.instance.markPhotoRemoved(
            propertyId: existing.id,
            localPath: path,
          );
          if (ref != null) removedRefs.add(ref);
        }
        if (removedRefs.isNotEmpty) {
          toSave = file.copyWith(
            photoUrls: file.photoUrls
                .where((ref) => !removedRefs.contains(ref))
                .toList(),
          );
        }
      }
    }
    await widget.store.upsertProperty(toSave);
    // Photos picked offline queue for upload (old R-040, D-030):
    // the queue drains when the device is online, through the
    // photo-upload Edge Function. The property upsert above already
    // notified the upload scheduler through the store's sync hook.
    PhotoUploadQueue.instance.enqueueForProperty(toSave);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final isLand = _type == 'land';
    return Scaffold(
      appBar: ParadiseAppBar(
        title: widget.existing == null ? 'فایل جدید' : 'ویرایش فایل',
      ),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          const ParadiseSectionHeader(title: 'مشخصات پایه'),
          const SizedBox(height: ParadiseSpacing.sm),
          Text(
            'نوع ملک',
            style: ParadiseTypography.label(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseChipRow(
            children: [
              for (final entry in _typeLabels.entries)
                ParadiseChip(
                  label: entry.value,
                  selected: _type == entry.key,
                  onSelected: (_) => setState(() => _type = entry.key),
                ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.md),
          Text(
            'فروش یا اجاره',
            style: ParadiseTypography.label(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseSegmentedTabs(
            tabs: const [
              ParadiseSegmentedTab(
                label: 'فروش',
                icon: Icons.sell_outlined,
              ),
              ParadiseSegmentedTab(
                label: 'اجاره',
                icon: Icons.key_outlined,
              ),
            ],
            selectedIndex: _purpose == 'rent' ? 1 : 0,
            onChanged: (index) =>
                setState(() => _purpose = index == 1 ? 'rent' : 'sale'),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(label: 'عنوان', controller: _title),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'مشخصات فیزیکی'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseTextField(
            label: isLand ? 'مساحت زمین (متر مربع)' : 'متراژ (متر مربع)',
            controller: _area,
            keyboardType: TextInputType.number,
            normalizeDigits: true,
          ),
          const SizedBox(height: ParadiseSpacing.md),
          if (!isLand) ...[
            ParadiseTextField(
              label: 'تعداد اتاق',
              controller: _rooms,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              label: 'طبقه',
              controller: _floor,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              label: 'تعداد طبقات ساختمان',
              controller: _totalFloors,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              label: 'واحد در هر طبقه',
              controller: _unitsPerFloor,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              label: 'سال ساخت',
              controller: _yearBuilt,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(label: 'وضعیت سند', controller: _deedStatus),
            const SizedBox(height: ParadiseSpacing.md),
          ],
          if (isLand) ...[
            Text(
              'نوع زمین',
              style: ParadiseTypography.label(context.paradisePalette),
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseChipRow(
              children: [
                for (final kind in landKinds)
                  ParadiseChip(
                    label: kind,
                    selected: _landKind == kind,
                    onSelected: (_) => setState(() => _landKind = kind),
                  ),
              ],
            ),
          ],
          if (_type == 'apartment') ...[
            const SizedBox(height: ParadiseSpacing.md),
            Text(
              'کاربری آپارتمان',
              style: ParadiseTypography.label(context.paradisePalette),
            ),
            const SizedBox(height: ParadiseSpacing.sm),
            ParadiseChipRow(
              children: [
                for (final scope in apartmentScopes)
                  ParadiseChip(
                    label: scope,
                    selected: _apartmentScope == scope,
                    onSelected: (_) => setState(() => _apartmentScope = scope),
                  ),
              ],
            ),
          ],
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'مالی'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_purpose == 'sale') ...[
            ParadiseTextField(
              label: 'قیمت هر متر (تومان)',
              controller: _perMetre,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
              onChanged: (_) => _onPerMetreChanged(),
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              label: 'قیمت کل (تومان)',
              controller: _totalPrice,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
              onChanged: (_) => _onTotalChanged(),
            ),
          ] else ...[
            ParadiseTextField(
              label: 'ودیعه / رهن (تومان)',
              controller: _deposit,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
            const SizedBox(height: ParadiseSpacing.md),
            ParadiseTextField(
              label: 'اجاره ماهانه (تومان)',
              controller: _monthlyRent,
              keyboardType: TextInputType.number,
              normalizeDigits: true,
            ),
          ],
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'آدرس و موقعیت'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseTextField(label: 'استان', controller: _province),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(label: 'شهر', controller: _city),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            label: 'آدرس',
            controller: _address,
            maxLines: 2,
          ),
          const SizedBox(height: ParadiseSpacing.md),
          // Tap-on-map picker (old R-041, R-085): opens the map and
          // keeps the picked point as the form's coordinates. There
          // is no manual coordinate input: when offline the banner
          // below asks the owner to go online, and the picker
          // itself asks the same — the map tiles need the internet.
          if (_latitude != null && _longitude != null) ...[
            Text(
              'موقعیت انتخاب‌شده: ${toFaDigits(_latitude!.toStringAsFixed(5))} ، ${toFaDigits(_longitude!.toStringAsFixed(5))}',
              style: ParadiseTypography.body(context.paradisePalette),
            ),
            const SizedBox(height: ParadiseSpacing.md),
          ],
          if (_mapOnline == false)
            ParadiseBanner(
              message:
                  'برای انتخاب موقعیت روی نقشه به اینترنت نیاز است. لطفاً آنلاین شوید و بعد روی «انتخاب روی نقشه» بزنید.',
              actionLabel: 'تلاش دوباره',
              onAction: _refreshMapOnline,
            ),
          if (_mapOnline == false) const SizedBox(height: ParadiseSpacing.md),
          ParadiseButton(
            label: 'انتخاب روی نقشه',
            icon: Icons.map_outlined,
            variant: ParadiseButtonVariant.secondary,
            fullWidth: true,
            onPressed: () async {
              final picked = await Navigator.of(context).push<LatLng>(
                paradisePageRoute(
                  (_) => MapPickerPage(
                    initialLatitude: _latitude,
                    initialLongitude: _longitude,
                    checkOnline: widget.checkOnline,
                  ),
                ),
              );
              if (picked == null || !mounted) return;
              setState(() {
                _latitude = picked.latitude;
                _longitude = picked.longitude;
              });
            },
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          Text(
            'موقعیت ملک فقط با زدن روی نقشه انتخاب می‌شود؛ برای نمایش نقشه اینترنت لازم است.',
            style: ParadiseTypography.caption(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'عکس‌ها'),
          const SizedBox(height: ParadiseSpacing.sm),
          if (_photoPaths.isNotEmpty)
            SizedBox(
              height: 90,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _photoPaths.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsetsDirectional.only(
                    end: ParadiseSpacing.sm,
                  ),
                  child: Semantics(
                    button: true,
                    label: 'مشاهدهٔ عکس',
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).push(
                        paradisePageRoute(
                          (_) => PhotoViewerPage(
                            photos: _photoPaths,
                            initialIndex: i,
                          ),
                        ),
                      ),
                      child: Stack(
                        children: [
                          ClipRRect(
                            borderRadius: const BorderRadius.all(
                              Radius.circular(ParadiseRadii.small),
                            ),
                            child: Image.file(
                              File(_photoPaths[i]),
                              width: 90,
                              height: 90,
                              fit: BoxFit.cover,
                            ),
                          ),
                          PositionedDirectional(
                            top: 2,
                            end: 2,
                            child: Semantics(
                              button: true,
                              label: 'حذف عکس',
                              child: GestureDetector(
                                onTap: () => setState(() {
                                  _photoPaths = [..._photoPaths]..removeAt(i);
                                }),
                                child: Container(
                                  width: 26,
                                  height: 26,
                                  decoration: const BoxDecoration(
                                    color: Color(0x99000000),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.close,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseButton(
            label: 'افزودن عکس (JPEG / PNG / WebP)',
            icon: Icons.add_photo_alternate_outlined,
            variant: ParadiseButtonVariant.secondary,
            fullWidth: true,
            onPressed: _pickPhotos,
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'مالک اصلی'),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseTextField(label: 'نام مالک', controller: _ownerName),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            label: 'تلفن مالک',
            controller: _ownerPhone,
            keyboardType: TextInputType.phone,
            normalizeDigits: true,
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          const ParadiseSectionHeader(title: 'داخلی'),
          const SizedBox(height: ParadiseSpacing.sm),
          Text(
            'وضعیت فایل',
            style: ParadiseTypography.label(context.paradisePalette),
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          ParadiseChipRow(
            children: [
              for (final status in const [
                ('available', 'فعال'),
                ('sold', 'فروخته‌شده'),
                ('rented', 'اجاره‌داده‌شده'),
                ('archived', 'بایگانی'),
              ])
                ParadiseChip(
                  label: status.$2,
                  selected: _status == status.$1,
                  onSelected: (_) => setState(() => _status = status.$1),
                ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseTextField(
            label: 'توضیحات',
            controller: _description,
            maxLines: 4,
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          ParadiseButton(
            label: 'ذخیرهٔ فایل',
            onPressed: _save,
            loading: _saving,
            fullWidth: true,
          ),
        ],
      ),
    );
  }
}

/// Detail page, preview-first (old R-093, R-120): the customer face
/// opens first. Owner, code, street address and coordinates live
/// only in the edit form, never in this preview.
class PropertyDetailPage extends StatelessWidget {
  const PropertyDetailPage(
      {super.key, required this.store, required this.file});

  final Phase5Store store;
  final PropertyFile file;

  @override
  Widget build(BuildContext context) {
    final preview = file.toPublicJson();
    final photos = [
      ...file.photoPaths,
      ...file.photoUrls,
    ];
    // The same share / edit actions as the app-bar icons, also
    // offered as labelled buttons below the card (P-8): icon-only
    // actions leave half the page empty when there are no photos,
    // and a labelled button states the next step.
    Future<void> openShare() async {
      await Navigator.of(context).push(
        paradisePageRoute((_) => SharePage(file: file, store: store)),
      );
    }

    Future<void> openEdit() async {
      final changed = await Navigator.of(context).push<bool>(
        paradisePageRoute(
          (_) => PropertyFormPage(store: store, existing: file),
        ),
      );
      if (changed == true && context.mounted) {
        Navigator.of(context).pop(true);
      }
    }

    return Scaffold(
      appBar: ParadiseAppBar(
        title: file.title.isEmpty ? _typeLabels[file.type]! : file.title,
        actions: [
          ParadiseIconButton(
            icon: Icons.share_outlined,
            tooltip: 'اشتراک‌گذاری',
            onPressed: openShare,
          ),
          ParadiseIconButton(
            icon: Icons.edit_outlined,
            tooltip: 'ویرایش',
            onPressed: openEdit,
          ),
          ParadiseIconButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف',
            onPressed: () async {
              final confirmed = await confirmDelete(context, 'حذف فایل');
              if (!confirmed) return;
              await store.deleteProperty(file, '');
              if (context.mounted) Navigator.of(context).pop(true);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
        children: [
          if (photos.isNotEmpty)
            ParadiseStaggeredEntrance(
              index: 0,
              child: SizedBox(
                height: 220,
                child: PageView.builder(
                  // No `reverse`: the default follows the ambient
                  // RTL Directionality (R-212b), like the bank
                  // cards — first photo on the right, next on the
                  // left.
                  itemCount: photos.length,
                  itemBuilder: (context, i) {
                    final source = photos[i];
                    return GestureDetector(
                      onTap: () => Navigator.of(context).push(
                        paradisePageRoute(
                          (_) => PhotoViewerPage(
                            photos: photos,
                            initialIndex: i,
                          ),
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: const BorderRadius.all(
                          Radius.circular(ParadiseRadii.fileCard),
                        ),
                        child: PropertyPhotoImage(
                          source: source,
                          fit: BoxFit.cover,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          const SizedBox(height: ParadiseSpacing.md),
          ParadiseStaggeredEntrance(
            index: 1,
            child: ParadiseCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${preview['city']}، ${preview['province']}',
                    style: ParadiseTypography.title(context.paradisePalette),
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  Wrap(
                    spacing: ParadiseSpacing.sm,
                    runSpacing: ParadiseSpacing.sm,
                    children: [
                      ParadiseTag(
                        label: file.purpose == 'sale' ? 'فروش' : 'اجاره',
                        role: ParadiseTagRole.primary,
                      ),
                      ParadiseTag(
                        label: switch (file.status) {
                          'sold' => 'فروخته‌شده',
                          'rented' => 'اجاره‌داده‌شده',
                          'archived' => 'بایگانی',
                          _ => 'فعال',
                        },
                        role: file.status == 'available'
                            ? ParadiseTagRole.success
                            : ParadiseTagRole.warning,
                      ),
                      if (photos.isNotEmpty)
                        ParadiseTag(
                          label: '${toFaDigits('${photos.length}')} عکس',
                          role: ParadiseTagRole.info,
                        ),
                    ],
                  ),
                  const SizedBox(height: ParadiseSpacing.md),
                  const Divider(height: 1),
                  const SizedBox(height: ParadiseSpacing.sm),
                  phase5InfoRow('نوع ملک', _typeLabels[file.type]!),
                  phase5InfoRow(
                    'فروش / اجاره',
                    file.purpose == 'sale' ? 'فروش' : 'اجاره',
                  ),
                  if (file.areaSqm != null)
                    phase5InfoRow(
                      'متراژ',
                      // M-2: whole areas show with no ".۰"
                      // ("۱۲۰", never "۱۲۰.۰").
                      '${formatAreaSqm(file.areaSqm!)} متر مربع',
                    ),
                  if (file.rooms != null)
                    phase5InfoRow(
                      'اتاق',
                      toFaDigits('${file.rooms}'),
                    ),
                  if (file.floor != null)
                    phase5InfoRow(
                      'طبقه',
                      toFaDigits('${file.floor}'),
                    ),
                  if (file.totalPriceRial != null)
                    _moneyInfoRow(
                      context,
                      'قیمت',
                      file.totalPriceRial!,
                    ),
                  if (file.pricePerMetreRial != null)
                    _moneyInfoRow(
                      context,
                      'قیمت هر متر',
                      file.pricePerMetreRial!,
                    ),
                  if (file.rentDepositRial != null)
                    _moneyInfoRow(
                      context,
                      'ودیعه / رهن',
                      file.rentDepositRial!,
                    ),
                  if (file.monthlyRentRial != null)
                    _moneyInfoRow(
                      context,
                      'اجاره ماهانه',
                      file.monthlyRentRial!,
                    ),
                  if (file.description.isNotEmpty) ...[
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(file.description),
                  ],
                ],
              ),
            ),
          ),
          if (file.latitude != null && file.longitude != null) ...[
            const SizedBox(height: ParadiseSpacing.md),
            ClipRRect(
              borderRadius: const BorderRadius.all(
                Radius.circular(ParadiseRadii.card),
              ),
              child: SizedBox(
                height: 200,
                child: FlutterMap(
                  options: MapOptions(
                    initialCenter: LatLng(file.latitude!, file.longitude!),
                    initialZoom: 15,
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.none,
                    ),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.paradise.paradise',
                    ),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: LatLng(file.latitude!, file.longitude!),
                          width: ParadiseTargets.min,
                          height: ParadiseTargets.min,
                          child: Icon(
                            Icons.location_on,
                            color: context.paradisePalette.danger,
                            size: ParadiseIconSizes.xl,
                          ),
                        ),
                      ],
                    ),
                    const SimpleAttributionLayer(
                      builder: _osmAttribution,
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: ParadiseSpacing.sm),
          // P-8: the caption is user-facing copy, not an internal
          // note — it says what the customer sees, in the
          // customer's terms.
          const ParadiseBanner(
            message:
                'مشتری همین نما را می‌بیند — بدون نام مالک، کد فایل، آدرس و مختصات.',
            isWarning: false,
          ),
          const SizedBox(height: ParadiseSpacing.md),
          // P-8: labelled share / edit actions fill the page when
          // there are no photos; delete stays icon-only in the
          // app bar, where destructive actions belong.
          Row(
            children: [
              Expanded(
                child: ParadiseButton(
                  label: 'اشتراک‌گذاری',
                  icon: Icons.share_outlined,
                  variant: ParadiseButtonVariant.secondary,
                  onPressed: openShare,
                ),
              ),
              const SizedBox(width: ParadiseSpacing.md),
              Expanded(
                child: ParadiseButton(
                  label: 'ویرایش',
                  icon: Icons.edit_outlined,
                  onPressed: openEdit,
                ),
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.lg),
          FutureBuilder<List<LedgerDocument>>(
            future: LedgerStore(backend: JsonStore()).loadDocuments(),
            builder: (context, snapshot) {
              final ledger = LedgerStore(backend: JsonStore());
              return LinkedTransactionsSection(
                transactions:
                    transactionsForProperty(snapshot.data ?? const [], file.id),
                ledger: ledger,
                phase5Store: store,
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Label + money row matching the [phase5InfoRow] label width.
Widget _moneyInfoRow(BuildContext context, String label, int amountRial) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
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
        Expanded(
          // Plain wrapping Text, not ParadiseBalanceText: the
          // balance widget is single-line with an ellipsis, and a
          // realistic price (5.4 billion Toman) truncated to
          // "۵٬۴۰۰٬۰۰۰٬۰۰۰ تو…" beside the 110 px label
          // (screenshot-pass finding F-012). Money must never be
          // cut: here the number stays whole on the first line
          // and the unit word wraps below it. Same string and
          // style as the balance widget, so the look is unchanged
          // when the amount fits.
          child: Text(
            formatTomanWithUnit(amountRial),
            style: ParadiseTypography.balanceSmall(
              context.paradisePalette,
            ),
          ),
        ),
      ],
    ),
  );
}

/// OpenStreetMap attribution for the detail map (the layer's
/// builder form, avoiding the deprecated widget form).
Widget _osmAttribution(BuildContext context) => const Text(
      'OpenStreetMap contributors',
      style: TextStyle(fontSize: 10),
    );
