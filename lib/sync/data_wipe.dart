// Wipe-all-data orchestrator (owner-only "delete everything").
//
// The wipe is a deliberate, multi-gate operation and never runs on
// its own: it only starts from DataWipePage, after the owner has
// walked the three confirmation steps there (warning, explicit
// checkbox, PIN). The order below is the safety contract:
//
//   1. Verify the PIN. A wrong PIN or a locked PIN aborts and
//      deletes NOTHING.
//   2. Check the device is online. Offline aborts and deletes
//      NOTHING locally: a silent local-only wipe would leave the
//      server copy alive while the owner believes everything is
//      gone, so the wipe refuses to run offline at all.
//   3. Register the device FIRST (R-267): ensure the device sync
//      key is stored (random key in secure storage, F-08; only a
//      legacy unmigrated install still derives it from the PIN
//      just entered) and confirm it with pin-register.
//      The wipe-data proof fails with 401 "device is not
//      registered" when the device was never registered (live:
//      device_auth had 0 rows), and registration only ever ran
//      from the upload path — which never runs while the app
//      cannot connect. So a wipe attempted with a proof known to
//      fail is never sent: registration failure aborts with its
//      own specific reason and deletes NOTHING.
//   4. Call the `wipe-data` Edge Function. A throw (or a response
//      without the expected `deleted` counts) aborts and deletes
//      NOTHING: the server wipe is not confirmed. The failure
//      reason is specific (not registered / server status), never
//      a generic "try again".
//   5. Only then delete all local business data, stop the Android
//      foreground service (so no SMS is applied mid-wipe), close
//      the background gate, empty the in-memory sync/photo queues
//      (persisted-key deletion alone left them alive to resurrect
//      wiped records after re-registration), delete the on-disk
//      property photos from both the canonical and the legacy
//      folder, and clear the PIN record — so the next launch is a
//      fresh setup that asks for a new PIN. A local delete that
//      cannot finish is reported as WipeOutcome.localPartial,
//      never as clean success (F-06).
//
// User preferences are NOT business data and are kept: theme,
// auto-start confirmation, Windows auto-start, and the photo
// retention setting. Counts never include account or card numbers:
// only how many records exist in each category.
library;

import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/auth/pin_auth.dart';
import 'package:paradise/auth/pin_store.dart';
import 'package:paradise/background/background_gate.dart';
import 'package:paradise/background/background_service.dart';
import 'package:paradise/notifications/due_alerts.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/phase5/price_history.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/foreground_sms_listener.dart';
import 'package:paradise/sms/sms_checkpoint.dart';
import 'package:paradise/storage/paradise_paths.dart';
import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/edge_functions.dart';
import 'package:paradise/supabase/supabase_service.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/online_check.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_scheduler.dart';
import 'package:paradise/phase5/tgju_prices.dart';

/// How many local records exist in each business category. Counts
/// only — no account numbers, card numbers, names or amounts.
class LocalDataCounts {
  const LocalDataCounts({
    this.bankAccounts = 0,
    this.transactions = 0,
    this.properties = 0,
    this.deals = 0,
    this.obligations = 0,
    this.personalAssets = 0,
    this.journalEntries = 0,
    this.reminders = 0,
    this.trashRecords = 0,
    this.queuedOutboxEntries = 0,
    this.discoveredAccounts = 0,
    this.pendingPhotoUploads = 0,
    this.photoFiles = 0,
    this.priceHistoryEntries = 0,
    this.processedSms = 0,
    this.pendingReasons = 0,
    this.pendingBalanceChecks = 0,
    this.dueAlerts = 0,
  });

  final int bankAccounts;
  final int transactions;
  final int properties;
  final int deals;
  final int obligations;
  final int personalAssets;
  final int journalEntries;
  final int reminders;
  final int trashRecords;
  final int queuedOutboxEntries;
  final int discoveredAccounts;
  final int pendingPhotoUploads;
  final int photoFiles;
  final int priceHistoryEntries;
  final int processedSms;
  final int pendingReasons;
  final int pendingBalanceChecks;
  final int dueAlerts;

  /// True when there is no local business data at all.
  bool get isEmpty => totalRecords == 0;

  /// Total local business records, across every category.
  int get totalRecords =>
      bankAccounts +
      transactions +
      properties +
      deals +
      obligations +
      personalAssets +
      journalEntries +
      reminders +
      trashRecords +
      queuedOutboxEntries +
      discoveredAccounts +
      pendingPhotoUploads +
      photoFiles +
      priceHistoryEntries +
      processedSms +
      pendingReasons +
      pendingBalanceChecks +
      dueAlerts;
}

/// What the server reports it deleted, per table, from the
/// `wipe-data` Edge Function response. All counts, no record
/// content.
class ServerDeletedCounts {
  const ServerDeletedCounts({
    this.bankAccounts = 0,
    this.transactions = 0,
    this.syncOutbox = 0,
    this.properties = 0,
    this.deals = 0,
    this.obligations = 0,
    this.personalAssets = 0,
    this.journalEntries = 0,
    this.phase5Trash = 0,
    this.shareLinks = 0,
    this.deviceAuth = 0,
    this.propertyPhotos = 0,
  });

  factory ServerDeletedCounts.fromJson(Map<String, dynamic> json) {
    int count(String key) {
      final value = json[key];
      return value is int ? value : 0;
    }

    return ServerDeletedCounts(
      bankAccounts: count('bank_accounts'),
      transactions: count('transactions'),
      syncOutbox: count('sync_outbox'),
      properties: count('properties'),
      deals: count('deals'),
      obligations: count('obligations'),
      personalAssets: count('personal_assets'),
      journalEntries: count('journal_entries'),
      phase5Trash: count('phase5_trash'),
      shareLinks: count('share_links'),
      deviceAuth: count('device_auth'),
      propertyPhotos: count('property_photos'),
    );
  }

  final int bankAccounts;
  final int transactions;
  final int syncOutbox;
  final int properties;
  final int deals;
  final int obligations;
  final int personalAssets;
  final int journalEntries;
  final int phase5Trash;
  final int shareLinks;
  final int deviceAuth;
  final int propertyPhotos;

  /// Total records the server reports deleted.
  int get total =>
      bankAccounts +
      transactions +
      syncOutbox +
      properties +
      deals +
      obligations +
      personalAssets +
      journalEntries +
      phase5Trash +
      shareLinks +
      deviceAuth +
      propertyPhotos;
}

/// Outcome of one wipe attempt.
enum WipeOutcome {
  /// Server wipe confirmed and all local business data deleted.
  success,

  /// The PIN was wrong; nothing was deleted.
  wrongPin,

  /// The PIN screen is locked; nothing was deleted.
  locked,

  /// The device is offline; nothing was deleted.
  offline,

  /// The server wipe was not confirmed (call failed or the
  /// response was malformed); nothing was deleted.
  serverFailed,

  /// The server wipe PARTIALLY completed (F-05): the server
  /// deleted some data and returned the counts, the operation id
  /// and the resume token, so the wipe can be resumed instead of
  /// started over. Local data is NOT deleted yet: the server copy
  /// is not fully gone.
  partial,

  /// The device is not registered on the server, so its wipe
  /// proof would fail with 401; nothing was deleted. The owner
  /// must unlock with the PIN (which registers the device) and
  /// retry — the wipe is never attempted with a proof known to
  /// fail (R-267).
  notRegistered,

  /// The entered text is not a 4-8 digit PIN; nothing was deleted.
  invalidPin,

  /// No PIN is set on this device; nothing was deleted.
  pinNotSet,

  /// The server wipe completed, but the LOCAL delete did not
  /// fully complete (F-06): for example the secure PIN record
  /// could not be deleted, a stored key could not be removed, or
  /// a photo folder could not be deleted. Everything that could
  /// be deleted was deleted and the background gate was closed,
  /// but the wipe must not be reported as a clean success — the
  /// page says so honestly and tells the owner to close the app
  /// and run the wipe again.
  localPartial,
}

/// Result of one wipe attempt. For [WipeOutcome.wrongPin],
/// [remainingAttempts] says how many tries are left before the
/// lockout; for [WipeOutcome.locked], [retryAfterSeconds] says how
/// long to wait. For [WipeOutcome.success], [serverDeleted] holds
/// the server's per-table counts. For a failed server step,
/// [serverStatus] holds the HTTP status when one was returned and
/// [detail] holds a short English reason code (for example
/// 'device-not-registered', 'supabase-unreachable',
/// 'wipe-data-error') so the page can state the SPECIFIC reason
/// instead of a generic retry message (R-267). For
/// [WipeOutcome.partial], [operationId] and [resumeToken] are the
/// values the page needs to resume the wipe, and [wipeState] is
/// the server's state string ('failed'). Neither ever holds
/// a secret, a PIN, or record content.
class WipeResult {
  const WipeResult({
    required this.outcome,
    this.remainingAttempts = 0,
    this.retryAfterSeconds = 0,
    this.serverDeleted = const ServerDeletedCounts(),
    this.serverStatus,
    this.detail,
    this.operationId,
    this.resumeToken,
    this.wipeState,
  });

  final WipeOutcome outcome;
  final int remainingAttempts;
  final int retryAfterSeconds;
  final ServerDeletedCounts serverDeleted;
  final int? serverStatus;
  final String? detail;
  final String? operationId;
  final String? resumeToken;
  final String? wipeState;

  bool get succeeded => outcome == WipeOutcome.success;
  bool get isPartial => outcome == WipeOutcome.partial;

  /// Same result, with the HTTP status attached (a partial wipe
  /// built from an error body has no status until the caller
  /// adds it).
  WipeResult copyWithServerStatus(int? status) => WipeResult(
        outcome: outcome,
        remainingAttempts: remainingAttempts,
        retryAfterSeconds: retryAfterSeconds,
        serverDeleted: serverDeleted,
        serverStatus: status,
        detail: detail,
        operationId: operationId,
        resumeToken: resumeToken,
        wipeState: wipeState,
      );
}

/// Outcome of the device-registration step that runs before the
/// server wipe (R-267).
enum DeviceRegistration {
  /// pin-register confirmed the device sync key.
  registered,

  /// The key could not be confirmed on the server (pin-register
  /// rejected it or the call failed).
  failed,

  /// Supabase itself could not be reached, so registration was
  /// not even attempted.
  offline,
}

/// Deletes every local business record plus the server copy, only
/// after the PIN, the online check, the device registration and
/// the server confirmation have all passed. Injectable for tests:
/// the PIN store, the Edge Function invoker, the online check,
/// the device registration, the preferences instance, the
/// background-service stop, the key-material clearing, and the
/// data directory. The key-material clearer defaults to the real
/// secure-storage wipe; tests inject a no-op because the real
/// secure store has no implementation under widget tests (the
/// call would never answer and pumpAndSettle would stall).
class DataWipe {
  DataWipe({
    required PinAuth pinAuth,
    EdgeFunctionInvoker? invoke,
    Future<bool> Function()? isOnline,
    Future<DeviceRegistration> Function(String pin)? registerDevice,
    SharedPreferences? prefs,
    Future<void> Function()? stopBackgroundService,
    Future<void> Function()? quiesceSync,
    Future<void> Function()? clearPlatformState,
    Future<void> Function()? clearKeyMaterial,
    Future<Directory> Function()? dataDirectory,
    Future<Directory> Function()? legacyPhotosDirectory,
  })  : _pinAuth = pinAuth,
        _invoke = invoke ?? invokeEdgeFunction,
        _isOnline = isOnline ?? isDeviceOnline,
        _registerDevice = registerDevice ?? _defaultRegisterDevice,
        _prefs = prefs,
        _stopBackgroundService =
            stopBackgroundService ?? BackgroundService.stop,
        _quiesceSync = quiesceSync ?? _defaultQuiesceSync,
        _clearPlatformState = clearPlatformState ?? _defaultClearPlatformState,
        _clearKeyMaterial =
            clearKeyMaterial ?? (() => DeviceAuth().clearAllKeyMaterial()),
        _dataDirectory = dataDirectory ?? paradiseDataDirectory,
        _legacyPhotosDirectory = legacyPhotosDirectory ??
            // The legacy (documents) photo folder is resolved for
            // real only in production. When a test injects a fake
            // data directory without a legacy override, the legacy
            // lookup is skipped entirely, so tests never touch the
            // path_provider channel (which has no implementation
            // under widget tests and would never answer).
            (dataDirectory == null ? paradiseLegacyPhotosDirectory : null);

  final PinAuth _pinAuth;
  final EdgeFunctionInvoker _invoke;
  final Future<bool> Function() _isOnline;
  final Future<DeviceRegistration> Function(String) _registerDevice;
  final SharedPreferences? _prefs;
  final Future<void> Function() _stopBackgroundService;
  final Future<void> Function() _quiesceSync;
  final Future<void> Function() _clearPlatformState;
  final Future<void> Function() _clearKeyMaterial;
  final Future<Directory> Function() _dataDirectory;

  /// Resolves the legacy documents-based photo folder, or null
  /// when it must not be looked up (test seam, see constructor).
  final Future<Directory> Function()? _legacyPhotosDirectory;

  SharedPreferences? _cachedPrefs;

  /// Every SharedPreferences key holding business data. Deleted
  /// only after the server wipe is confirmed. Kept preferences
  /// ([keptPreferenceKeys]) are deliberately not in this list.
  static const List<String> businessDataKeys = [
    // Ledger (lib/accounting/ledger_store.dart).
    LedgerStore.accountsKey,
    LedgerStore.documentsKey,
    LedgerStore.processedSmsKey,
    LedgerStore.monitoredSendersKey,
    LedgerStore.ignoredSendersKey,
    LedgerStore.pendingReasonsKey,
    LedgerStore.installMomentKey,
    LedgerStore.pendingBalanceChecksKey,
    // Phase 5 records (lib/phase5/phase5_store.dart).
    Phase5Store.propertiesKey,
    Phase5Store.peopleKey,
    Phase5Store.dealsKey,
    Phase5Store.obligationsKey,
    Phase5Store.assetsKey,
    Phase5Store.journalKey,
    Phase5Store.trashKey,
    Phase5Store.remindersKey,
    // Sync queues.
    PersistentOutbox.storageKey,
    PhotoUploadQueue.storageKey,
    // Quarantined unknown-version queues + cached share tokens
    // (F-43/F-37): wiped data must not survive in either.
    '${PersistentOutbox.storageKey}_quarantine',
    '${PhotoUploadQueue.storageKey}_quarantine',
    'share_link_tokens_v1',
    // Discovered bank-account candidates (lib/sms/account_discovery.dart).
    AccountDiscoveryStore.storeKey,
    // Cached rates and rate history.
    tgjuHistoryKey,
    dollarRateKey,
    goldRateKey,
    // Due-alert notification record.
    DueAlertService.storageKey,
    // SMS sweep checkpoint: the scan state, not a preference. The
    // next launch re-scans the whole inbox from scratch, which is
    // only safe once this is gone.
    SharedPreferencesSmsCheckpointStore.maxDateKey,
    SharedPreferencesSmsCheckpointStore.processedCountKey,
    // Device sync keys (lib/supabase/device_auth.dart): the wiped
    // device must never authenticate as the old device again.
    syncKeyHexKey,
    syncKeyHexPrevKey,
    syncKeyRegisteredKey,
    syncKeyMigratedKey,
    syncKeyCreatedMillisKey,
    // PIN + background gate (F-06): the legacy PIN record key, the
    // "a PIN is set" marker the native receivers read, and the
    // background-processing flag. These gate the data being
    // deleted, so they are deleted with it — explicitly, in this
    // list, not as a side effect of the PIN-record delete (whose
    // failure path used to leave the flag and marker behind).
    pinRecordKey,
    pinSetMarkerKey,
    BackgroundProcessingGate.flagKey,
    // Sync parity watermarks (SyncCoordinator.parityWatermarkKey /
    // bankIdentifierWatermarkKey in lib/sync/sync_coordinator.dart;
    // literals here so the wipe does not import the coordinator).
    // Sync state, not a preference: a surviving watermark belongs
    // to the wiped data set and must not suppress the fresh
    // setup's first parity enqueue.
    'parity_sync_watermark_millis',
    'bank_identifier_sync_watermark_millis',
  ];

  /// Preference keys that are NOT business data and are kept
  /// through a wipe: the theme choice, the screenshot-blocking
  /// choice (R-339), the auto-start confirmations, and the
  /// photo retention setting.
  static const List<String> keptPreferenceKeys = [
    'theme_mode',
    'screenshot_block_enabled',
    'autostart_confirmed',
    'windows_autostart',
    'photo_retention_days',
  ];

  /// Length of the set PIN, in digits, or null when no PIN is set.
  /// The confirmation page auto-submits when the typed PIN reaches
  /// this length.
  Future<int?> expectedPinLength() => _pinAuth.expectedPinLength;

  Future<SharedPreferences> _store() async {
    return _cachedPrefs ??= _prefs ?? await SharedPreferences.getInstance();
  }

  /// Counts the local business data, per category. Counts only —
  /// no account or card numbers, no names, no amounts. A corrupt
  /// list counts as 0 for its category instead of failing the
  /// whole count: the warning sheet must still open.
  Future<LocalDataCounts> countLocalData() async {
    final prefs = await _store();
    final backend = JsonStore(prefs: prefs);
    final ledger = LedgerStore(backend: backend);
    final phase5 = Phase5Store(backend);

    Future<int> countList(
      Future<List<Object>> Function() load,
    ) async {
      try {
        return (await load()).length;
      } catch (_) {
        return 0;
      }
    }

    Future<int> countStringList(String key) async {
      try {
        return (await backend.loadStringList(key)).length;
      } catch (_) {
        return 0;
      }
    }

    // A stored JSON list under [key]: its length, or 0 when the
    // key is missing or unreadable.
    int countJsonList(String key) {
      try {
        final raw = prefs.getString(key);
        if (raw == null || raw.isEmpty) return 0;
        final decoded = jsonDecode(raw);
        return decoded is List ? decoded.length : 0;
      } catch (_) {
        return 0;
      }
    }

    // A stored JSON object under [key]: its entry count, or 0.
    int countJsonMap(String key) {
      try {
        final raw = prefs.getString(key);
        if (raw == null || raw.isEmpty) return 0;
        final decoded = jsonDecode(raw);
        return decoded is Map ? decoded.length : 0;
      } catch (_) {
        return 0;
      }
    }

    final outbox = PersistentOutbox(prefs: prefs);
    final photoQueue = PhotoUploadQueue(prefs: prefs);
    final priceHistory = await loadPriceHistory(prefs: prefs);

    var photoFiles = 0;
    try {
      // Synchronous listing on purpose: this runs inside
      // [countLocalData], which the confirmation page awaits
      // during its first pump — a real async directory stream
      // must never be what the first frame waits on. Both photo
      // folders count: the canonical one and the legacy
      // documents-based one older builds wrote to.
      for (final dir in await _allPhotoDirectories()) {
        if (dir.existsSync()) {
          photoFiles += dir.listSync().whereType<File>().length;
        }
      }
    } catch (_) {
      photoFiles = 0;
    }

    return LocalDataCounts(
      bankAccounts: await countList(ledger.loadAccounts),
      transactions: await countList(ledger.loadDocuments),
      properties: await countList(phase5.loadProperties),
      deals: await countList(phase5.loadDeals),
      obligations: await countList(phase5.loadObligations),
      personalAssets: await countList(phase5.loadAssets),
      journalEntries: await countList(phase5.loadJournal),
      reminders: await countList(phase5.loadReminders),
      trashRecords: await countList(phase5.loadTrash),
      queuedOutboxEntries: outbox.pendingCount,
      discoveredAccounts: countJsonList(AccountDiscoveryStore.storeKey),
      pendingPhotoUploads: photoQueue.pendingCount,
      photoFiles: photoFiles,
      priceHistoryEntries: priceHistory.length,
      processedSms: await countStringList(LedgerStore.processedSmsKey),
      // Derived from the transactions (audit F-19), not the
      // legacy capped device-local list.
      pendingReasons: await countList(ledger.pendingReasonDocuments),
      pendingBalanceChecks:
          await countStringList(LedgerStore.pendingBalanceChecksKey),
      dueAlerts: countJsonMap(DueAlertService.storageKey),
    );
  }

  /// The real device registration (R-267): ensures the device
  /// sync key is stored — the random key in secure storage
  /// (F-08); only a legacy unmigrated install still derives it
  /// from the PIN just entered, which also repairs a key that was
  /// never stored or went stale — then confirms it with
  /// pin-register. Supabase is
  /// initialized first when it is not yet (the wipe refuses to
  /// run offline, so an initialize failure here means the server
  /// cannot be reached at all). Never throws. After a successful
  /// registration, the key migration (F-08) is attempted
  /// best-effort: a failed migration never fails the wipe.
  static Future<DeviceRegistration> _defaultRegisterDevice(
    String pin,
  ) async {
    try {
      await DeviceAuth().storeDerivedKey(pin);
      if (!SupabaseService.instance.isInitialized) {
        final ok = await SupabaseService.instance.initialize();
        if (!ok) {
          return DeviceRegistration.offline;
        }
      }
      final ok = await SupabaseService.instance.ensureDeviceRegistered();
      if (!ok) {
        return DeviceRegistration.failed;
      }
      await _tryMigrateSyncKey();
      return DeviceRegistration.registered;
    } catch (_) {
      return DeviceRegistration.failed;
    }
  }

  /// Migrates a legacy PIN-derived key to a random key (F-08):
  /// stages a random pending key, rotates it server-side with a
  /// proof keyed by the old key, and promotes it only after the
  /// server confirms. Best-effort and silent: any failure leaves
  /// the old key signing, so the owner is never locked out by a
  /// failed migration. Never throws.
  static Future<void> _tryMigrateSyncKey() async {
    try {
      final auth = DeviceAuth();
      if (!await auth.needsKeyMigration) return;
      final legacyKey = await auth.loadPrevKeyHex() ?? await auth.loadKeyHex();
      if (legacyKey == null) return;
      final pending = await auth.beginKeyMigration();
      if (pending == null) return;
      final bodyJson = jsonEncode({'syncKeyHex': pending});
      final headers = await auth.rotationHeadersForOldKey(
        legacyKey,
        bodyJson,
      );
      final response = await SupabaseService.instance.client.functions.invoke(
        'pin-register',
        body: bodyJson,
        headers: {'Content-Type': 'application/json', ...headers},
      );
      final data = response.data;
      final ok =
          response.status == 200 && data is Map && data['rotated'] == true;
      if (ok) {
        await auth.completeKeyMigration();
      }
    } catch (_) {
      // The old key keeps signing; the next unlock retries.
    }
  }

  /// Quiesces sync-shaped work before the server wipe (F-14):
  /// bumps the data epoch (in-flight captures go stale), stops
  /// the foreground SMS listener, persists the wipe-pending
  /// marker (closes the background gate in the other isolate
  /// and across restarts), then waits for the coordinator and
  /// scheduler to go idle. A hung run times out inside
  /// waitForIdle; the epoch checks plus the server wipe guard
  /// still prevent resurrection.
  Future<void> _beginQuiesce() async {
    DataEpoch.beginQuiesce();
    ForegroundSmsListener.instance.stopForWipe();
    try {
      final prefs = await _store();
      await prefs.setString(DataEpoch.wipePendingKey, 'pending');
    } catch (_) {
      // The in-memory quiesce still holds for this process.
    }
    await _quiesceSync();
  }

  /// Releases the quiesce after a wipe attempt that deleted
  /// NOTHING on the server: clears the marker, ends the epoch
  /// quiesce and resumes deferred sync triggers. Never called
  /// for a partial wipe — that stays quiesced until resume.
  Future<void> _releaseQuiesce() async {
    try {
      final prefs = await _store();
      await prefs.remove(DataEpoch.wipePendingKey);
    } catch (_) {
      // Best-effort; a stale marker only keeps sync quiesced
      // until the next wipe attempt, never deletes anything.
    }
    DataEpoch.endQuiesce();
    SyncCoordinator.instanceOrNull?.resumeDeferred();
    SyncUploadScheduler.instanceOrNull?.resumeDeferred();
  }

  /// Records the operation id in the wipe-pending marker for a
  /// partial wipe (never the resume token).
  Future<void> _markPartial(String? operationId) async {
    try {
      final prefs = await _store();
      await prefs.setString(
        DataEpoch.wipePendingKey,
        operationId ?? 'pending',
      );
    } catch (_) {
      // The marker already says 'pending' from _beginQuiesce.
    }
    // The background service must not keep applying SMS over a
    // half-wiped data set while resume is awaited.
    try {
      await _stopBackgroundService();
    } catch (_) {
      // The closed gate still refuses background work.
    }
  }

  static Future<void> _defaultQuiesceSync() async {
    await SyncCoordinator.instanceOrNull?.waitForIdle();
    await SyncUploadScheduler.instanceOrNull?.waitForIdle();
  }

  static Future<void> _defaultClearPlatformState() async {
    ForegroundSmsListener.instance.stopForWipe();
    await BackgroundService.clearNotificationsForWipe();
  }

  /// Runs the wipe in the safe order: PIN, online, device
  /// registration, server confirm, then local delete. Any failure
  /// before the local delete aborts with NOTHING deleted. The PIN
  /// itself is never logged or kept.
  Future<WipeResult> wipeAll({required String pin}) async {
    // (a) PIN first: a wrong or locked PIN deletes nothing.
    final check = await _pinAuth.verify(pin);
    switch (check.result) {
      case PinVerifyResult.ok:
        break;
      case PinVerifyResult.wrong:
        return WipeResult(
          outcome: WipeOutcome.wrongPin,
          remainingAttempts: check.remainingAttempts,
        );
      case PinVerifyResult.locked:
        return WipeResult(
          outcome: WipeOutcome.locked,
          retryAfterSeconds: check.retryAfterSeconds,
        );
      case PinVerifyResult.invalidFormat:
        return const WipeResult(outcome: WipeOutcome.invalidPin);
      case PinVerifyResult.notSet:
        return const WipeResult(outcome: WipeOutcome.pinNotSet);
    }

    // (b) Offline aborts: no silent local-only wipe. The owner
    // must be online so the server copy is deleted too.
    final online = await _isOnline();
    if (!online) {
      return const WipeResult(outcome: WipeOutcome.offline);
    }

    // (c) Register the device FIRST, with the device sync key
    // (R-267). A wipe attempted with a proof known to fail (the
    // device was never registered) is never sent: registration
    // failure aborts here, with its own specific reason.
    final registration = await _registerDevice(pin);
    switch (registration) {
      case DeviceRegistration.registered:
        break;
      case DeviceRegistration.failed:
        return const WipeResult(
          outcome: WipeOutcome.notRegistered,
          detail: 'device-not-registered',
        );
      case DeviceRegistration.offline:
        return const WipeResult(
          outcome: WipeOutcome.offline,
          detail: 'supabase-unreachable',
        );
    }

    // (d) Quiesce sync-shaped work, then the server wipe
    // (F-14): nothing may upload/pull/drain while the server
    // deletes, and in-flight work from before discards itself
    // via the epoch. A throw or a malformed response means
    // "not confirmed": delete nothing locally. A 401 is the
    // device proof being rejected, so it is reported as
    // not-registered, not as a generic server failure; any
    // other status keeps its status number so the page can
    // state it. A 500 WITH an operation id + resume token is a
    // PARTIAL wipe (F-05/F-24): the server deleted some data,
    // so the page offers a resume and sync STAYS quiesced —
    // releasing it would re-upload the local copy over the
    // server deletion. Only a failure that proves nothing was
    // deleted releases the quiesce; a lost response (plain
    // throw) keeps it, because the wipe may have completed
    // server-side — re-running the wipe clears it.
    await _beginQuiesce();
    late final Map<String, dynamic> response;
    try {
      response = await _invoke('wipe-data', const <String, dynamic>{});
    } on EdgeFunctionException catch (e) {
      if (e.status == 401) {
        await _releaseQuiesce();
        return const WipeResult(
          outcome: WipeOutcome.notRegistered,
          detail: 'device-not-registered',
        );
      }
      final partial = _partialFromErrorBody(e.body);
      if (partial != null) {
        await _markPartial(partial.operationId);
        return partial.copyWithServerStatus(e.status);
      }
      await _releaseQuiesce();
      return WipeResult(
        outcome: WipeOutcome.serverFailed,
        serverStatus: e.status,
        detail: 'wipe-data-error',
      );
    } catch (_) {
      // Response unknown: keep the quiesce + marker (above).
      return const WipeResult(
        outcome: WipeOutcome.serverFailed,
        detail: 'wipe-data-error',
      );
    }
    final deletedJson = response['deleted'];
    if (deletedJson is! Map<String, dynamic>) {
      return const WipeResult(
        outcome: WipeOutcome.serverFailed,
        detail: 'wipe-data-error',
      );
    }
    final serverDeleted = ServerDeletedCounts.fromJson(deletedJson);
    if (response['wipe_state'] != 'completed') {
      await _markPartial(response['operation_id'] as String?);
      return WipeResult(
        outcome: WipeOutcome.partial,
        serverDeleted: serverDeleted,
        operationId: response['operation_id'] as String?,
        resumeToken: response['resume_token'] as String?,
        wipeState: response['wipe_state'] as String?,
        detail: 'wipe-data-error',
      );
    }

    // (e) Only now delete locally. A local delete that could not
    // finish (F-06) is reported honestly, never as clean success.
    // The quiesce ends after the local delete: fresh setup may
    // sync its own (new-generation) data, while every pre-wipe
    // capture stays stale.
    final localComplete = await _deleteLocalData();
    DataEpoch.endQuiesce();
    // A trigger deferred during the wipe may now run against
    // the fresh (empty) data set; pre-wipe captures stay stale.
    SyncCoordinator.instanceOrNull?.resumeDeferred();
    SyncUploadScheduler.instanceOrNull?.resumeDeferred();

    return WipeResult(
      outcome: localComplete ? WipeOutcome.success : WipeOutcome.localPartial,
      serverDeleted: serverDeleted,
      detail: localComplete ? null : 'local-wipe-incomplete',
    );
  }

  /// Builds a partial [WipeResult] from a wipe-data error body
  /// (F-05), or null when the body carries no deleted counts at
  /// all (a plain failure: nothing was deleted). The resume
  /// token is never logged; it travels only in the result, to
  /// the page's resume button.
  WipeResult? _partialFromErrorBody(Map<String, dynamic>? body) {
    if (body == null) return null;
    final deletedJson = body['deleted'];
    if (deletedJson is! Map<String, dynamic>) return null;
    final deleted = ServerDeletedCounts.fromJson(deletedJson);
    // F-24: an operation id + resume token means the server
    // started the wipe even when every count is 0 (empty
    // tables, storage failure) — that is still partial, never
    // "nothing was deleted".
    if (deleted.total == 0 &&
        (body['operation_id'] is! String || body['resume_token'] is! String)) {
      return null;
    }
    return WipeResult(
      outcome: WipeOutcome.partial,
      serverDeleted: deleted,
      operationId: body['operation_id'] as String?,
      resumeToken: body['resume_token'] as String?,
      wipeState: body['wipe_state'] as String?,
      detail: 'wipe-data-error',
    );
  }

  /// Resumes an interrupted wipe (F-05): the server already
  /// deleted part of the data, so no PIN, online check or device
  /// registration runs here — the one-time resume token is the
  /// authentication, because the device_auth row is already gone.
  /// On a completed response the local data is deleted, exactly
  /// as after a fresh wipe. On another partial failure the new
  /// counts and token are returned for the next resume.
  Future<WipeResult> resumeWipe({
    required String operationId,
    required String resumeToken,
  }) async {
    // F-14: resume runs under the same quiesce as the fresh
    // wipe (idempotent when the partial already quiesced).
    await _beginQuiesce();
    late final Map<String, dynamic> response;
    try {
      response = await _invoke('wipe-data', {
        'resume': true,
        'operation_id': operationId,
        'resume_token': resumeToken,
      });
    } on EdgeFunctionException catch (e) {
      if (e.status == 401) {
        return const WipeResult(
          outcome: WipeOutcome.notRegistered,
          detail: 'resume-token-invalid',
        );
      }
      final partial = _partialFromErrorBody(e.body);
      if (partial != null) {
        await _markPartial(partial.operationId);
        return partial.copyWithServerStatus(e.status);
      }
      return WipeResult(
        outcome: WipeOutcome.serverFailed,
        serverStatus: e.status,
        detail: 'wipe-data-error',
      );
    } catch (_) {
      return const WipeResult(
        outcome: WipeOutcome.serverFailed,
        detail: 'wipe-data-error',
      );
    }
    final deletedJson = response['deleted'];
    if (deletedJson is! Map<String, dynamic>) {
      return const WipeResult(
        outcome: WipeOutcome.serverFailed,
        detail: 'wipe-data-error',
      );
    }
    final serverDeleted = ServerDeletedCounts.fromJson(deletedJson);
    if (response['wipe_state'] != 'completed') {
      await _markPartial(response['operation_id'] as String?);
      return WipeResult(
        outcome: WipeOutcome.partial,
        serverDeleted: serverDeleted,
        operationId: response['operation_id'] as String?,
        resumeToken: response['resume_token'] as String?,
        wipeState: response['wipe_state'] as String?,
        detail: 'wipe-data-error',
      );
    }
    final localComplete = await _deleteLocalData();
    DataEpoch.endQuiesce();
    // A trigger deferred during the wipe may now run against
    // the fresh (empty) data set; pre-wipe captures stay stale.
    SyncCoordinator.instanceOrNull?.resumeDeferred();
    SyncUploadScheduler.instanceOrNull?.resumeDeferred();
    return WipeResult(
      outcome: localComplete ? WipeOutcome.success : WipeOutcome.localPartial,
      serverDeleted: serverDeleted,
      detail: localComplete ? null : 'local-wipe-incomplete',
    );
  }

  /// Deletes the local business data. Shared by [wipeAll] and
  /// [resumeWipe]. Returns true only when every part completed;
  /// false means the local delete is partial (F-06) and the
  /// caller reports [WipeOutcome.localPartial] instead of a clean
  /// success. One failed part never stops the rest: everything
  /// that can be deleted is deleted.
  ///
  /// Order is the consistency contract:
  ///   1. Stop the foreground service, so no SMS is applied
  ///      while the stores are emptied.
  ///   2. Close the background gate and empty the IN-MEMORY sync
  ///      outbox + photo queue (waiting out any write already in
  ///      flight). Deleting only the persisted queues left the
  ///      in-memory entries alive, and after re-registration they
  ///      re-uploaded the wiped records.
  ///   3. Remove every business-data key — including the
  ///      background flag, the PIN-set marker and the sync
  ///      watermarks, explicitly, so they are deleted with the
  ///      data they gate even if a later step fails.
  ///   4. Clear key material and the PIN record, checking the
  ///      result: a PIN record that survives is a partial wipe,
  ///      never a silent success. The flag/marker are removed
  ///      again here, independently of the PIN delete.
  ///   5. Delete the on-disk photos (canonical + legacy folders)
  ///      and the planned local database file.
  ///   6. Empty the in-memory queues once more and re-remove
  ///      their stored keys, so anything a still-running sync
  ///      re-queued from the not-yet-deleted stores during the
  ///      wipe is dropped too.
  Future<bool> _deleteLocalData() async {
    var complete = true;
    try {
      await _stopBackgroundService();
    } catch (_) {
      // A service that cannot stop must not block the wipe. The
      // background gate below still closes, so the receivers and
      // the background engine refuse further work.
    }
    final prefs = await _store();
    // Close the background gate first (F-06): from here on, no
    // background SMS work may start, whatever fails later. The
    // flag is also in businessDataKeys; disabling it here is the
    // explicit, independent step the audit asked for.
    await BackgroundProcessingGate.disable(prefs: prefs);
    await _clearInMemoryQueues();
    for (final key in businessDataKeys) {
      try {
        final removed = await prefs.remove(key);
        if (!removed && prefs.containsKey(key)) {
          complete = false;
        }
      } catch (_) {
        // One failed key must not stop the rest of the wipe, but
        // it does make the local delete partial.
        complete = false;
      }
    }
    try {
      await _clearKeyMaterial();
    } catch (_) {
      // The legacy keys are already removed from
      // SharedPreferences above; a secure-storage failure here
      // still means key material may survive, so it is partial.
      complete = false;
    }
    // The PIN record itself: the next launch is a fresh setup
    // that asks for a new PIN. Its result is CHECKED (F-06): a
    // record that could not be deleted must not be reported as a
    // clean wipe.
    var pinCleared = false;
    try {
      pinCleared = await _pinAuth.clear();
    } catch (_) {
      pinCleared = false;
    }
    if (!pinCleared) {
      complete = false;
    }
    // Whatever happened to the PIN record, the marker and the
    // background flag go: with them gone the native receivers
    // and the Dart gate both stay closed, so a surviving PIN
    // record can never re-enable background processing over
    // half-deleted data.
    for (final key in [pinRecordKey, pinSetMarkerKey]) {
      try {
        await prefs.remove(key);
      } catch (_) {
        complete = false;
      }
    }
    await BackgroundProcessingGate.disable(prefs: prefs);
    if (!await _deletePhotoFiles()) {
      complete = false;
    }
    // In-memory/platform residue (F-31): due-alert notified
    // map, clock-skew offset, connected/diagnostics state,
    // posted alerts + the native stored notification card, and
    // the foreground SMS listener. Deleting stored keys alone
    // left all of these alive over the wiped data set.
    await DueAlertService.clearInstanceForWipe();
    ClockSkew.reset();
    SupabaseService.resetConnectionStateForWipe();
    SyncCoordinator.instanceOrNull?.clearPhotoCacheForWipe();
    try {
      await _clearPlatformState();
    } catch (_) {
      // Posted alerts are best-effort platform state; the data
      // itself is already deleted above.
    }
    // Final queue sweep (step 6 above).
    await _clearInMemoryQueues();
    for (final key in [
      PersistentOutbox.storageKey,
      PhotoUploadQueue.storageKey,
      // The wipe-pending marker: deleted with the data so the
      // fresh setup is not born quiesced. Not a business-data
      // key — an aborted wipe must not delete a marker an
      // earlier partial wipe left behind.
      DataEpoch.wipePendingKey,
    ]) {
      try {
        await prefs.remove(key);
      } catch (_) {
        complete = false;
      }
    }
    return complete;
  }

  /// Empties the shared in-memory sync outbox and photo queue
  /// (pending uploads + uploaded registry) and drops cached
  /// signed photo URLs. Awaited: each queue waits out a write
  /// already in flight, so the caller's key removal afterwards
  /// cannot be overwritten by a stale snapshot.
  Future<void> _clearInMemoryQueues() async {
    await PersistentOutbox.clearInstanceForWipe();
    await PhotoUploadQueue.clearInstanceForWipe();
    PhotoService.instance.clearSignedUrlCache();
  }

  /// Every folder that may hold on-disk property photos: the
  /// canonical `paradise_photos` under the app data directory
  /// (see paradisePhotosDirectory in
  /// lib/storage/paradise_paths.dart) plus the legacy
  /// documents-based folder older builds wrote to, when it is
  /// resolvable (production, or an injected override).
  Future<List<Directory>> _allPhotoDirectories() async {
    final dir = await _dataDirectory();
    final canonical = Directory('${dir.path}/$paradisePhotosFolderName');
    final legacyResolver = _legacyPhotosDirectory;
    if (legacyResolver == null) {
      return [canonical];
    }
    final legacy = await legacyResolver();
    if (legacy.path == canonical.path) {
      return [canonical];
    }
    return [canonical, legacy];
  }

  /// Deletes both photo folders and the planned local database
  /// file, so no business file survives the wipe on disk.
  /// Returns false when a folder or file that existed could not
  /// be deleted (a partial local wipe, F-06).
  Future<bool> _deletePhotoFiles() async {
    var complete = true;
    // Synchronous calls on purpose: this runs at the end of a
    // wipe the confirmation page awaits, and sync calls never
    // depend on the event loop.
    try {
      for (final photos in await _allPhotoDirectories()) {
        try {
          if (photos.existsSync()) {
            photos.deleteSync(recursive: true);
          }
        } catch (_) {
          complete = false;
        }
      }
    } catch (_) {
      // The folders could not even be resolved: photos may
      // survive, so this is partial, not success.
      complete = false;
    }
    try {
      final dir = await _dataDirectory();
      final localDb = File('${dir.path}/paradise_local.json');
      if (localDb.existsSync()) {
        localDb.deleteSync();
      }
    } catch (_) {
      complete = false;
    }
    return complete;
  }
}
