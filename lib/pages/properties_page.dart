// Properties module (R-015; old R-039..R-041, R-080..R-083, R-085,
// R-086, R-089, R-091, R-095, R-096, R-120, R-131, R-136, R-162,
// R-176, R-205).
//
// List: همه/فروش/اجاره tabs directly under the header (old R-096,
// with the همه segment restored by old R-176), search at the top
// (old R-081), sort, endless list with no numbered pagination
// (old R-089). Form: fields vary by property type, all optional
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
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:paradise/pages/map_picker_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/share_page.dart';
import 'package:paradise/sync/online_check.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/share_links.dart';
import 'package:paradise/ui/paradise_ui.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:path_provider/path_provider.dart';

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

/// Status tag role per property status. The tag carries the label
/// as text, never colour alone.
ParadiseTagRole _statusRole(String status) {
  return switch (status) {
    'available' => ParadiseTagRole.success,
    'sold' => ParadiseTagRole.gold,
    'rented' => ParadiseTagRole.info,
    _ => ParadiseTagRole.primary,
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

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    // R-331 (owner phone screenshot): with NO files at all the
    // page showed a search field, three filter groups, a sort row
    // AND two «فایل جدید» buttons (empty-state CTA + bottom bar).
    // A genuinely empty page now shows ONLY the clean empty state
    // (icon + copy + one CTA — the R-329 brief); search, filters,
    // sort and the bottom bar all return once files exist. A
    // search/filter that narrows a non-empty list to zero is a
    // different state and keeps everything (no-results copy).
    final bool genuinelyEmpty = !_loading && _files.isEmpty;
    final bool filteredEmpty =
        !_loading && _files.isNotEmpty && visible.isEmpty;
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'فایل‌های ملکی'),
      body: Column(
        children: [
          if (!genuinelyEmpty) ...[
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                ParadiseSpacing.pagePadding,
                ParadiseSpacing.sm,
                ParadiseSpacing.pagePadding,
                0,
              ),
              child: ParadiseSearchField(
                controller: _searchController,
                hint: 'جستجو: عنوان، کد، شهر…',
                semanticLabel: 'جستجو در فایل‌های ملکی',
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            // R-329: ONE horizontal scrolling filter bar — the
            // all/sale/rent tabs, the type chips and the status
            // chips in a single row with thin dividers between the
            // groups (a peeking chip is the scroll affordance),
            // replacing three stacked wrapping rows that ate half
            // the screen. Hidden while the page is genuinely empty
            // (R-331): no files means nothing to filter.
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: ParadiseSpacing.pagePadding,
                vertical: ParadiseSpacing.sm,
              ),
              child: ParadiseFilterBar(
                groups: [
                  [
                    for (final tab in ['all', 'sale', 'rent'])
                      ParadiseChip(
                        label: tab == 'all'
                            ? 'همه'
                            : tab == 'sale'
                                ? 'فروش'
                                : 'اجاره',
                        selected: _tab == tab,
                        onSelected: (_) => setState(() => _tab = tab),
                      ),
                  ],
                  [
                    ParadiseChip(
                      label: 'همه نوع‌ها',
                      selected: _typeFilter == 'all',
                      onSelected: (_) => setState(() => _typeFilter = 'all'),
                    ),
                    for (final entry in _typeLabels.entries)
                      ParadiseChip(
                        label: entry.value,
                        selected: _typeFilter == entry.key,
                        onSelected: (_) =>
                            setState(() => _typeFilter = entry.key),
                      ),
                  ],
                  [
                    for (final status in [
                      ('all', 'همه وضعیت‌ها'),
                      ('available', 'فعال'),
                      ('sold', 'فروخته‌شده'),
                      ('rented', 'اجاره‌داده‌شده'),
                      ('archived', 'بایگانی'),
                    ])
                      ParadiseChip(
                        label: status.$2,
                        selected: _statusFilter == status.$1,
                        onSelected: (_) =>
                            setState(() => _statusFilter = status.$1),
                      ),
                  ],
                ],
              ),
            ),
            // Sort + trash (R-212e): a compact trailing row — the
            // sort dropdown and the deleted-files entry, aligned to
            // the end.
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                horizontal: ParadiseSpacing.pagePadding,
              ),
              child: Row(
                children: [
                  const Spacer(),
                  DropdownButton<String>(
                    value: _sort,
                    underline: const SizedBox.shrink(),
                    items: const [
                      DropdownMenuItem(
                          value: 'newest', child: Text('جدیدترین')),
                      DropdownMenuItem(
                          value: 'priceAsc', child: Text('ارزان‌ترین')),
                      DropdownMenuItem(
                          value: 'priceDesc', child: Text('گران‌ترین')),
                      DropdownMenuItem(
                          value: 'areaDesc', child: Text('بزرگ‌ترین')),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => _sort = value);
                    },
                  ),
                  // Deleted files (R-212e): a standalone entry. The
                  // trash itself already exists (TrashPage); this is
                  // just the way in.
                  ParadiseIconButton(
                    icon: Icons.delete_outline,
                    tooltip: 'فایل‌های حذف‌شده',
                    onPressed: () {
                      Navigator.of(context).push(
                        paradisePageRoute(
                          (_) => TrashPage(store: widget.store),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
          Expanded(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
                    child: ParadiseSkeletonList(itemCount: 6),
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
                                child: filteredEmpty
                                    ? ParadiseEmptyState(
                                        icon: Icons.search_off_outlined,
                                        title: 'نتیجه‌ای نیست',
                                        message:
                                            'فایلی با این جست‌وجو یا فیلتر پیدا نشد.',
                                        actionLabel: 'برداشتن فیلترها',
                                        onAction: () {
                                          _searchController.clear();
                                          setState(() {
                                            _query = '';
                                            _tab = 'all';
                                            _typeFilter = 'all';
                                            _statusFilter = 'all';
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
                          );
                        },
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        // Endless list (old R-089): every file is
                        // shown, no numbered pages.
                        child: ListView.builder(
                          controller: _scroll,
                          padding: ParadiseSafeZone.pageInsets(context),
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final file = visible[index];
                            final photo = file.photoPaths.isNotEmpty
                                ? file.photoPaths.first
                                : file.photoUrls.isNotEmpty
                                    ? file.photoUrls.first
                                    : null;
                            // Land kind / apartment scope on the
                            // subtitle (old R-091).
                            final refinement = file.type == 'land'
                                ? _landKindLabels[file.landKind]
                                : file.type == 'apartment'
                                    ? _apartmentScopeLabels[file.apartmentScope]
                                    : null;
                            final kindIcon = _kindIcon(
                              file.type,
                              context.paradisePalette,
                            );
                            return ParadiseStaggeredEntrance(
                              index: index,
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  bottom: ParadiseSpacing.cardGap,
                                ),
                                child: ParadiseCard(
                                  onTap: () => _openDetail(file),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (photo != null)
                                        ClipRRect(
                                          borderRadius: const BorderRadius.all(
                                            Radius.circular(
                                              ParadiseRadii.small,
                                            ),
                                          ),
                                          child: SizedBox(
                                            width: 72,
                                            height: 72,
                                            child: PropertyPhotoImage(
                                              source: photo,
                                              fit: BoxFit.cover,
                                            ),
                                          ),
                                        )
                                      else
                                        // No-photo fallback: the SAME
                                        // 72×72 rounded square as the
                                        // photo, in the kind's soft
                                        // colour — one silhouette per
                                        // card (Trigen consistency),
                                        // never a circle.
                                        ClipRRect(
                                          borderRadius: const BorderRadius.all(
                                            Radius.circular(
                                              ParadiseRadii.small,
                                            ),
                                          ),
                                          child: SizedBox(
                                            width: 72,
                                            height: 72,
                                            child: ColoredBox(
                                              color: kindIcon.softBg,
                                              child: Center(
                                                child: Icon(
                                                  kindIcon.icon,
                                                  color: kindIcon.color,
                                                  size: 30,
                                                ),
                                              ),
                                            ),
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
                                            Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    file.title.isEmpty
                                                        ? _typeLabels[
                                                            file.type]!
                                                        : file.title,
                                                    style: ParadiseTypography
                                                        .cardTitle(
                                                      context.paradisePalette,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(
                                                  width: ParadiseSpacing.sm,
                                                ),
                                                // Shared-link tag (old
                                                // R-176): shown only
                                                // when an active link
                                                // exists, nothing when
                                                // not.
                                                if (_sharedIds.contains(
                                                  file.id,
                                                )) ...[
                                                  const ParadiseTag(
                                                    label: 'اشتراک‌گذاری‌شده',
                                                    role: ParadiseTagRole.info,
                                                  ),
                                                  const SizedBox(
                                                    width: ParadiseSpacing.sm,
                                                  ),
                                                ],
                                                ParadiseTag(
                                                  label: _statusLabel(
                                                    file.status,
                                                  ),
                                                  role: _statusRole(
                                                    file.status,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(
                                              height: ParadiseSpacing.xs,
                                            ),
                                            Text(
                                              [
                                                file.city,
                                                _typeLabels[file.type]!,
                                                if (refinement != null)
                                                  refinement,
                                                toFaDigits(file.code),
                                              ].join(' • '),
                                              style: ParadiseTypography.caption(
                                                context.paradisePalette,
                                              ),
                                            ),
                                            if (file.totalPriceRial !=
                                                null) ...[
                                              const SizedBox(
                                                height: ParadiseSpacing.xs,
                                              ),
                                              ParadiseBalanceText(
                                                amountRial:
                                                    file.totalPriceRial!,
                                              ),
                                            ],
                                            if (file.purpose == 'rent' &&
                                                file.monthlyRentRial !=
                                                    null) ...[
                                              const SizedBox(
                                                height: ParadiseSpacing.xs,
                                              ),
                                              // Wrap, not Row: a large
                                              // monthly rent does not fit
                                              // beside its label on a narrow
                                              // phone — same overflow class
                                              // as the deal rows (see
                                              // docs/SCREENSHOT_REVIEW.md).
                                              Wrap(
                                                children: [
                                                  Text(
                                                    'اجاره ماهانه: ',
                                                    style: ParadiseTypography
                                                        .caption(
                                                      context.paradisePalette,
                                                    ),
                                                  ),
                                                  ParadiseBalanceText(
                                                    amountRial:
                                                        file.monthlyRentRial!,
                                                    style:
                                                        ParadiseTypography.body(
                                                      context.paradisePalette,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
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
          ),
        ],
      ),
      // Thumb-reachable primary action pinned to the bottom.
      // Hidden while genuinely empty (R-331): the empty state
      // already carries the one «فایل جدید» CTA — two identical
      // buttons on one screen read as a mistake.
      bottomNavigationBar: genuinelyEmpty
          ? null
          : ParadiseSafeBottomBar(
              child: ParadiseButton(
                label: 'فایل جدید',
                icon: Icons.add,
                onPressed: () => _openForm(),
                fullWidth: true,
              ),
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
    }
  }

  void _onTotalChanged() {
    final total = readTomanField(context, _totalPrice, required: false);
    final area = _doubleField(_area);
    final perMetre = PropertyFile.perMetreFromTotal(total, area);
    if (perMetre != null) {
      _perMetre.text = (perMetre ~/ 10).toString();
    }
  }

  Future<void> _pickPhotos() async {
    final picker = ImagePicker();
    final picked = await picker.pickMultiImage();
    if (picked.isEmpty) return;
    final dir = await getApplicationDocumentsDirectory();
    final photosDir = Directory('${dir.path}/paradise_photos');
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
      pricePerMetreRial: readTomanField(context, _perMetre, required: false),
      totalPriceRial: readTomanField(context, _totalPrice, required: false),
      rentDepositRial: readTomanField(context, _deposit, required: false),
      monthlyRentRial: readTomanField(context, _monthlyRent, required: false),
      latitude: _latitude,
      longitude: _longitude,
      ownerName: _ownerName.text.trim(),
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
    await widget.store.upsertProperty(file);
    // Photos picked offline queue for upload (old R-040, D-030):
    // the queue drains when the device is online, through the
    // photo-upload Edge Function. The property upsert above already
    // notified the upload scheduler through the store's sync hook.
    PhotoUploadQueue.instance.enqueueForProperty(file);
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
          DropdownButtonFormField<String>(
            value: _type,
            decoration: const InputDecoration(labelText: 'نوع ملک'),
            items: _typeLabels.entries
                .map(
                    (e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged: (v) => setState(() => _type = v ?? 'apartment'),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          DropdownButtonFormField<String>(
            value: _purpose,
            decoration: const InputDecoration(labelText: 'فروش یا اجاره'),
            items: const [
              DropdownMenuItem(value: 'sale', child: Text('فروش')),
              DropdownMenuItem(value: 'rent', child: Text('اجاره')),
            ],
            onChanged: (v) => setState(() => _purpose = v ?? 'sale'),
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
          if (isLand)
            DropdownButtonFormField<String>(
              value: _landKind.isEmpty ? null : _landKind,
              decoration: const InputDecoration(labelText: 'نوع زمین'),
              items: landKinds
                  .map((k) => DropdownMenuItem(value: k, child: Text(k)))
                  .toList(),
              onChanged: (v) => setState(() => _landKind = v ?? ''),
            ),
          if (_type == 'apartment') ...[
            const SizedBox(height: ParadiseSpacing.md),
            DropdownButtonFormField<String>(
              value: _apartmentScope.isEmpty ? null : _apartmentScope,
              decoration: const InputDecoration(labelText: 'کاربری آپارتمان'),
              items: apartmentScopes
                  .map((k) => DropdownMenuItem(value: k, child: Text(k)))
                  .toList(),
              onChanged: (v) => setState(() => _apartmentScope = v ?? ''),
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
                      child: ClipRRect(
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
          DropdownButtonFormField<String>(
            value: _status,
            decoration: const InputDecoration(labelText: 'وضعیت فایل'),
            items: const [
              DropdownMenuItem(value: 'available', child: Text('فعال')),
              DropdownMenuItem(value: 'sold', child: Text('فروخته‌شده')),
              DropdownMenuItem(value: 'rented', child: Text('اجاره‌داده‌شده')),
              DropdownMenuItem(value: 'archived', child: Text('بایگانی')),
            ],
            onChanged: (v) => setState(() => _status = v ?? 'available'),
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
        paradisePageRoute((_) => SharePage(file: file)),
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
                          Radius.circular(ParadiseRadii.card),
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
          const SizedBox(height: ParadiseSpacing.sm),
          // P-8: the caption is user-facing copy, not an internal
          // note — it says what the customer sees, in the
          // customer's terms.
          Text(
            'مشتری همین نما را می‌بیند — بدون نام مالک، کد فایل، آدرس و مختصات.',
            style: ParadiseTypography.caption(context.paradisePalette),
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
