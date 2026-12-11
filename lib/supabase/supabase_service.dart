// Supabase wiring for Paradise-Flutter (R-006, R-008, R-019, D-009, D-012).
//
// Minimal working wiring, not a full app:
// - Loads the project URL and anon key from the local `.env` file
//   (never committed) or from `--dart-define` values (used by CI).
// - Initializes the Supabase client AFTER the permission gate passes
//   (see lib/supabase/supabase_bootstrap.dart). No sync starts before
//   all four permissions are granted (R-021).
// - Offline-first: local storage is always the source of truth. This
//   service only uploads outbox entries when the internet is up; a
//   failed upload stays queued and is retried later (D-008).
//
// Security note (D-012): Row Level Security is enabled on every table
// in the new Paradise-Flutter project and there are deliberately NO
// permissive policies, so the anon key cannot read or write the
// tables directly. The ONLY write path is the `sync-ingest` Edge
// Function: the app calls it with the anon key, the function
// validates every entry strictly, and writes with the service_role
// key (which Supabase injects into the function runtime and which
// bypasses RLS). The service_role key never appears in this app.
// Authenticated policies and owner PIN/auth are a later phase; do
// NOT "fix" a rejected upload by adding a public policy. See
// supabase/functions/sync-ingest/README.md and
// supabase/migrations/20261210000002_rls_and_sync.sql.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/sync/sync_outbox.dart';

/// The new Paradise-Flutter project. The URL is public; the anon key is
/// a publishable key that must still never be committed (see .env).
const String paradiseSupabaseUrl = 'https://rswkfachflzbpzzhhesg.supabase.co';

/// Loads settings and owns the Supabase client. Call [initialize] once,
/// after the permission gate passes.
class SupabaseService {
  SupabaseService._();
  static final SupabaseService instance = SupabaseService._();

  bool _initialized = false;

  /// True once [initialize] has succeeded.
  bool get isInitialized => _initialized;

  /// Whether Supabase is really connected right now (R-244):
  /// false until [initialize] succeeds, true after. The
  /// persistent service notification reads this, so it only ever
  /// claims "connected" when a connect really happened — before
  /// the first successful connect it honestly reports offline.
  /// It never goes back to false in this process: a later network
  /// drop is reported by the sync-failure notification instead
  /// (R-020), and the next launch re-checks from scratch.
  static final ValueNotifier<bool> isConnected = ValueNotifier(false);

  /// Connection diagnostics (R-268): why the app is offline, in
  /// plain short codes the Settings diagnostics view maps to
  /// Persian. Every [initialize] attempt records itself here, so
  /// a connect that keeps failing is diagnosable instead of a
  /// silent "offline". No secret, no account data, only the
  /// failure kind and the times of the last attempt and the last
  /// success. [diagnosticsChanged] fires on every record, so the
  /// Settings view can update live.
  ///
  /// [lastErrorKind] is one of 'timeout' (the server did not
  /// answer in time), 'unreachable' (the lightweight probe got no
  /// answer at all — the network path to supabase.co is down or
  /// blocked), 'no_key' (no anon key configured) or 'failed'
  /// (any other error); null means the last attempt succeeded
  /// (or no attempt has run yet).
  static DateTime? lastAttemptAt;
  static DateTime? lastSuccessfulConnectAt;
  static String? lastErrorKind;
  static int connectAttempts = 0;
  static final ValueNotifier<int> diagnosticsChanged = ValueNotifier(0);

  /// Resets the diagnostics (and the connected flag) for tests.
  /// Tests only: the app never resets a real connection record.
  /// Also resets the initialized flag, so a test that marked the
  /// service initialized (see [markInitializedForTest]) never
  /// leaks that state into another test.
  @visibleForTesting
  static void resetDiagnosticsForTest() {
    SupabaseService.instance._initialized = false;
    lastAttemptAt = null;
    lastSuccessfulConnectAt = null;
    lastErrorKind = null;
    connectAttempts = 0;
    isConnected.value = false;
    diagnosticsChanged.value = 0;
  }

  /// Marks the service initialized for tests that prove the
  /// upload path (register → upload → queue drains) without a
  /// real Supabase connection. Tests only: the app never calls
  /// this — only a successful [initialize] sets the flag.
  @visibleForTesting
  void markInitializedForTest() {
    _initialized = true;
  }

  static void _noteDiagnostics() {
    diagnosticsChanged.value++;
  }

  /// Maps a connect failure to a short diagnostics kind
  /// (see [lastErrorKind]). Pure, so tests can prove the mapping
  /// without a Supabase connection.
  ///
  /// 'permission' is the Android-missing-INTERNET case (R-285):
  /// every socket fails with "Permission denied, errno 13"
  /// while the phone's own internet works fine. It must never be
  /// reported as a generic 'unreachable' again — the fix for it
  /// is in the manifest, not in the network. 'dns' is a failed
  /// host lookup (the name never resolved): DNS or the VPN's
  /// routing, not the server.
  static String errorKindFor(Object error, {bool timedOut = false}) {
    if (timedOut) {
      return 'timeout';
    }
    final text = error.toString().toLowerCase();
    if (text.contains('timeout') || text.contains('timed out')) {
      return 'timeout';
    }
    if (text.contains('permission denied') || text.contains('errno = 13')) {
      return 'permission';
    }
    if (text.contains('failed host lookup') || text.contains('dns')) {
      return 'dns';
    }
    if (text.contains('socket') ||
        text.contains('network') ||
        text.contains('connection') ||
        text.contains('failed host') ||
        text.contains('handshake') ||
        text.contains('certificate')) {
      return 'unreachable';
    }
    return 'failed';
  }

  /// True when an outbox entry can never be accepted by the
  /// server any more and must be dropped, not retried (R-269):
  /// a legacy 'person' entry (the People section is gone and
  /// sync-ingest v6 rejects 'person' with a clean 400), or a
  /// 'delete' entry for the dropped 'people' table. A legacy
  /// trash_record for a person is NOT dropped: the server still
  /// accepts any non-empty trash kind, so it uploads normally.
  /// Pure, so tests can prove the drop decision without a
  /// Supabase connection.
  static bool isLegacyDroppedEntry(OutboxEntry entry) {
    if (entry.entity == 'person') {
      return true;
    }
    if (entry.entity != 'delete') {
      return false;
    }
    try {
      final payload = jsonDecode(entry.payloadJson);
      return payload is Map && payload['table'] == 'people';
    } catch (_) {
      return false;
    }
  }

  /// True when a failure takes an entry from [attemptsBefore] to the
  /// repeated-failure threshold of 3 failed attempts. Pure so tests
  /// can prove the threshold without a Supabase connection.
  static bool reachesRepeatedFailureThreshold(int attemptsBefore) =>
      attemptsBefore + 1 == 3;

  /// Called once when an outbox entry reaches 3 failed upload
  /// attempts in one run (see [uploadOutbox]). The app wires this to
  /// the sync-problem notification (R-020): the entry stays queued,
  /// the owner is told sync is failing. Null by default (no
  /// notification). Never throws: the hook is always called inside
  /// try/catch.
  void Function(int failedCount)? onRepeatedSyncFailure;

  /// The Supabase client. Only valid after [initialize] succeeds.
  SupabaseClient get client => Supabase.instance.client;

  /// Reads a setting from `--dart-define` first, then from `.env`.
  /// Dart-define values come from GitHub Actions secrets in CI.
  /// Reading `dotenv.env` throws when no `.env` was ever loaded
  /// (release builds carry no .env file), so that read is guarded:
  /// a missing file must mean "no key", never a throw out of
  /// [initialize] (R-268: the throw used to escape instead of
  /// recording a 'no_key' diagnostic).
  String? _setting(String key) {
    final fromDefine = String.fromEnvironment(key);
    if (fromDefine.isNotEmpty) {
      return fromDefine;
    }
    try {
      final fromEnv = dotenv.env[key];
      if (fromEnv != null && fromEnv.isNotEmpty) {
        return fromEnv;
      }
    } catch (_) {
      // No .env was loaded: fall through to "no key".
    }
    return null;
  }

  /// Loads `.env` if it exists (it does not exist on CI) and
  /// initializes Supabase. Returns false instead of throwing when
  /// there is no internet or no key, so the app keeps working
  /// offline (R-019). The caller must check the return value.
  ///
  /// Timeout (R-028, D-015, R-268): `Supabase.initialize()`
  /// (GoTrue session restore) can hang indefinitely on a slow or
  /// blocked network — the owner saw exactly that on v0.1.0, a
  /// bare spinner forever after the permission gate. The old
  /// 8-second cap was too short for his network path (Iran +
  /// VPN, supabase.co slow or blocked): a connect that needed
  /// 10-20 seconds was cut off on every attempt, so the
  /// notification honestly but permanently said "offline"
  /// (R-255's listener could only report a connect that actually
  /// happened). The cap is now 30 seconds, and a lightweight
  /// reachability probe runs FIRST: a plain GET of the Auth
  /// health endpoint (10 seconds). Any HTTP answer at all proves
  /// the network path works and the heavy initialize is worth
  /// trying; no answer at all returns false fast, without burning
  /// 30 seconds on GoTrue. Every attempt records its result in
  /// the diagnostics ([lastAttemptAt], [lastErrorKind],
  /// [lastSuccessfulConnectAt]) — a failing connect is never
  /// silent any more. The probe is injectable so tests can prove
  /// the unreachable path without a real network.
  Future<bool> initialize({Future<bool> Function()? reachabilityProbe}) async {
    if (_initialized) {
      return true;
    }
    connectAttempts++;
    lastAttemptAt = DateTime.now();
    _noteDiagnostics();
    final probe = reachabilityProbe ?? _probeReachable;
    bool reachable;
    try {
      reachable = await probe().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      reachable = false;
    } catch (_) {
      reachable = false;
    }
    if (!reachable) {
      lastErrorKind = 'unreachable';
      _noteDiagnostics();
      return false;
    }
    try {
      await dotenv.load(fileName: '.env').timeout(const Duration(seconds: 8));
    } catch (_) {
      // No local .env file (for example on CI), or the load timed
      // out: fall back to --dart-define values. Missing keys are
      // handled below.
    }
    final url = _setting('SUPABASE_URL') ?? paradiseSupabaseUrl;
    final anonKey = _setting('SUPABASE_ANON_KEY');
    if (anonKey == null || anonKey.isEmpty) {
      lastErrorKind = 'no_key';
      _noteDiagnostics();
      return false;
    }
    try {
      await Supabase.initialize(url: url, anonKey: anonKey)
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      lastErrorKind = 'timeout';
      _noteDiagnostics();
      return false;
    } catch (e) {
      lastErrorKind = errorKindFor(e);
      _noteDiagnostics();
      return false;
    }
    _initialized = true;
    isConnected.value = true;
    lastSuccessfulConnectAt = DateTime.now();
    lastErrorKind = null;
    _noteDiagnostics();
    return true;
  }

  /// Lightweight reachability probe: a plain GET of the Auth
  /// health endpoint. Any HTTP response (even an error status)
  /// proves the network path to supabase.co works; a throw or a
  /// timeout means the path is down or blocked. Never throws.
  Future<bool> _probeReachable() async {
    final client = HttpClient();
    try {
      client.connectionTimeout = const Duration(seconds: 10);
      final request = await client
          .getUrl(Uri.parse('$paradiseSupabaseUrl/auth/v1/health'))
          .timeout(const Duration(seconds: 10));
      final response =
          await request.close().timeout(const Duration(seconds: 10));
      await response.drain<void>().timeout(const Duration(seconds: 5));
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Uploads every queued outbox entry through the `sync-ingest`
  /// Edge Function, oldest first. The function validates each entry
  /// and writes it with the service_role key (D-012); the app itself
  /// never writes to the tables directly, because RLS with no
  /// permissive policies rejects anon-key writes by design.
  /// An entry is removed from the local queue only after the
  /// function confirms it (applied, or skipped because a re-sent SMS
  /// was already stored). A failed entry stays queued with a
  /// growing attempt count (see lib/sync/sync_outbox.dart).
  /// Exception (R-269): a legacy entry the server no longer
  /// accepts ('person', or a 'delete' for the dropped 'people'
  /// table) is DROPPED, not retried — sync-ingest v6 rejects it
  /// with a clean 400, and retrying it forever only grew its
  /// attempt count and re-fired the repeated-failure notification.
  ///
  /// Device registration FIRST (D-033, R-285): the device key is
  /// registered before any entry is sent, and every entry is sent
  /// SIGNED (see [_ingestEntry]) — sync-ingest verifies the device
  /// HMAC proof and answers 401 without it, so the old unsigned
  /// invoke could never upload anything even after registration.
  /// When registration fails the entries stay queued untouched
  /// (no attempt is burned on calls the server would reject);
  /// the next attempt retries the registration. [registerDevice]
  /// and [ingestEntry] are injectable so tests can prove the
  /// register → upload → queue-drains order without a Supabase
  /// connection.
  ///
  /// Repeated failure (R-020): when an entry reaches exactly 3
  /// failed attempts, [onRepeatedSyncFailure] is called once with the
  /// number of entries that just hit the threshold in this run, so
  /// the owner can be notified. Attempts only grow while the device
  /// is online — the scheduler never attempts an upload while
  /// offline — so the notification means "the server rejected it",
  /// not "there is no internet".
  ///
  /// Returns the number of entries confirmed in this run.
  Future<int> uploadOutbox(
    SyncOutbox outbox, {
    Future<bool> Function()? registerDevice,
    Future<Map<String, dynamic>> Function(OutboxEntry entry)? ingestEntry,
  }) async {
    // Legacy drop (R-269): entries the server no longer accepts
    // ('person', and 'delete' for the dropped 'people' table) are
    // removed here, BEFORE any network check, so they are dropped
    // even while offline and can never loop forever: sync-ingest
    // v6 rejects them with a clean 400, and without this sweep
    // every retry grew their attempt count and re-fired the
    // repeated-failure notification at 3 attempts. Dropping is
    // safe: the People section is gone, the table is dropped, and
    // there is nothing left on the server to delete. This sweep
    // runs first so a queue of only legacy entries is cleaned
    // even when the uploader is otherwise idle.
    for (final entry in List.of(outbox.entries)) {
      if (isLegacyDroppedEntry(entry)) {
        outbox.removeConfirmed(entry.id);
      }
    }
    if (!_initialized) {
      return 0;
    }
    // Device authentication (D-033): no signed call succeeds
    // before the key is registered. A failure here only delays
    // the upload: the entries stay queued, with no attempt
    // burned on calls the server would reject with 401.
    final register = registerDevice ?? ensureDeviceRegistered;
    if (!await register()) {
      return 0;
    }
    var confirmed = 0;
    var newlyRepeated = 0;
    while (true) {
      final entry = outbox.next;
      if (entry == null) {
        return confirmed;
      }
      // A legacy entry enqueued while this run is already going
      // is dropped the same way, never uploaded (R-269).
      if (isLegacyDroppedEntry(entry)) {
        outbox.removeConfirmed(entry.id);
        continue;
      }
      try {
        // The function answers {applied, skipped, errors}. A single
        // valid entry is either applied (1) or skipped (1, because
        // its sms_hash was already stored); anything else means the
        // entry was not confirmed and must stay queued.
        final data = await (ingestEntry ?? _ingestEntry)(entry);
        final applied = data['applied'];
        final skipped = data['skipped'];
        if (applied is! int || skipped is! int || applied + skipped < 1) {
          throw Exception('sync-ingest did not confirm the entry');
        }
        outbox.removeConfirmed(entry.id);
        confirmed++;
      } catch (e) {
        // Offline, function rejection (400/401/500), or any other
        // failure: keep the entry queued for a later retry. Never
        // delete on failure.
        outbox.markFailed(entry.id, e.toString());
        if (reachesRepeatedFailureThreshold(entry.attempts)) {
          newlyRepeated++;
        }
        _notifyRepeatedFailure(newlyRepeated);
        return confirmed;
      }
    }
  }

  /// Signs and sends one outbox entry to sync-ingest (D-033) and
  /// returns the response object. The body is signed with the
  /// device key (exact JSON string, sent verbatim) so the server's
  /// HMAC over the raw body matches; without the proof headers
  /// sync-ingest answers 401. Throws on a non-200 status or a
  /// non-object response, so the caller keeps the entry queued.
  Future<Map<String, dynamic>> _ingestEntry(OutboxEntry entry) async {
    final payload = jsonDecode(entry.payloadJson);
    final signed = await DeviceAuth().signedCall({
      'entries': [
        {
          'entity': entry.entity,
          'entity_id': entry.entityId,
          'payload': payload,
        },
      ],
    });
    final response = await client.functions.invoke(
      'sync-ingest',
      body: signed.bodyJson,
      headers: signed.headers,
    );
    if (response.status != 200) {
      throw Exception(
        'sync-ingest did not confirm the entry '
        '(status ${response.status})',
      );
    }
    final data = response.data;
    if (data is! Map<String, dynamic>) {
      throw Exception('sync-ingest returned a non-object response');
    }
    return data;
  }

  /// Registers (or rotates) the device sync key on the server
  /// (D-033): pin-register confirms the key derived from the
  /// owner's PIN, so the protected functions accept this device's
  /// proofs. Best-effort and idempotent: when the key is already
  /// registered this only reads SharedPreferences. Returns true
  /// when the server confirmed the key. Called at the start of
  /// every upload attempt, so a transient failure at first
  /// connect retries on the next attempt instead of blocking sync
  /// until the next launch. Never throws.
  Future<bool> ensureDeviceRegistered() async {
    if (!_initialized) {
      return false;
    }
    try {
      final auth = DeviceAuth();
      if (await auth.isRegistered) {
        // Already registered: rotate a legacy PIN-derived key to
        // a random one in the background of this call (F-08).
        // Best-effort: a failed migration keeps the old key
        // signing, so sync is never blocked by it.
        await _tryMigrateSyncKey();
        return true;
      }
      final keyHex = await auth.loadKeyHex();
      if (keyHex == null) {
        return false;
      }
      // The body is passed so the legacy rotation fallback (if
      // it runs) can bind its proof to this exact body (P-02).
      final rotation = await auth.rotationHeaders(
        bodyJson: jsonEncode({'syncKeyHex': keyHex}),
      );
      final response = await client.functions.invoke(
        'pin-register',
        body: {'syncKeyHex': keyHex},
        headers: {
          'Content-Type': 'application/json',
          ...?rotation,
        },
      );
      final data = response.data;
      final ok = response.status == 200 &&
          data is Map &&
          (data['registered'] == true || data['rotated'] == true);
      if (ok) {
        await auth.markRegistered(true);
        // Freshly registered with a legacy key: rotate it to a
        // random one now (F-08), best-effort as above.
        await _tryMigrateSyncKey();
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// Migrates a legacy PIN-derived key to a random key (F-08):
  /// stages a random pending key, rotates it server-side with a
  /// proof keyed by the old key, and promotes it only after the
  /// server confirms. Best-effort and silent: any failure leaves
  /// the old key signing, so the owner is never locked out by a
  /// failed migration. Never throws. Mirrors the same helper in
  /// DataWipe; both call sites retry on the next registration
  /// attempt, so a missed trigger in one place still migrates.
  Future<void> _tryMigrateSyncKey() async {
    try {
      final auth = DeviceAuth();
      if (!await auth.needsKeyMigration) return;
      final legacyKey = await auth.loadKeyHex();
      if (legacyKey == null) return;
      final pending = await auth.beginKeyMigration();
      if (pending == null) return;
      final bodyJson = jsonEncode({'syncKeyHex': pending});
      final headers = await auth.rotationHeadersForOldKey(
        legacyKey,
        bodyJson,
      );
      final response = await client.functions.invoke(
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
      // The old key keeps signing; the next registration
      // attempt retries the migration.
    }
  }

  /// Calls [onRepeatedSyncFailure] once when [count] entries just
  /// reached 3 failed attempts. Never throws and never blocks the
  /// upload: a failing notification hook must not lose the queue.
  void _notifyRepeatedFailure(int count) {
    if (count <= 0) {
      return;
    }
    try {
      onRepeatedSyncFailure?.call(count);
    } catch (_) {
      // The notification failed; the entries stay queued.
    }
  }
}
