// Property photo upload (R-017, old R-040, D-030).
//
// Photos picked on the phone are stored on the device first and
// upload to the private Supabase Storage bucket `property-photos`
// when the device is online (old R-040: a photo added offline stays
// on the phone and uploads when back online). The upload never goes
// through a public Storage policy and never uses the service key in
// the app: it calls the `photo-upload` Edge Function with the anon
// key, which validates the image (JPEG/PNG/WebP by magic bytes,
// max 5 MB) and writes it with the service_role key (D-012).
//
// The queue is durable in SharedPreferences under
// [PhotoUploadQueue.storageKey], following the PersistentOutbox
// pattern (D-019): a photo queued offline survives a restart and
// an in-place upgrade. An entry leaves the queue only after the
// function confirms the upload and the property row records the
// storage reference; a failure stays queued for a later retry.
//
// Queue entries are keyed by the property's STABLE SYNC UUID
// (syncUuidForLocalId, R-340), never by the local id: the first
// sync pull rewrites a locally created file's id from 'prop-...'
// to that uuid, and an entry keyed by the old local id could no
// longer find its file, so the uploaded reference was silently
// dropped. The same document also holds the uploaded-photo
// registry (property uuid + local path -> storage reference):
// editing a file re-queues only photos with no registry entry,
// so already-uploaded photos never upload twice (R-340). Local
// photo paths are unique per pick and never mutated in place
// (properties_page copies each pick to a timestamped file), so
// the path identifies the photo content on this device.
// Every mutation goes through the serial awaited writer (F-09,
// [SerialPrefsWriter] in persistent_outbox.dart): the write is
// durable before the mutation's Future completes, and the drain
// awaits each removal.
//
// A stored photo is referenced as `property-photos/<property uuid>/
// <file uuid>.<ext>` (bucket + object path). The app keeps that
// reference in PropertyFile.photoUrls and resolves it to a
// short-lived signed URL for display through the `photo-url` Edge
// Function ([PhotoService.signedUrl], cached in memory for the
// session). The reference itself never expires; only the signed
// display URL does, and it is re-resolved on the next view.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/shared_preferences_store.dart';

import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_compression.dart';
import 'package:paradise/sync/photo_metadata.dart';
import 'package:paradise/sync/sync_payloads.dart';

/// One photo waiting to upload: its property and its local file.
/// [propertyId] is the property's stable sync uuid (R-340), so the
/// entry still finds its file after a sync pull rewrites the
/// file's local id to that uuid.
class PendingPhotoUpload {
  const PendingPhotoUpload({
    required this.propertyId,
    required this.localPath,
  });

  final String propertyId;
  final String localPath;

  Map<String, dynamic> toJson() {
    return {'propertyId': propertyId, 'localPath': localPath};
  }

  factory PendingPhotoUpload.fromJson(Map<String, dynamic> json) {
    return PendingPhotoUpload(
      propertyId: json['propertyId'] as String? ?? '',
      localPath: json['localPath'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PendingPhotoUpload &&
        other.propertyId == propertyId &&
        other.localPath == localPath;
  }

  @override
  int get hashCode => Object.hash(propertyId, localPath);
}

/// One photo already uploaded from this device (R-340): the
/// property's stable sync uuid, the local file it came from, and
/// the storage reference the upload returned. The registry lives
/// in the same durable document as the queue, so it survives a
/// restart and an in-place upgrade, and the single data wipe
/// clears it together with the queue (same storage key).
class UploadedPhoto {
  const UploadedPhoto({
    required this.propertyId,
    required this.localPath,
    required this.ref,
  });

  final String propertyId;
  final String localPath;
  final String ref;

  Map<String, dynamic> toJson() {
    return {'propertyId': propertyId, 'localPath': localPath, 'ref': ref};
  }

  factory UploadedPhoto.fromJson(Map<String, dynamic> json) {
    return UploadedPhoto(
      propertyId: json['propertyId'] as String? ?? '',
      localPath: json['localPath'] as String? ?? '',
      ref: json['ref'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return other is UploadedPhoto &&
        other.propertyId == propertyId &&
        other.localPath == localPath &&
        other.ref == ref;
  }

  @override
  int get hashCode => Object.hash(propertyId, localPath, ref);
}

/// The durable photo upload queue. Follows the PersistentOutbox
/// pattern: one JSON string in SharedPreferences, loaded once in
/// main(), in-memory until then. Every mutation goes through the
/// serial awaited writer (F-09, see [SerialPrefsWriter]): the
/// Future a mutation returns completes only after its snapshot is
/// durably written, and a failure is logged and recorded in
/// [lastSaveError], never swallowed.
class PhotoUploadQueue {
  PhotoUploadQueue({SharedPreferences? prefs})
      : _prefs = prefs,
        _writer = SerialPrefsWriter(prefs: prefs, key: storageKey) {
    _load();
  }

  static const String storageKey = 'photo_upload_queue_v1';

  static const int storageVersion = 1;

  static PhotoUploadQueue? _instance;

  static PhotoUploadQueue get instance => _instance ??= PhotoUploadQueue();

  static Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _instance = PhotoUploadQueue(prefs: prefs);
  }

  /// Test-only: drops the shared instance, mirroring
  /// PersistentOutbox.resetForTest, so entries queued by earlier
  /// tests in the same file cannot leak into later ones.
  @visibleForTesting
  static void resetForTest() {
    _instance = null;
  }

  /// Empties the shared queue for the full data wipe (and the
  /// corrupt-PIN reset): pending uploads AND the uploaded-photo
  /// registry are dropped in place — long-lived holders such as
  /// the sync coordinator keep this exact instance — any
  /// queued-but-unwritten snapshot is discarded, and the returned
  /// Future completes once a write already in flight has landed.
  /// The caller removes [storageKey] from SharedPreferences AFTER
  /// awaiting this, so no stale snapshot can rewrite the queue
  /// behind the wipe. Without this, a wiped photo stayed queued
  /// in memory and re-uploaded after re-registration.
  static Future<void> clearInstanceForWipe() async {
    final instance = _instance;
    if (instance == null) {
      return;
    }
    await instance.clearForWipe();
  }

  /// Instance form of [clearInstanceForWipe].
  Future<void> clearForWipe() async {
    _wipeInProgress = true;
    _explicitlyRemoved.addAll(_pending);
    _pending.clear();
    _uploaded.clear();
    _removedRefs.clear();
    _removedPaths.clear();
    _repointedFrom.clear();
    _writer.discardQueued();
    await _saveChain;
    await _writer.flush();
  }

  final SharedPreferences? _prefs;

  /// The serial writer for this queue (F-09).
  final SerialPrefsWriter _writer;

  /// The last save failure, if any (see [SerialPrefsWriter]).
  String? get lastSaveError => _writer.lastError;

  /// Completes when every write started so far is durable
  /// (including merge-on-save passes still in the save chain).
  Future<void> flush() async {
    await _saveChain;
    await _writer.flush();
  }

  bool _recoveredFromCorruption = false;
  bool _unknownStoredVersion = false;

  /// True when the stored queue is a version this build does
  /// not understand (quarantined; saves refuse to overwrite).
  bool get unknownStoredVersion => _unknownStoredVersion;

  /// True when the stored queue document (or one row in it)
  /// could not be read, so queued uploads may have been lost
  /// (audit F-16). The sync coordinator rebuilds the queue
  /// from the properties' local photo paths and then clears
  /// this via [clearRecoveredFromCorruption].
  bool get recoveredFromCorruption => _recoveredFromCorruption;

  void clearRecoveredFromCorruption() {
    _recoveredFromCorruption = false;
  }

  /// Pending entries explicitly removed in this isolate: the
  /// cross-isolate merge-on-save must not resurrect them.
  final Set<PendingPhotoUpload> _explicitlyRemoved = {};
  bool _wipeInProgress = false;

  /// Last stored document already merged (R-365 unchanged-skip).
  String? _lastMergedRaw;

  final List<PendingPhotoUpload> _pending = [];

  List<PendingPhotoUpload> get pending => List.unmodifiable(_pending);

  int get pendingCount => _pending.length;

  /// Photos already uploaded from this device (R-340). Read by
  /// [enqueueForProperty] (skip what is uploaded) and by the
  /// drain (re-register a known reference without re-uploading).
  final List<UploadedPhoto> _uploaded = [];

  /// Storage references the owner removed (audit F-30):
  /// tombstones so the drain can never re-register a removed
  /// photo and resurrect it on the other device/share link.
  /// Persisted with the queue; cleared only by the full wipe.
  final Set<String> _removedRefs = {};

  /// True when [ref] was removed by the owner on this device.
  bool isRemovedRef(String ref) => _removedRefs.contains(ref);

  /// Removed references awaiting/with completed object
  /// cleanup (test/diagnostic view).
  Set<String> get removedRefs => Set.unmodifiable(_removedRefs);

  /// `propertyUuid|localPath` pairs the owner removed
  /// (F-30): after the registry row goes, the path alone
  /// must still not re-queue on the next edit.
  final Set<String> _removedPaths = {};

  /// Legacy paths the folder migration repointed away from
  /// (F-30): the cross-isolate merge must not resurrect
  /// queue/registry rows naming the deleted legacy files.
  final Set<String> _repointedFrom = {};

  List<UploadedPhoto> get uploaded => List.unmodifiable(_uploaded);

  void _load() {
    final prefs = _prefs;
    if (prefs == null) return;
    try {
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        _recoveredFromCorruption = true;
        return;
      }
      if (decoded['version'] != storageVersion) {
        // F-43: unknown queue version is quarantined verbatim,
        // never silently dropped or overwritten by this build.
        _unknownStoredVersion = true;
        _recoveredFromCorruption = true;
        final quarantineKey = '${storageKey}_quarantine';
        if (prefs.getString(quarantineKey) != raw) {
          prefs.setString(quarantineKey, raw);
        }
        return;
      }
      final items = decoded['items'];
      if (items is! List) {
        _recoveredFromCorruption = true;
        return;
      }
      for (final item in items) {
        if (item is! Map<String, dynamic>) {
          _recoveredFromCorruption = true;
          continue;
        }
        try {
          final stored = PendingPhotoUpload.fromJson(item);
          // R-340: entries written by older builds carry the
          // local id ('prop-...'); normalize to the stable sync
          // uuid on load so they survive the pull id rewrite.
          final pending = PendingPhotoUpload(
            propertyId: syncUuidForLocalId(stored.propertyId),
            localPath: stored.localPath,
          );
          if (stored.propertyId.isNotEmpty &&
              pending.localPath.isNotEmpty &&
              !_pending.contains(pending)) {
            _pending.add(pending);
          }
        } catch (_) {
          _recoveredFromCorruption = true;
          continue;
        }
      }
      // The uploaded registry (R-340). Absent in documents written
      // by older builds: those photos simply upload once more on
      // the next edit and are registered from then on.
      final uploadedItems = decoded['uploaded'];
      if (uploadedItems is List) {
        for (final item in uploadedItems) {
          if (item is! Map<String, dynamic>) continue;
          try {
            final stored = UploadedPhoto.fromJson(item);
            final uploaded = UploadedPhoto(
              propertyId: syncUuidForLocalId(stored.propertyId),
              localPath: stored.localPath,
              ref: stored.ref,
            );
            if (stored.propertyId.isNotEmpty &&
                uploaded.localPath.isNotEmpty &&
                uploaded.ref.isNotEmpty &&
                !_uploaded.contains(uploaded)) {
              _uploaded.add(uploaded);
            }
          } catch (_) {
            continue;
          }
        }
      }
      final removedItems = decoded['removedRefs'];
      if (removedItems is List) {
        for (final item in removedItems) {
          if (item is String && item.isNotEmpty) _removedRefs.add(item);
        }
      }
      for (final key in ['removedPaths', 'repointedFrom']) {
        final items = decoded[key];
        if (items is List) {
          for (final item in items) {
            if (item is String && item.isNotEmpty) {
              (key == 'removedPaths' ? _removedPaths : _repointedFrom)
                  .add(item);
            }
          }
        }
      }
      _pending.removeWhere(
        (p) =>
            _removedPaths.contains('${p.propertyId}|${p.localPath}') ||
            _repointedFrom.contains(p.localPath),
      );
      for (final key in ['removedPaths', 'repointedFrom']) {
        final items = decoded[key];
        if (items is List) {
          for (final item in items) {
            if (item is String && item.isNotEmpty) {
              (key == 'removedPaths' ? _removedPaths : _repointedFrom)
                  .add(item);
            }
          }
        }
      }
    } catch (_) {
      _recoveredFromCorruption = true;
      return;
    }
  }

  /// Encodes the whole queue as one JSON string (F-09): the
  /// snapshot the serial writer persists.
  String _encode() {
    return jsonEncode({
      'version': storageVersion,
      'items': _pending.map((p) => p.toJson()).toList(),
      'uploaded': _uploaded.map((p) => p.toJson()).toList(),
      'removedRefs': _removedRefs.toList(),
      'removedPaths': _removedPaths.toList(),
      'repointedFrom': _repointedFrom.toList(),
    });
  }

  Future<void> _saveChain = Future.value();

  /// Persists the current queue through the serial writer
  /// (F-09), merging the stored document first (audit F-15):
  /// entries queued by the other isolate are preserved,
  /// explicitly removed entries stay removed, and the
  /// uploaded registry unions. Residual: simultaneous writes
  /// from both isolates can still interleave at the platform
  /// store; the corruption/rebuild pass heals a lost entry.
  int _saveGeneration = 0;
  Future<void>? _saveScheduled;

  Future<void> _save() {
    // Coalesced (R-365): a burst of mutations (parity rebuild
    // upserting every record, upload confirming entry by entry)
    // schedules ONE merge+encode+write of the latest state,
    // not one whole-queue save per mutation. A mutation that
    // lands while a save runs bumps the generation and the
    // loop runs once more with the newest state. Serialised
    // as before: merge-then-encode never interleaves.
    _saveGeneration++;
    final scheduled = _saveScheduled;
    if (scheduled != null) return scheduled;
    final run = _saveChain.then((_) async {
      var generation = _saveGeneration;
      while (true) {
        await _mergeStoredBeforeSave();
        if (_unknownStoredVersion && !_wipeInProgress) return;
        final snapshot = _encode();
        _lastMergedRaw = snapshot;
        await _writer.save(snapshot);
        if (_saveGeneration == generation) return;
        generation = _saveGeneration;
      }
    });
    _saveChain = run.catchError((_) {});
    _saveScheduled = run.whenComplete(() => _saveScheduled = null);
    return run;
  }

  Future<void> _mergeStoredBeforeSave() async {
    final prefs = _prefs;
    if (prefs == null || _wipeInProgress) return;
    try {
      await JsonStore.reloadCoalesced(prefs);
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return;
      // R-365: unchanged stored document = nothing new to merge;
      // decoding the whole queue on every save was O(queue) per
      // mutation (O(n^2) across a parity rebuild).
      if (raw == _lastMergedRaw) return;
      _lastMergedRaw = raw;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['version'] != storageVersion) {
        _unknownStoredVersion = true;
        final quarantineKey = '${storageKey}_quarantine';
        if (prefs.getString(quarantineKey) != raw) {
          await prefs.setString(quarantineKey, raw);
        }
        return;
      }
      final items = decoded['items'];
      if (items is List) {
        for (final item in items) {
          if (item is! Map<String, dynamic>) continue;
          final stored = PendingPhotoUpload.fromJson(item);
          final pending = PendingPhotoUpload(
            propertyId: syncUuidForLocalId(stored.propertyId),
            localPath: stored.localPath,
          );
          if (stored.propertyId.isEmpty || pending.localPath.isEmpty) {
            continue;
          }
          if (_explicitlyRemoved.contains(pending)) continue;
          if (_removedPaths
              .contains('${pending.propertyId}|${pending.localPath}')) {
            continue;
          }
          if (_repointedFrom.contains(pending.localPath)) continue;
          if (!_pending.contains(pending)) _pending.add(pending);
        }
      }
      final removedItems = decoded['removedRefs'];
      if (removedItems is List) {
        for (final item in removedItems) {
          if (item is String && item.isNotEmpty) _removedRefs.add(item);
        }
      }
      for (final key in ['removedPaths', 'repointedFrom']) {
        final items = decoded[key];
        if (items is List) {
          for (final item in items) {
            if (item is String && item.isNotEmpty) {
              (key == 'removedPaths' ? _removedPaths : _repointedFrom)
                  .add(item);
            }
          }
        }
      }
      _pending.removeWhere(
        (p) =>
            _removedPaths.contains('${p.propertyId}|${p.localPath}') ||
            _repointedFrom.contains(p.localPath),
      );
      // A tombstone from the other isolate also drops the
      // local registry/pending rows it names (F-30).
      _uploaded.removeWhere((u) => _removedRefs.contains(u.ref));
      final uploadedItems = decoded['uploaded'];
      if (uploadedItems is List) {
        for (final item in uploadedItems) {
          if (item is! Map<String, dynamic>) continue;
          final stored = UploadedPhoto.fromJson(item);
          final uploaded = UploadedPhoto(
            propertyId: syncUuidForLocalId(stored.propertyId),
            localPath: stored.localPath,
            ref: stored.ref,
          );
          if (uploaded.ref.isEmpty || _removedRefs.contains(uploaded.ref)) {
            continue;
          }
          if (_repointedFrom.contains(uploaded.localPath)) continue;
          if (!_uploaded.any((u) =>
              u.propertyId == uploaded.propertyId &&
              u.localPath == uploaded.localPath)) {
            _uploaded.add(uploaded);
          }
        }
      }
    } catch (_) {
      // Merge failure never loses the in-memory queue.
    }
  }

  /// Queues a local photo for upload. A duplicate (same property
  /// and path) is ignored. The property is keyed by its stable
  /// sync uuid (R-340), whichever id form the caller passes. The
  /// returned Future completes only after the queue is durably
  /// written.
  Future<void> enqueue(String propertyId, String localPath) {
    final pending = PendingPhotoUpload(
      propertyId: syncUuidForLocalId(propertyId),
      localPath: localPath,
    );
    if (_removedPaths.contains('${pending.propertyId}|$localPath')) {
      return Future.value();
    }
    _explicitlyRemoved.remove(pending);
    if (_pending.contains(pending)) {
      return Future.value();
    }
    _pending.add(pending);
    return _save();
  }

  /// The storage reference this device already uploaded for
  /// [localPath] of [propertyId] (either id form), or null when
  /// the photo has not uploaded yet (R-340).
  String? uploadedRefFor(String propertyId, String localPath) {
    final uuid = syncUuidForLocalId(propertyId);
    for (final photo in _uploaded) {
      if (photo.propertyId == uuid && photo.localPath == localPath) {
        return photo.ref;
      }
    }
    return null;
  }

  /// Records a confirmed upload in the registry (R-340), durably,
  /// before the drain registers the reference on the property
  /// row: a kill between the upload and the registration then
  /// re-registers the known reference on the next drain instead
  /// of uploading a duplicate object. The pending entry itself
  /// stays queued until the reference is on the row.
  Future<void> recordUploaded(PendingPhotoUpload pending, String ref) {
    final uploaded = UploadedPhoto(
      propertyId: syncUuidForLocalId(pending.propertyId),
      localPath: pending.localPath,
      ref: ref,
    );
    _uploaded.removeWhere(
      (p) =>
          p.propertyId == uploaded.propertyId &&
          p.localPath == uploaded.localPath,
    );
    _uploaded.add(uploaded);
    return _save();
  }

  /// Queues every local photo of a property that still needs the
  /// drain (R-340): a photo whose uploaded reference is already
  /// recorded on the file is skipped, so editing a file never
  /// re-uploads its photos. A photo with a known reference that
  /// is missing from the file (a pull overwrote photoUrls with an
  /// older server copy) is queued again, and the drain
  /// re-registers the known reference without uploading.
  Future<void> enqueueForProperty(PropertyFile file) async {
    for (final path in file.photoPaths) {
      final ref = uploadedRefFor(file.id, path);
      if (ref != null && _removedRefs.contains(ref)) continue;
      if (ref != null && file.photoUrls.contains(ref)) continue;
      await enqueue(file.id, path);
    }
  }

  /// Records that the owner removed one photo (audit F-30):
  /// its pending entry and registry row go, and its storage
  /// reference (when known) is tombstoned durably, so no
  /// later drain, edit re-queue or cross-isolate merge can
  /// resurrect it. Returns the tombstoned reference, if any,
  /// so the caller can delete the object (photo-delete) and
  /// drop the reference from the property row.
  Future<String?> markPhotoRemoved({
    required String propertyId,
    required String localPath,
  }) async {
    final uuid = syncUuidForLocalId(propertyId);
    final ref = uploadedRefFor(uuid, localPath);
    final pending = PendingPhotoUpload(propertyId: uuid, localPath: localPath);
    _explicitlyRemoved.add(pending);
    _pending.remove(pending);
    _uploaded.removeWhere(
      (u) => u.propertyId == uuid && u.localPath == localPath,
    );
    if (ref != null) _removedRefs.add(ref);
    _removedPaths.add('$uuid|$localPath');
    await _save();
    return ref;
  }

  /// Tombstones a reference directly (the property row named
  /// it but this device has no local file for it — a photo
  /// uploaded from the other device and removed here).
  Future<void> markRefRemoved(String ref) async {
    _removedRefs.add(ref);
    _uploaded.removeWhere((u) => u.ref == ref);
    await _save();
  }

  /// Repoints queue + registry local paths after the legacy
  /// folder migration moved the files (audit F-30): without
  /// this, pending uploads pointed at deleted legacy files.
  Future<void> repointPaths(Map<String, String> mapping) async {
    if (mapping.isEmpty) return;
    _repointedFrom.addAll(mapping.keys);
    var changed = true;
    for (var i = 0; i < _pending.length; i++) {
      final next = mapping[_pending[i].localPath];
      if (next != null) {
        _pending[i] = PendingPhotoUpload(
          propertyId: _pending[i].propertyId,
          localPath: next,
        );
        changed = true;
      }
    }
    for (var i = 0; i < _uploaded.length; i++) {
      final next = mapping[_uploaded[i].localPath];
      if (next != null) {
        _uploaded[i] = UploadedPhoto(
          propertyId: _uploaded[i].propertyId,
          localPath: next,
          ref: _uploaded[i].ref,
        );
        changed = true;
      }
    }
    // Dedupe after remapping (two legacy names, one file).
    final seenPending = <PendingPhotoUpload>{};
    _pending.retainWhere(seenPending.add);
    final seenUploaded = <String>{};
    _uploaded.retainWhere(
      (u) => seenUploaded.add('${u.propertyId}|${u.localPath}'),
    );
    if (changed) await _save();
  }

  /// Removes an entry from the queue. The returned Future
  /// completes only after the removal is durably written — the
  /// photo drain awaits it, so an uploaded photo is never
  /// re-uploaded after a kill in the gap.
  Future<void> remove(PendingPhotoUpload pending) {
    _explicitlyRemoved.add(pending);
    _pending.remove(pending);
    return _save();
  }
}

/// What one drain run did, for tests and for the sync log.
class PhotoDrainResult {
  const PhotoDrainResult({
    this.uploaded = 0,
    this.failed = 0,
    this.dropped = 0,
  });

  final int uploaded;
  final int failed;

  /// Entries finished terminally without uploading (F-30):
  /// the property was deleted or the photo was removed, so
  /// the entry leaves the queue instead of failing forever.
  final int dropped;
}

/// Uploads queued property photos through the `photo-upload` Edge
/// Function and resolves storage references to signed display URLs
/// through the `photo-url` Edge Function.
class PhotoService {
  PhotoService({
    EdgeFunctionInvoker? invoke,
    Future<List<int>> Function(String path)? readBytes,
    DateTime Function()? now,
  })  : _invoke = invoke ?? invokeEdgeFunction,
        _readBytes = readBytes ?? ((path) => File(path).readAsBytes()),
        _now = now ?? DateTime.now;

  final EdgeFunctionInvoker _invoke;
  final Future<List<int>> Function(String path) _readBytes;
  final DateTime Function() _now;

  /// How long a signed URL is reused (audit F-30): the server
  /// signs for one hour; the cache expires at 50 minutes so a
  /// long session never serves a dead URL.
  static const Duration signedUrlCacheTtl = Duration(minutes: 50);

  /// Signed display URLs with their cache expiry.
  final Map<String, ({String url, DateTime expiresAt})> _signedUrlCache = {};

  /// Tombstones whose object cleanup already succeeded this
  /// launch, so the drain does not re-delete them forever.
  /// The tombstone itself stays durable in the queue.
  final Set<String> _cleanedRemovedRefs = {};

  /// The shared photo service (one in-memory signed-URL cache).
  static final PhotoService instance = PhotoService();

  /// Drops every cached signed URL. The full data wipe calls
  /// this: a cached URL for a deleted photo would otherwise keep
  /// resolving (until it expires) for a record that no longer
  /// exists.
  void clearSignedUrlCache() {
    _signedUrlCache.clear();
    _cleanedRemovedRefs.clear();
  }

  /// True when [value] is a storage reference (bucket + object
  /// path), as opposed to a local file path or an http(s) URL.
  static bool isStorageReference(String value) {
    return value.startsWith('property-photos/');
  }

  /// Uploads one local photo for a property. Returns the storage
  /// reference (`property-photos/<property uuid>/<file uuid>.<ext>`)
  /// on success. Throws on validation failure, a missing file, or
  /// a server rejection — the caller keeps the photo queued. The
  /// property id is sent as its stable sync uuid, so the function
  /// can check the property exists on the server.
  Future<String> uploadPhoto({
    required String propertyId,
    required String localPath,
  }) async {
    final bytes = await _readBytes(localPath);
    if (!isSupportedImageBytes(bytes)) {
      throw Exception('Photo is not a supported image (JPEG/PNG/WebP)');
    }
    // Gentle compression (R-347) in the upload path, so photos
    // queued before this version compress too. Decoding a
    // camera photo is heavy, so it runs off the UI isolate;
    // any failure uploads the original bytes.
    var uploadBytes = bytes;
    var fileName = localPath.split('/').last;
    try {
      final compressed = await Isolate.run(() => compressPhotoBytes(bytes));
      if (compressed.reEncoded) {
        uploadBytes = compressed.bytes;
        // The server checks magic bytes against the extension:
        // a re-encoded photo is JPEG whatever it was picked as.
        final dot = fileName.lastIndexOf('.');
        fileName = '${dot > 0 ? fileName.substring(0, dot) : fileName}.jpg';
      }
    } catch (_) {
      // In doubt, upload the original.
    }
    // F-27: metadata (GPS EXIF above all) leaves before the
    // bytes leave the device — including small/transparent
    // photos compression deliberately does not re-encode.
    // The server strips again and stores only stripped bytes.
    uploadBytes = stripPhotoMetadata(uploadBytes);
    final result = await _invoke('photo-upload', {
      'property_id': syncUuidForLocalId(propertyId),
      'filename': fileName,
      'content_base64': base64Encode(uploadBytes),
    });
    final ref = result['ref'];
    if (ref is! String || ref.isEmpty) {
      throw Exception('photo-upload returned no storage reference');
    }
    return ref;
  }

  /// Resolves a storage reference to a short-lived signed URL for
  /// display. Results are cached in memory for the session. Throws
  /// when the function rejects the request.
  Future<String> signedUrl(String ref) async {
    final cached = _signedUrlCache[ref];
    if (cached != null && _now().isBefore(cached.expiresAt)) {
      return cached.url;
    }
    _signedUrlCache.remove(ref);
    final epoch = DataEpoch.capture();
    final result = await _invoke('photo-url', {'ref': ref});
    final url = result['url'];
    if (url is! String || url.isEmpty) {
      throw Exception('photo-url returned no URL');
    }
    // F-31: never re-cache a URL resolved across a wipe; the
    // wipe cleared this cache and the photo is gone.
    if (DataEpoch.isCurrent(epoch)) {
      _signedUrlCache[ref] = (
        url: url,
        expiresAt: _now().add(signedUrlCacheTtl),
      );
    }
    return url;
  }

  /// Deletes one orphaned photo object through the
  /// photo-delete Edge Function (F-27/F-30). The server
  /// refuses a photo still listed on its property, so this
  /// can only clean up after a removal. Throws on failure;
  /// callers keep the tombstone and retry on a later drain.
  Future<void> deletePhotoObject(String ref) async {
    await _invoke('photo-delete', {'ref': ref});
    _signedUrlCache.remove(ref);
  }

  /// Uploads every queued photo, oldest first. On success the
  /// property row records the storage reference (through the store,
  /// which also enqueues the property for sync) and the entry
  /// leaves the queue. On failure the entry stays queued for a
  /// later retry. Never throws.
  ///
  /// The file is matched by stable sync uuid (R-340), so an entry
  /// queued before the first pull still finds its file after the
  /// pull rewrote the file's local id to that uuid. A photo the
  /// registry already knows is never uploaded again: the drain
  /// only re-registers its reference. When the file cannot be
  /// found at all (deleted since queueing) the entry stays queued
  /// and counts as failed — the reference is never silently
  /// dropped, and the registry keeps later retries upload-free.
  Future<PhotoDrainResult> drainQueue({
    required PhotoUploadQueue queue,
    required Phase5Store store,
  }) async {
    var uploaded = 0;
    var failed = 0;
    var dropped = 0;
    final epoch = DataEpoch.capture();

    Future<bool> propertyExists(String propertyUuid) async {
      final files = await store.loadProperties();
      return files.any((f) => syncUuidForLocalId(f.id) == propertyUuid);
    }

    /// Deleted (not merely absent): a trash row names the
    /// property. Absent-without-trash can be a pull id
    /// rewrite or a restore in flight (R-340) and stays
    /// queued; deleted is terminal (F-30).
    Future<bool> propertyDeleted(String propertyUuid) async {
      if (await propertyExists(propertyUuid)) return false;
      final trash = await store.loadTrash();
      return trash.any(
        (t) =>
            t.kind == 'property' &&
            syncUuidForLocalId(t.entityId) == propertyUuid,
      );
    }

    // Terminal finish (F-30): the entry leaves the queue for
    // good and any uploaded object is cleaned up. A cleanup
    // failure keeps the tombstone (the object stays
    // unsignable server-side) but never wedges the queue.
    Future<void> dropTerminal(
      PendingPhotoUpload pending,
      String? ref,
    ) async {
      if (ref != null) {
        try {
          await deletePhotoObject(ref);
        } catch (_) {
          // Orphan cleanup retries via sync-ingest shrink /
          // trash purge; the tombstone keeps it unlisted.
        }
      }
      await queue.remove(pending);
      dropped++;
    }

    for (final pending in List.of(queue.pending)) {
      // F-14: a wipe began; stop draining the wiped queue. The
      // wipe clears the queue itself — entries left here are
      // not failures to retry.
      if (!DataEpoch.isCurrent(epoch)) break;
      try {
        var ref = queue.uploadedRefFor(pending.propertyId, pending.localPath);
        // F-30: a removed photo never re-registers.
        if (ref != null && queue.isRemovedRef(ref)) {
          await dropTerminal(pending, ref);
          continue;
        }
        // F-30: a queued entry whose property was deleted is
        // terminal, not a forever-failure. (The entry was
        // queued from this device, so a locally missing
        // property means deleted here or by a synced trash.)
        if (await propertyDeleted(pending.propertyId)) {
          await dropTerminal(pending, ref);
          continue;
        }
        if (ref == null) {
          ref = await uploadPhoto(
            propertyId: pending.propertyId,
            localPath: pending.localPath,
          );
          // F-14: the upload landed while a wipe began; do
          // not record/register it locally (see git history:
          // the server wipe removes the object).
          if (!DataEpoch.isCurrent(epoch)) break;
          // Removed or deleted while the upload was in flight:
          // clean the fresh object up instead of registering.
          if (queue.isRemovedRef(ref) ||
              await propertyDeleted(pending.propertyId)) {
            await dropTerminal(pending, ref);
            continue;
          }
          // R-340: registry write awaited before row update.
          await queue.recordUploaded(pending, ref);
        }
        if (!DataEpoch.isCurrent(epoch)) break;
        if (queue.isRemovedRef(ref)) {
          await dropTerminal(pending, ref);
          continue;
        }
        // Targeted registration on the CURRENT stored property
        // (audit F-15).
        final registered =
            await store.addPropertyPhotoUrl(pending.propertyId, ref);
        if (!registered) {
          if (await propertyDeleted(pending.propertyId)) {
            await dropTerminal(pending, ref);
          } else {
            failed++;
          }
          continue;
        }
        // F-09: removal awaited before reporting success.
        await queue.remove(pending);
        uploaded++;
      } catch (_) {
        failed++;
      }
    }
    // Tombstone object cleanup (F-30): refs removed while no
    // queue entry remained still get their objects deleted.
    // Best-effort per drain; the server refuses listed photos
    // and photo-url refuses unlisted ones meanwhile.
    for (final ref in queue.removedRefs) {
      if (!DataEpoch.isCurrent(epoch)) break;
      if (_cleanedRemovedRefs.contains(ref)) continue;
      try {
        await deletePhotoObject(ref);
        _cleanedRemovedRefs.add(ref);
      } catch (_) {
        // Retried next drain / by sync-ingest cleanup.
      }
    }
    return PhotoDrainResult(
      uploaded: uploaded,
      failed: failed,
      dropped: dropped,
    );
  }
}
