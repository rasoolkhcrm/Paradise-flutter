// Photo cleanup page (old R-013, R-014, R-045).
//
// Lists the photo files on disk that no property references
// (dry-run preview first), and deletes them only after a
// two-step confirmation. Photos of active listings, sold files
// and trashed files are all referenced, so they are never
// offered for deletion. Each file is deleted on its own: one
// failure never blocks the rest, and the page reports how many
// files were actually removed.
//
// Age-based retention (old R-045): a second section offers the
// photos of properties whose deal completed longer ago than the
// retention policy (days, set on this page; off by default, so
// nothing is offered until the owner picks a policy). Only the
// photo files are offered — never the property data, the price,
// the profit or the deal history — and only after the same
// preview + confirm. Deleting an aged photo also removes its
// reference from the property record, so no broken image stays
// behind.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/storage/photo_cleanup.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// SharedPreferences key for the photo-retention policy (old
/// R-045): days to keep a property's photos after its deal
/// completes. 0 (the default) means off — no aged photos are
/// offered until the owner picks a number.
const String photoRetentionDaysKey = 'photo_retention_days';

/// Storage cleanup: orphaned property photos.
class PhotoCleanupPage extends StatefulWidget {
  const PhotoCleanupPage({super.key, required this.store});

  final Phase5Store store;

  @override
  State<PhotoCleanupPage> createState() => _PhotoCleanupPageState();
}

class _PhotoCleanupPageState extends State<PhotoCleanupPage> {
  List<String> _orphans = [];
  int _orphanBytes = 0;
  int _totalFiles = 0;
  bool _loading = true;
  bool _deleting = false;
  String? _result;

  /// Age-based retention (old R-045).
  int _retentionDays = 0;
  List<AgedDealPhoto> _agedPhotos = [];
  int _agedBytes = 0;
  Map<String, PropertyFile> _propertiesById = {};
  bool _deletingAged = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final properties = await widget.store.loadProperties();
    final deals = await widget.store.loadDeals();
    final prefs = await SharedPreferences.getInstance();
    final retentionDays = prefs.getInt(photoRetentionDaysKey) ?? 0;
    final referenced = properties.expand((p) => p.photoPaths);
    final dir = await getApplicationDocumentsDirectory();
    final photosDir = Directory('${dir.path}/paradise_photos');
    var files = <File>[];
    if (await photosDir.exists()) {
      files =
          await photosDir.list().where((e) => e is File).cast<File>().toList();
    }
    final orphans = findOrphanPhotoPaths(
      referencedPaths: referenced,
      diskPaths: files.map((f) => f.path),
    );
    var bytes = 0;
    for (final path in orphans) {
      try {
        bytes += await File(path).length();
      } catch (_) {
        // An unreadable file still counts as an orphan; its size
        // is just unknown.
      }
    }
    final aged = findAgedDealPhotoPaths(
      deals: deals,
      properties: properties,
      nowMillis: DateTime.now().millisecondsSinceEpoch,
      retentionDays: retentionDays,
    );
    var agedBytes = 0;
    for (final photo in aged) {
      try {
        agedBytes += await File(photo.photoPath).length();
      } catch (_) {
        // Same as orphans: an unreadable file still counts.
      }
    }
    if (!mounted) return;
    setState(() {
      _orphans = orphans;
      _orphanBytes = bytes;
      _totalFiles = files.length;
      _loading = false;
      _retentionDays = retentionDays;
      _agedPhotos = aged;
      _agedBytes = agedBytes;
      _propertiesById = {for (final p in properties) p.id: p};
    });
  }

  /// Human-readable byte size (Persian digits, KB / MB).
  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      final mb = (bytes / (1024 * 1024)).toStringAsFixed(1);
      return '${toFaDigits(mb)} مگابایت';
    }
    return '${toFaDigits('${(bytes / 1024).ceil()}')} کیلوبایت';
  }

  Future<void> _deleteOrphans() async {
    // Step one of the two-step confirm: the dialog states the
    // count and that the delete cannot be undone.
    final confirmed = await showParadiseConfirmDialog(
      context: context,
      title: 'حذف عکس‌های اضافی؟',
      message:
          '${toFaDigits('${_orphans.length}')} عکس که به هیچ فایلی وصل نیستند حذف شوند؟ این کار برگشت‌پذیر نیست.',
      confirmLabel: 'حذف',
      cancelLabel: 'انصراف',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deleting = true);
    var deleted = 0;
    for (final path in _orphans) {
      try {
        await File(path).delete();
        deleted++;
      } catch (_) {
        // Keep going: one undeletable file never blocks the rest.
      }
    }
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _result = deleted == _orphans.length
          ? '${toFaDigits('$deleted')} عکس حذف شد.'
          : '${toFaDigits('$deleted')} عکس از ${toFaDigits('${_orphans.length}')} عکس حذف شد؛ بقیه حذف نشدند.';
    });
    await _load();
  }

  /// Saves the retention policy (old R-045): 0 turns the aged
  /// offers off entirely.
  Future<void> _setRetention(int days) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(photoRetentionDaysKey, days);
    if (!mounted) return;
    setState(() => _retentionDays = days);
    await _load();
  }

  /// Deletes the aged deal photos after the two-step confirm
  /// (old R-045): the preview above is step one, this dialog is
  /// step two. Only the photo files go — the property, its price
  /// and its deal history stay — and each deleted photo's
  /// reference is removed from its property record, so no broken
  /// image stays behind.
  Future<void> _deleteAged() async {
    final confirmed = await showParadiseConfirmDialog(
      context: context,
      title: 'حذف عکس‌های معامله‌های قدیمی؟',
      message:
          '${toFaDigits('${_agedPhotos.length}')} عکس از معامله‌هایی که بیش از ${toFaDigits('$_retentionDays')} روز پیش تکمیل شده‌اند حذف شوند؟ فقط عکس‌ها حذف می‌شوند؛ اطلاعات فایل، قیمت و سابقهٔ معامله باقی می‌ماند. این کار برگشت‌پذیر نیست.',
      confirmLabel: 'حذف',
      cancelLabel: 'انصراف',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deletingAged = true);
    var deleted = 0;
    final removedByProperty = <String, List<String>>{};
    for (final photo in _agedPhotos) {
      try {
        await File(photo.photoPath).delete();
        deleted++;
        (removedByProperty[photo.propertyId] ??= []).add(photo.photoPath);
      } catch (_) {
        // Keep going: one undeletable file never blocks the rest.
      }
    }
    for (final entry in removedByProperty.entries) {
      final property = _propertiesById[entry.key];
      if (property == null) continue;
      final remaining =
          property.photoPaths.where((p) => !entry.value.contains(p)).toList();
      await widget.store.upsertProperty(
        property.copyWith(
          photoPaths: remaining,
          updatedAtMillis: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    if (!mounted) return;
    setState(() {
      _deletingAged = false;
      _result = deleted == _agedPhotos.length
          ? '${toFaDigits('$deleted')} عکس قدیمی حذف شد.'
          : '${toFaDigits('$deleted')} عکس از ${toFaDigits('${_agedPhotos.length}')} عکس قدیمی حذف شد؛ بقیه حذف نشدند.';
    });
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'پاک‌سازی عکس‌ها'),
      body: _loading
          ? ListView(
              padding: const EdgeInsetsDirectional.all(
                ParadiseSpacing.pagePadding,
              ),
              children: const [
                ParadiseSkeletonHero(),
                SizedBox(height: ParadiseSpacing.cardGap),
                ParadiseSkeletonList(),
              ],
            )
          : ListView(
              padding: const EdgeInsetsDirectional.all(
                ParadiseSpacing.pagePadding,
              ),
              children: [
                // Dry-run preview: the one primary number is how
                // many orphaned photos there are, and how much
                // space they take.
                ParadiseStaggeredEntrance(
                  index: 0,
                  child: ParadiseHeroCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'عکس‌های اضافی',
                          style: ParadiseTypography.body(palette).copyWith(
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: ParadiseSpacing.sm),
                        Text(
                          // P-3: the bare "۰" reads as a lone dot —
                          // the unit word rides with the number, so
                          // zero reads as "۰ عکس", never as missing.
                          '${toFaDigits('${_orphans.length}')} عکس',
                          style: ParadiseTypography.display(
                            palette,
                          ).copyWith(color: Colors.white),
                        ),
                        const SizedBox(height: ParadiseSpacing.sm),
                        Text(
                          'روی گوشی ${toFaDigits('$_totalFiles')} عکس ذخیره شده است.',
                          style: ParadiseTypography.caption(
                            palette,
                          ).copyWith(color: Colors.white),
                        ),
                        Text(
                          _orphans.isEmpty
                              ? 'عکس اضافی نیست؛ همهٔ عکس‌ها به یک فایل ملکی وصل‌اند.'
                              : '${toFaDigits('${_orphans.length}')} عکس به هیچ فایلی وصل نیست (${_formatBytes(_orphanBytes)}).',
                          style: ParadiseTypography.caption(
                            palette,
                          ).copyWith(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: ParadiseSpacing.cardGap),
                // Retention policy (old R-045): how long a
                // property's photos are kept after its deal
                // completes. Off by default — no aged photos are
                // offered until the owner picks a number.
                const ParadiseSectionHeader(
                  title: 'نگهداری عکس‌های معامله‌های قدیمی',
                ),
                const SizedBox(height: ParadiseSpacing.sm),
                ParadiseCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'عکس‌های ملکی که معامله‌اش تکمیل شده، پس از این مدت برای حذف پیشنهاد می‌شوند. فقط عکس‌ها حذف می‌شوند؛ اطلاعات فایل، قیمت و سابقهٔ معامله همیشه می‌مانند.',
                        style: ParadiseTypography.body(palette),
                      ),
                      const SizedBox(height: ParadiseSpacing.md),
                      DropdownButtonFormField<int>(
                        value: _retentionDays,
                        decoration: const InputDecoration(
                          labelText: 'نگهداری عکس پس از تکمیل معامله',
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 0,
                            child: Text('خاموش'),
                          ),
                          DropdownMenuItem(
                            value: 30,
                            child: Text('۳۰ روز'),
                          ),
                          DropdownMenuItem(
                            value: 90,
                            child: Text('۹۰ روز'),
                          ),
                          DropdownMenuItem(
                            value: 180,
                            child: Text('۱۸۰ روز'),
                          ),
                          DropdownMenuItem(
                            value: 365,
                            child: Text('۳۶۵ روز'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value != null) _setRetention(value);
                        },
                      ),
                    ],
                  ),
                ),
                if (_agedPhotos.isNotEmpty) ...[
                  const SizedBox(height: ParadiseSpacing.cardGap),
                  const ParadiseSectionHeader(
                    title: 'عکس‌های معامله‌های قدیمی',
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  Text(
                    '${toFaDigits('${_agedPhotos.length}')} عکس از معامله‌هایی که بیش از ${toFaDigits('$_retentionDays')} روز پیش تکمیل شده‌اند (${_formatBytes(_agedBytes)}).',
                    style: ParadiseTypography.body(palette),
                  ),
                  const SizedBox(height: ParadiseSpacing.sm),
                  for (var i = 0; i < _agedPhotos.take(20).length; i++)
                    Builder(
                      builder: (context) {
                        final property =
                            _propertiesById[_agedPhotos[i].propertyId];
                        final title = property == null
                            ? ''
                            : property.title.isEmpty
                                ? 'فایل ${toFaDigits(property.code)}'
                                : property.title;
                        return ParadiseStaggeredEntrance(
                          index: i > 8 ? 8 : i,
                          child: Padding(
                            padding: const EdgeInsetsDirectional.only(
                              bottom: ParadiseSpacing.sm,
                            ),
                            child: ParadiseCard(
                              child: Row(
                                children: [
                                  const ParadiseIconTile(
                                    icon: Icons.image_outlined,
                                    tone: ParadiseTileTone.neutral,
                                  ),
                                  const SizedBox(width: ParadiseSpacing.md),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          title,
                                          style: ParadiseTypography.body(
                                            palette,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        Text(
                                          _agedPhotos[i]
                                              .photoPath
                                              .split('/')
                                              .last
                                              .split('\\')
                                              .last,
                                          style: ParadiseTypography.caption(
                                            palette,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textDirection: TextDirection.ltr,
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
                  if (_agedPhotos.length > 20)
                    Text(
                      'و ${toFaDigits('${_agedPhotos.length - 20}')} عکس دیگر…',
                      style: ParadiseTypography.caption(palette),
                    ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadiseButton(
                    label: 'حذف عکس‌های قدیمی',
                    icon: Icons.delete_outline,
                    variant: ParadiseButtonVariant.danger,
                    fullWidth: true,
                    loading: _deletingAged,
                    onPressed: _deletingAged ? null : _deleteAged,
                  ),
                ],
                if (_orphans.isNotEmpty) ...[
                  const SizedBox(height: ParadiseSpacing.cardGap),
                  const ParadiseSectionHeader(title: 'عکس‌های اضافی'),
                  const SizedBox(height: ParadiseSpacing.sm),
                  for (var i = 0; i < _orphans.take(20).length; i++)
                    ParadiseStaggeredEntrance(
                      index: i > 8 ? 8 : i,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          bottom: ParadiseSpacing.sm,
                        ),
                        child: ParadiseCard(
                          child: Row(
                            children: [
                              const ParadiseIconTile(
                                icon: Icons.image_outlined,
                                tone: ParadiseTileTone.neutral,
                              ),
                              const SizedBox(width: ParadiseSpacing.md),
                              Expanded(
                                child: Text(
                                  _orphans[i].split('/').last.split('\\').last,
                                  style: ParadiseTypography.caption(palette),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textDirection: TextDirection.ltr,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_orphans.length > 20)
                    Text(
                      'و ${toFaDigits('${_orphans.length - 20}')} عکس دیگر…',
                      style: ParadiseTypography.caption(palette),
                    ),
                  const SizedBox(height: ParadiseSpacing.md),
                  // Step two of the confirm happens inside
                  // [_deleteOrphans] (the dialog above); the
                  // button itself only starts the flow.
                  ParadiseButton(
                    label: 'حذف عکس‌های اضافی',
                    icon: Icons.delete_outline,
                    variant: ParadiseButtonVariant.danger,
                    fullWidth: true,
                    loading: _deleting,
                    onPressed: _deleting ? null : _deleteOrphans,
                  ),
                ],
                if (_result != null) ...[
                  const SizedBox(height: ParadiseSpacing.md),
                  Text(
                    _result!,
                    style: ParadiseTypography.body(palette),
                  ),
                ],
              ],
            ),
    );
  }
}
