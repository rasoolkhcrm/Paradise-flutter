// Legacy property-photo folder migration (R-357).
//
// Builds before the folder unification wrote picked photos into
// `paradise_photos` under the documents directory; the canonical
// folder is `paradise_photos` under the app-support directory
// (lib/storage/paradise_paths.dart). Batch 1 covered the legacy
// folder in place (display, cleanup, wipe); this migration
// physically moves the files into the canonical folder and
// repoints the property records, so one folder holds every
// photo. Both folders stay covered by the wipe and cleanup
// afterwards — the migration is a tidy-up, never a safety
// dependency.
//
// Safety rules (no data loss, idempotent):
// - Copy first, repoint records second, delete the legacy copy
//   last. A crash anywhere leaves at least one good copy, and
//   re-running finishes the job.
// - A name collision with DIFFERENT bytes never overwrites:
//   the migrated file gets a `-1`, `-2`, ... suffix. Identical
//   bytes (same length and content) deduplicate to one copy.
// - Unreferenced legacy files migrate too; the photo-cleanup
//   page offers orphans from the canonical folder as before.
// - Any failure leaves that file in place and is counted, never
//   thrown into startup.
library;

import 'dart:io';

import 'package:paradise/accounting/store_write_lock.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/storage/paradise_paths.dart';
import 'package:paradise/sync/photo_upload.dart';

/// What one migration run did, for tests and the startup log.
class PhotoMigrationResult {
  const PhotoMigrationResult({
    this.moved = 0,
    this.deduplicated = 0,
    this.failed = 0,
    this.recordsUpdated = 0,
  });

  /// Files copied into the canonical folder (new names included).
  final int moved;

  /// Legacy copies removed because identical bytes already
  /// existed in the canonical folder.
  final int deduplicated;

  /// Files left in the legacy folder after a failure; the next
  /// launch retries them.
  final int failed;

  /// Property records whose photoPaths were repointed.
  final int recordsUpdated;
}

String _fileName(String path) => path.split(RegExp(r'[/\\]')).last;

Future<bool> _sameBytes(File a, File b) async {
  final aLength = await a.length();
  if (aLength != await b.length()) return false;
  final aBytes = await a.readAsBytes();
  final bBytes = await b.readAsBytes();
  for (var i = 0; i < aBytes.length; i++) {
    if (aBytes[i] != bBytes[i]) return false;
  }
  return true;
}

/// A free target path for [name] in [dir]: the name itself, or
/// `stem-1.ext`, `stem-2.ext`, ... when taken by different bytes.
Future<File> _freeTarget(Directory dir, String name) async {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var i = 0;; i++) {
    final candidate = File(
      '${dir.path}/${i == 0 ? name : '$stem-$i$ext'}',
    );
    if (!await candidate.exists()) return candidate;
  }
}

/// Migrates every file of [legacy] into [canonical] and
/// repoints [store]'s property records. Injectable directories
/// for tests; production uses [migrateLegacyPhotosAtStartup].
Future<PhotoMigrationResult> migrateLegacyPhotos({
  required Directory canonical,
  required Directory legacy,
  required Phase5Store store,
  PhotoUploadQueue? queue,
}) async {
  if (canonical.path == legacy.path) {
    return const PhotoMigrationResult();
  }
  if (!await legacy.exists()) {
    return const PhotoMigrationResult();
  }
  var moved = 0;
  var deduplicated = 0;
  var failed = 0;
  // Legacy path -> canonical path, for repointing records.
  final mapping = <String, String>{};
  final copied = <File>[];
  try {
    await canonical.create(recursive: true);
    final entries = await legacy.list().toList();
    for (final entry in entries) {
      if (entry is! File) continue;
      try {
        final name = _fileName(entry.path);
        final sameName = File('${canonical.path}/$name');
        if (await sameName.exists() && await _sameBytes(entry, sameName)) {
          mapping[entry.path] = sameName.path;
          deduplicated++;
          continue;
        }
        final target = await _freeTarget(canonical, name);
        await entry.copy(target.path);
        mapping[entry.path] = target.path;
        copied.add(entry);
        moved++;
      } catch (_) {
        failed++;
      }
    }
  } catch (_) {
    return PhotoMigrationResult(failed: failed + 1);
  }
  if (mapping.isEmpty) {
    return PhotoMigrationResult(
      moved: moved,
      deduplicated: deduplicated,
      failed: failed,
    );
  }

  // Repoint records BEFORE deleting any legacy copy: until the
  // records name the canonical files, the legacy copies are the
  // ones the records can still find.
  var recordsUpdated = 0;
  var recordsSaved = false;
  try {
    recordsSaved = await StoreWriteLock.run(() async {
      final properties = await store.loadProperties();
      var changed = false;
      for (var i = 0; i < properties.length; i++) {
        final paths = properties[i].photoPaths;
        if (!paths.any(mapping.containsKey)) continue;
        properties[i] = properties[i].copyWith(
          photoPaths: [
            for (final path in paths) mapping[path] ?? path,
          ],
        );
        changed = true;
        recordsUpdated++;
      }
      // Trash snapshots name local photo paths too (F-30):
      // repoint them so a restore finds the moved files.
      final trash = await store.loadTrash();
      var trashChanged = false;
      for (var i = 0; i < trash.length; i++) {
        final data = trash[i].data;
        final paths = data['photoPaths'];
        if (paths is! List) continue;
        final next = [
          for (final path in paths)
            if (path is String) mapping[path] ?? path,
        ];
        if (next.toString() != paths.toString()) {
          trash[i] = TrashRecord(
            id: trash[i].id,
            kind: trash[i].kind,
            entityId: trash[i].entityId,
            data: {...data, 'photoPaths': next},
            deletedAtMillis: trash[i].deletedAtMillis,
            reason: trash[i].reason,
          );
          trashChanged = true;
        }
      }
      if (trashChanged) {
        await store.saveTrash(trash, mergeConcurrent: true);
      }
      if (!changed) return true;
      return store.saveProperties(properties, mergeConcurrent: true);
    });
    // Queue + registry paths (F-30): pending uploads must
    // point at the moved files, not the deleted legacy ones.
    await (queue ?? PhotoUploadQueue.instance).repointPaths(mapping);
  } catch (_) {
    recordsSaved = false;
  }
  if (!recordsSaved) {
    // Records still point at the legacy files, which are all
    // still there; the canonical copies are harmless duplicates
    // the next run deduplicates.
    return PhotoMigrationResult(
      moved: moved,
      deduplicated: deduplicated,
      failed: failed + 1,
      recordsUpdated: 0,
    );
  }

  // Records repointed: the legacy copies (moved and
  // deduplicated alike) can go. A delete failure only leaves a
  // duplicate the next run removes; it is not data loss.
  for (final entry in mapping.keys) {
    try {
      await File(entry).delete();
    } catch (_) {
      failed++;
    }
  }
  return PhotoMigrationResult(
    moved: moved,
    deduplicated: deduplicated,
    failed: failed,
    recordsUpdated: recordsUpdated,
  );
}

/// Startup entry: resolves the real folders and migrates.
/// Best-effort and never throws — a failure retries next launch
/// and both folders stay wipe/cleanup-covered meanwhile.
Future<void> migrateLegacyPhotosAtStartup(Phase5Store store) async {
  try {
    await migrateLegacyPhotos(
      canonical: await paradisePhotosDirectory(),
      legacy: await paradiseLegacyPhotosDirectory(),
      store: store,
    );
  } catch (_) {
    // Retried at the next launch; nothing is lost meanwhile.
  }
}
