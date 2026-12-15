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

import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_compression.dart';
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

  final List<PendingPhotoUpload> _pending = [];

  List<PendingPhotoUpload> get pending => List.unmodifiable(_pending);

  int get pendingCount => _pending.length;

  /// Photos already uploaded from this device (R-340). Read by
  /// [enqueueForProperty] (skip what is uploaded) and by the
  /// drain (re-register a known reference without re-uploading).
  final List<UploadedPhoto> _uploaded = [];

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
        _recoveredFromCorruption = true;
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
  Future<void> _save() {
    final run = _saveChain.then((_) async {
      await _mergeStoredBeforeSave();
      await _writer.save(_encode());
    });
    _saveChain = run.catchError((_) {});
    return run;
  }

  Future<void> _mergeStoredBeforeSave() async {
    final prefs = _prefs;
    if (prefs == null || _wipeInProgress) return;
    try {
      await prefs.reload();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != storageVersion) {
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
          if (!_pending.contains(pending)) _pending.add(pending);
        }
      }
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
          if (uploaded.ref.isEmpty) continue;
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
      if (ref != null && file.photoUrls.contains(ref)) continue;
      await enqueue(file.id, path);
    }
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
  const PhotoDrainResult({this.uploaded = 0, this.failed = 0});

  final int uploaded;
  final int failed;
}

/// Uploads queued property photos through the `photo-upload` Edge
/// Function and resolves storage references to signed display URLs
/// through the `photo-url` Edge Function.
class PhotoService {
  PhotoService({
    EdgeFunctionInvoker? invoke,
    Future<List<int>> Function(String path)? readBytes,
  })  : _invoke = invoke ?? invokeEdgeFunction,
        _readBytes = readBytes ?? ((path) => File(path).readAsBytes());

  final EdgeFunctionInvoker _invoke;
  final Future<List<int>> Function(String path) _readBytes;

  /// Signed display URLs, cached in memory for the session. A
  /// signed URL lives about an hour; the cache is per launch, so a
  /// stale entry is re-resolved on the next launch at the latest.
  final Map<String, String> _signedUrlCache = {};

  /// The shared photo service (one in-memory signed-URL cache).
  static final PhotoService instance = PhotoService();

  /// Drops every cached signed URL. The full data wipe calls
  /// this: a cached URL for a deleted photo would otherwise keep
  /// resolving (until it expires) for a record that no longer
  /// exists.
  void clearSignedUrlCache() {
    _signedUrlCache.clear();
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
    if (cached != null) return cached;
    final epoch = DataEpoch.capture();
    final result = await _invoke('photo-url', {'ref': ref});
    final url = result['url'];
    if (url is! String || url.isEmpty) {
      throw Exception('photo-url returned no URL');
    }
    // F-31: never re-cache a URL resolved across a wipe; the
    // wipe cleared this cache and the photo is gone.
    if (DataEpoch.isCurrent(epoch)) {
      _signedUrlCache[ref] = url;
    }
    return url;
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
    final epoch = DataEpoch.capture();
    for (final pending in List.of(queue.pending)) {
      // F-14: a wipe began; stop draining the wiped queue. The
      // wipe clears the queue itself — entries left here are
      // not failures to retry.
      if (!DataEpoch.isCurrent(epoch)) break;
      try {
        var ref = queue.uploadedRefFor(pending.propertyId, pending.localPath);
        if (ref == null) {
          ref = await uploadPhoto(
            propertyId: pending.propertyId,
            localPath: pending.localPath,
          );
          // R-340: the registry write is awaited before the row
          // update, so a kill in between cannot re-upload.
          // F-14: the upload landed while a wipe began. Do
          // not record/register it locally — the property row
          // is being deleted, and registering would recreate
          // it. The server wipe's storage phase removes the
          // object (or the wipe guard rejected the upload).
          if (!DataEpoch.isCurrent(epoch)) break;
          await queue.recordUploaded(pending, ref);
        }
        if (!DataEpoch.isCurrent(epoch)) break;
        // Targeted registration on the CURRENT stored property
        // (audit F-15): never upsert a stale whole property
        // over a concurrent edit, and remove the queue entry
        // only when the reference actually landed — a missing
        // property or failed save keeps the photo queued.
        final registered =
            await store.addPropertyPhotoUrl(pending.propertyId, ref);
        if (!registered) {
          failed++;
          continue;
        }
        // F-09: the removal is awaited, so the photo leaves the
        // durable queue before the drain reports success — a kill
        // in the gap can never re-upload it.
        await queue.remove(pending);
        uploaded++;
      } catch (_) {
        failed++;
      }
    }
    return PhotoDrainResult(uploaded: uploaded, failed: failed);
  }
}
