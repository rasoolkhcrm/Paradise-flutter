// Photo cleanup page (old R-013, R-014).
//
// Lists the photo files on disk that no property references
// (dry-run preview first), and deletes them only after a
// two-step confirmation. Photos of active listings, sold files
// and trashed files are all referenced, so they are never
// offered for deletion. Each file is deleted on its own: one
// failure never blocks the rest, and the page reports how many
// files were actually removed.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/storage/photo_cleanup.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';
import 'package:paradise/ui/widgets/paradise_widgets.dart';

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final properties = await widget.store.loadProperties();
    final referenced = properties.expand((p) => p.photoPaths);
    final dir = await getApplicationDocumentsDirectory();
    final photosDir = Directory('${dir.path}/paradise_photos');
    var files = <File>[];
    if (await photosDir.exists()) {
      files = await photosDir
          .list()
          .where((e) => e is File)
          .cast<File>()
          .toList();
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
    if (!mounted) return;
    setState(() {
      _orphans = orphans;
      _orphanBytes = bytes;
      _totalFiles = files.length;
      _loading = false;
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
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف عکس‌های اضافی؟'),
        content: Text(
          '${toFaDigits('${_orphans.length}')} عکس که به هیچ فایلی وصل نیستند حذف شوند؟ این کار برگشت‌پذیر نیست.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('حذف'),
          ),
        ],
      ),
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('پاک‌سازی عکس‌ها'),
        centerTitle: true,
      ),
      body: _loading
          ? const Center(child: ParadiseSkeletonList())
          : ListView(
              padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
              children: [
                ParadiseCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'روی گوشی ${toFaDigits('$_totalFiles')} عکس ذخیره شده است.',
                        style: ParadiseTypography.body(context.paradisePalette),
                      ),
                      const SizedBox(height: ParadiseSpacing.sm),
                      Text(
                        _orphans.isEmpty
                            ? 'عکس اضافی نیست؛ همهٔ عکس‌ها به یک فایل ملکی وصل‌اند.'
                            : '${toFaDigits('${_orphans.length}')} عکس به هیچ فایلی وصل نیست (${_formatBytes(_orphanBytes)}).',
                        style: ParadiseTypography.body(context.paradisePalette),
                      ),
                    ],
                  ),
                ),
                if (_orphans.isNotEmpty) ...[
                  const SizedBox(height: ParadiseSpacing.cardGap),
                  const ParadiseSectionHeader(title: 'عکس‌های اضافی'),
                  const SizedBox(height: ParadiseSpacing.sm),
                  for (final path in _orphans.take(20))
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: ParadiseSpacing.sm,
                      ),
                      child: Text(
                        path.split('/').last.split('\\').last,
                        style: ParadiseTypography.caption(
                          context.paradisePalette,
                        ),
                      ),
                    ),
                  if (_orphans.length > 20)
                    Text(
                      'و ${toFaDigits('${_orphans.length - 20}')} عکس دیگر…',
                      style: ParadiseTypography.caption(context.paradisePalette),
                    ),
                  const SizedBox(height: ParadiseSpacing.md),
                  ParadisePrimaryButton(
                    label: _deleting
                        ? 'در حال حذف…'
                        : 'حذف عکس‌های اضافی',
                    icon: Icons.delete_outline,
                    onPressed:
                        _deleting ? () {} : () => _deleteOrphans(),
                  ),
                ],
                if (_result != null) ...[
                  const SizedBox(height: ParadiseSpacing.md),
                  Text(_result!),
                ],
              ],
            ),
    );
  }
}
