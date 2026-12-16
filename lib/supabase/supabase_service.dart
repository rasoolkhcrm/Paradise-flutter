// Supabase wiring for Paradise-Flutter (R-006, R-008, R-019, D-009, D-033).
//
// Minimal working wiring, not a full app:
// - Loads the project URL and anon key from `--dart-define`
//   values: `--dart-define-from-file=.env.json` for local dev,
//   `--dart-define` from GitHub Actions secrets in CI/release
//   (R-315). There is no `.env` file loading anymore: the old
//   flutter_dotenv load silently failed (the file was never a
//   bundled asset) and left the app offline in dev.
// - Initializes the Supabase client AFTER the permission gate passes
//   (see lib/supabase/supabase_bootstrap.dart). No sync starts before
//   all four permissions are granted (R-021).
// - Offline-first: local storage is always the source of truth. This
//   service only uploads outbox entries when the internet is up; a
//   failed upload stays queued and is retried later (D-008).
//
// Security note (D-033, replaces D-012): Row Level Security is enabled on every table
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
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:paradise/supabase/clock_skew.dart';
import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/supabase/paradise_supabase_url.dart';
import 'package:paradise/sync/data_epoch.dart';
import 'package:paradise/sync/sync_outbox.dart';

// The project URL moved to paradise_supabase_url.dart (R-328) and is
// re-exported here so existing imports keep resolving.
export 'package:paradise/supabase/paradise_supabase_url.dart'
    show paradiseSupabaseUrl;

/// Entries per sync-ingest request (R-316): sync-ingest accepts
/// an array, so the queue uploads in batches instead of one
/// request per entry. 25 keeps the signed body small on a slow
/// network while cutting the request count (and the per-request
/// proof/device/nonce round-trips on the server) by an order of
/// magnitude for a long queue.
const int syncIngestBatchSize = 25;

/// Thrown by [SupabaseService] batch uploads when sync-ingest
/// rejects a batch. The HTTP [status] is kept (unlike a plain
/// [Exception]) so the uploader can tell a 400 validation
/// rejection — one bad entry, isolated by re-sending one by
/// one — apart from a 401/500, where re-sending would fail the
/// same way. Null when the call failed before any HTTP response
/// arrived.
class SyncIngestException implements Exception {
  const SyncIngestException(
    this.message, {
    this.status,
    this.entrySpecific = false,
  });

  final String message;
  final int? status;

  /// True when the failure is about the sent entry's own
  /// payload (a 400 validation rejection, or a response that
  /// does not confirm that single entry), not about the
  /// connection, the device proof or the server as a whole.
  /// Only entry-specific failures count toward outbox
  /// quarantine (see OutboxEntry.quarantineThreshold); a 401,
  /// a 500 or a network failure must never quarantine an
  /// innocent entry (audit Batch 1, item 6).
  final bool entrySpecific;

  @override
  String toString() => 'sync-ingest failed (status $status): $message';
}

/// Outcome of one code-word registration attempt (R-369).
enum CodeWordRegistrationResult {
  /// The server registered (or re-confirmed) this device.
  registered,

  /// The server refused: wrong code word, or too many attempts.
  /// One generic outcome on purpose — the server answers every
  /// failure with the same 401, and the UI shows one generic
  /// Persian error, so there is no oracle to learn from.
  wrongCode,

  /// No answer at all (offline, timeout, server error, no anon
  /// key configured): the UI explains a connection is needed
  /// for this one registration.
  unavailable,
}

/// Loads settings and owns the Supabase client. Call [initialize] once,
/// after the permission gate passes.
class SupabaseService {
  SupabaseService._();
  static final SupabaseService instance = SupabaseService._();

  bool _initialized = false;

  /// True once [initialize] has succeeded.
  bool get isInitialized => _initialized;

  /// Whether Supabase is really connected right now (R-244,
  /// audit F-34): LIVE state, not a latch. True after a
  /// successful connect or any successful signed call; false
  /// again the moment a call fails at the network layer (no
  /// HTTP response) or a recheck probe fails. The persistent
  /// notification reads this, so «متصل» is only claimed while
  /// it is true. An HTTP error response (401/400/500) proves
  /// the path works and does NOT clear it.
  static final ValueNotifier<bool> isConnected = ValueNotifier(false);

  /// Records a successful server round-trip (F-34).
  static void noteServerReachable() {
    lastSuccessfulConnectAt = DateTime.now();
    if (!isConnected.value) isConnected.value = true;
  }

  /// Records a network-layer failure: no HTTP response at
  /// all (F-34). The bootstrap reconnect loop and the
  /// notification refresher listen for this flip.
  static void noteServerUnreachable() {
    if (isConnected.value) isConnected.value = false;
  }

  /// Rechecks reachability after a drop (F-34): when already
  /// initialized, [initialize] alone would claim success
  /// forever, so the bootstrap calls this instead — a real
  /// probe decides, and [isConnected] follows it.
  Future<bool> recheckConnection({
    Future<bool> Function()? reachabilityProbe,
  }) async {
    if (!_initialized) return initialize(reachabilityProbe: reachabilityProbe);
    bool reachable;
    try {
      reachable = await (reachabilityProbe ?? _probeReachable)()
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      reachable = false;
    }
    if (reachable) {
      noteServerReachable();
      lastErrorKind = null;
    } else {
      noteServerUnreachable();
      lastErrorKind = 'unreachable';
    }
    lastAttemptAt = DateTime.now();
    connectAttempts++;
    _noteDiagnostics();
    return reachable;
  }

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
  /// blocked), 'no_key' (no anon key configured), 'clock_skew'
  /// (the phone clock is so far from the server clock that the
  /// proof falls outside its 300-second window — see
  /// [ClockSkew]) or 'failed' (any other error); null means the
  /// last attempt succeeded (or no attempt has run yet).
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
  /// Clears the connected flag and connection diagnostics for
  /// a wipe/reset (audit F-31): the device registration is
  /// deleted by the wipe, so post-wipe UI must not claim
  /// «متصل» for a deregistered device or keep the old
  /// registration's diagnostics. The initialized client itself
  /// stays (it holds no user data); the next real connect
  /// re-records everything. Clock skew is cleared separately
  /// by the wipe (ClockSkew.reset).
  static void resetConnectionStateForWipe() {
    lastAttemptAt = null;
    lastSuccessfulConnectAt = null;
    lastErrorKind = null;
    connectAttempts = 0;
    isConnected.value = false;
    _noteDiagnostics();
  }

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
  /// routing, not the server. 'clock_skew' (P-11) is a 401
  /// rejection while the measured server/local clock skew is
  /// beyond the proof window: the phone clock is wrong, not the
  /// key — without the skew condition a 401 stays 'failed', so a
  /// bad key is never misreported as a clock problem. Pass
  /// [clockSkewBeyondWindow] from [ClockSkew.isBeyondProofWindow]
  /// at the call site; tests pass it directly.
  static String errorKindFor(
    Object error, {
    bool timedOut = false,
    bool clockSkewBeyondWindow = false,
  }) {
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
    if ((text.contains('401') || text.contains('unauthorized')) &&
        clockSkewBeyondWindow) {
      return 'clock_skew';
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

  /// Reads a setting from `--dart-define` only (R-315): local
  /// dev passes `--dart-define-from-file=.env.json`, CI/release
  /// pass `--dart-define` from GitHub Actions secrets. There is
  /// no `.env` fallback anymore — flutter_dotenv is gone.
  ///
  /// CONST-CONTEXT FIX (R-331, D-103): a
  /// `String.fromEnvironment(key)` call with a VARIABLE key is not
  /// resolved at compile time in AOT release builds — it returns
  /// '' at runtime, so every release APK ever shipped saw no key
  /// at all (binary-proven: no JWT inside any shipped libapp.so)
  /// and stayed 'no_key' offline forever, while JIT debug runs read
  /// the same defines fine (that is exactly why local dev runs
  /// connected but the owner's phone never did). The lookups are
  /// now CONST declarations, which the compiler evaluates at
  /// compile time and bakes into the snapshot.
  static const String _urlDefine = String.fromEnvironment('SUPABASE_URL');
  static const String _anonKeyDefine = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
  );

  String? _setting(String key) {
    switch (key) {
      case 'SUPABASE_URL':
        return _urlDefine.isEmpty ? null : _urlDefine;
      case 'SUPABASE_ANON_KEY':
        return _anonKeyDefine.isEmpty ? null : _anonKeyDefine;
    }
    return null;
  }

  /// Initializes Supabase. Returns false instead of throwing when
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
  /// health endpoint (10 seconds). A CLEAN probe failure — no
  /// route, DNS dead, connection refused — returns false fast,
  /// without burning 30 seconds on GoTrue. But a probe that merely
  /// TIMES OUT is no longer a verdict (R-328): on the owner's own
  /// network path (Iran + VPN) a real answer can take longer than
  /// the probe's 10 seconds, and treating that as "unreachable"
  /// made the retry loop skip the heavy initialize forever — the
  /// notification stayed honestly-but-wrongly on "آفلاین" while a
  /// 15-second connect would have succeeded. So a timed-out probe
  /// still falls through to `Supabase.initialize`, which has its
  /// own 30-second cap (and the bootstrap's 60-second outer cap).
  /// Every attempt records its result in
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
    bool timedOut = false;
    try {
      reachable = await probe().timeout(const Duration(seconds: 10));
    } on TimeoutException {
      reachable = false;
      timedOut = true;
    } catch (_) {
      reachable = false;
    }
    // A clean refusal is a real verdict: offline fast (see the
    // doc above). A probe that merely timed out is NOT proof the
    // path is down (R-328) — fall through and try the heavy
    // initialize, bounded by its own 30-second timeout.
    if (!reachable && !timedOut) {
      lastErrorKind = 'unreachable';
      _noteDiagnostics();
      return false;
    }
    final url = _setting('SUPABASE_URL') ?? paradiseSupabaseUrl;
    final anonKey = _setting('SUPABASE_ANON_KEY');
    if (anonKey == null || anonKey.isEmpty) {
      lastErrorKind = 'no_key';
      _noteDiagnostics();
      return false;
    }
    try {
      await Supabase.initialize(
        url: url,
        anonKey: anonKey,
      ).timeout(const Duration(seconds: 30));
    } on TimeoutException {
      lastErrorKind = 'timeout';
      _noteDiagnostics();
      return false;
    } catch (e) {
      lastErrorKind = errorKindFor(
        e,
        clockSkewBeyondWindow: ClockSkew.isBeyondProofWindow,
      );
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
  /// The response's `Date` header also measures the server/local
  /// clock skew (P-11, see [ClockSkew]): the probe is the one
  /// plain-HTTP call the app makes, so it is the only place a
  /// server timestamp is visible before any signed call.
  Future<bool> _probeReachable() async {
    final client = HttpClient();
    try {
      client.connectionTimeout = const Duration(seconds: 10);
      final request = await client
          .getUrl(Uri.parse('$paradiseSupabaseUrl/auth/v1/health'))
          .timeout(const Duration(seconds: 10));
      final response = await request.close().timeout(
            const Duration(seconds: 10),
          );
      final dateHeader = response.headers.value(HttpHeaders.dateHeader);
      if (dateHeader != null) {
        try {
          ClockSkew.recordServerDate(HttpDate.parse(dateHeader));
        } catch (_) {
          // An unparsable Date header leaves the previous skew
          // in place; reachability is unaffected.
        }
      }
      await response.drain<void>().timeout(const Duration(seconds: 5));
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Uploads every queued outbox entry through the `sync-ingest`
  /// Edge Function, oldest first, in batches of
  /// [syncIngestBatchSize] (R-316). The function validates each
  /// entry and writes it with the service_role key (D-033); the
  /// app itself never writes to the tables directly, because RLS
  /// with no permissive policies rejects anon-key writes by
  /// design. An entry is removed from the local queue only after
  /// the function confirms it (applied, or skipped because a
  /// re-sent SMS was already stored). A failed entry stays queued
  /// with a growing attempt count (see lib/sync/sync_outbox.dart).
  /// Exception (R-269): a legacy entry the server no longer
  /// accepts ('person', or a 'delete' for the dropped 'people'
  /// table) is DROPPED, not retried — sync-ingest v6 rejects it
  /// with a clean 400, and retrying it forever only grew its
  /// attempt count and re-fired the repeated-failure notification.
  ///
  /// Batching (R-316): one signed request carries up to 25
  /// entries and the response's per-batch {applied, skipped}
  /// confirms them all at once. The server validates a batch
  /// all-or-nothing — one bad entry rejects the whole request
  /// with 400 and nothing is applied — so a 400 (or a response
  /// whose applied+skipped does not cover the batch) falls back
  /// to sending the batch one entry at a time: the valid entries
  /// apply and the bad one stays queued. An entry-specific
  /// rejection (400) no longer stops the run (audit Batch 1,
  /// item 6): later entries still upload in the same run, the
  /// bad entry is retried on later runs, and after
  /// [OutboxEntry.quarantineThreshold] entry-specific failures
  /// it is quarantined — skipped for a day, kept stored and
  /// still counted as pending, never silently dropped — so one
  /// permanently-failing entry cannot block the queue forever.
  /// A 401, 500 or network failure does NOT fall back and DOES
  /// stop the run: singles would fail the same way, so only the
  /// head entry takes a failed attempt. Re-sending is safe either
  /// way: entries upsert by id and transactions ignore on
  /// sms_hash conflict, so an already-applied entry comes back
  /// as skipped, never duplicated.
  ///
  /// Device registration FIRST (D-033, R-285): the device key is
  /// registered before any entry is sent, and every batch is
  /// sent SIGNED (see [_ingestBatch]) — sync-ingest verifies the
  /// device HMAC proof and answers 401 without it, so the old
  /// unsigned invoke could never upload anything even after
  /// registration. When registration fails the entries stay
  /// queued untouched (no attempt is burned on calls the server
  /// would reject); the next attempt retries the registration.
  /// [registerDevice] and [ingestEntries] are injectable so
  /// tests can prove the register → upload → queue-drains order
  /// without a Supabase connection.
  ///
  /// Repeated failure (R-020): when an entry reaches exactly 3
  /// failed attempts, [onRepeatedSyncFailure] is called once with
  /// the number of entries that just hit the threshold in this
  /// run, so the owner can be notified. Attempts only grow while
  /// the device is online — the scheduler never attempts an
  /// upload while offline — so the notification means "the server
  /// rejected it", not "there is no internet".
  ///
  /// Returns the number of entries confirmed in this run.
  Future<int> uploadOutbox(
    SyncOutbox outbox, {
    Future<bool> Function()? registerDevice,
    Future<Map<String, dynamic>> Function(List<OutboxEntry> entries)?
        ingestEntries,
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
    _dropLegacyEntries(outbox);
    if (!_initialized || DataEpoch.isQuiesced) {
      // F-14: no upload starts during a wipe quiesce.
      return 0;
    }
    final epoch = DataEpoch.capture();
    // Device authentication (D-033): no signed call succeeds
    // before the key is registered. A failure here only delays
    // the upload: the entries stay queued, with no attempt
    // burned on calls the server would reject with 401.
    final register = registerDevice ?? ensureDeviceRegistered;
    if (!await register()) {
      return 0;
    }
    final ingest = ingestEntries ?? _ingestBatch;
    var confirmed = 0;
    var newlyRepeated = 0;
    // Entries that already failed entry-specifically in THIS
    // run: they stay queued for a later run and must not be
    // re-batched (and re-failed) again here, or the loop would
    // spin on them while later entries wait.
    final attemptedThisRun = <String>{};
    while (outbox.pendingCount > 0) {
      // F-14: a wipe began mid-run; send nothing more from the
      // wiped data set. Batches already in flight are rejected
      // by the server wipe guard or deleted by the wipe.
      if (!DataEpoch.isCurrent(epoch)) break;
      // A legacy entry enqueued while this run is already going
      // is dropped the same way, never uploaded (R-269).
      _dropLegacyEntries(outbox);
      final nowMillis = DateTime.now().millisecondsSinceEpoch;
      final batch = outbox.entries
          .where(
            (entry) =>
                // The attempted key is id+payloadHash (recorded in
                // _uploadSingles): checking the bare id here never
                // matched, so one server-rejected entry was
                // re-batched and re-failed inside the SAME run
                // until it burned all 5 attempts and quarantined
                // for 24h in seconds (owner report 2026-12-16:
                // a permanent unexplained «۱ در انتظار ارسال»).
                // Payload-aware, so an edit made mid-run still
                // uploads in this run.
                !attemptedThisRun
                    .contains('${entry.id}|${entry.payloadHash}') &&
                !entry.isQuarantinedAt(nowMillis),
          )
          .take(syncIngestBatchSize)
          .toList();
      if (batch.isEmpty) {
        // Everything left is quarantined or already failed in
        // this run: kept stored, retried on a later run.
        break;
      }
      final result = await _uploadBatch(
        outbox,
        batch,
        ingest,
        attemptedThisRun,
        epoch,
      );
      confirmed += result.confirmed;
      newlyRepeated += result.newlyRepeated;
      if (result.stopped) {
        break;
      }
    }
    _notifyRepeatedFailure(newlyRepeated);
    return confirmed;
  }

  /// Removes every legacy entry the server no longer accepts
  /// (see [isLegacyDroppedEntry]).
  void _dropLegacyEntries(SyncOutbox outbox) {
    for (final entry in List.of(outbox.entries)) {
      if (isLegacyDroppedEntry(entry)) {
        outbox.removeConfirmedExact(entry);
      }
    }
  }

  /// Uploads one batch and reports how many entries it
  /// confirmed, how many just hit the repeated-failure
  /// threshold, and whether the run must stop. A batch whose
  /// applied+skipped covers every entry confirms the whole
  /// batch at once; anything else falls back to one-by-one
  /// sends (see [_uploadSingles]).
  Future<({int confirmed, int newlyRepeated, bool stopped})> _uploadBatch(
    SyncOutbox outbox,
    List<OutboxEntry> batch,
    Future<Map<String, dynamic>> Function(List<OutboxEntry> entries) ingest,
    Set<String> attemptedThisRun,
    int epoch,
  ) async {
    try {
      final data = await ingest(batch);
      final applied = data['applied'];
      final skipped = data['skipped'];
      if (applied is int &&
          skipped is int &&
          applied + skipped >= batch.length) {
        // F-14: a wipe began during the flight; the queue was
        // cleared and must not be rewritten by this completion.
        if (!DataEpoch.isCurrent(epoch)) {
          return (confirmed: 0, newlyRepeated: 0, stopped: true);
        }
        for (final entry in batch) {
          // Exact-payload confirmation (audit F-11): an edit
          // made during the flight stays queued.
          outbox.removeConfirmedExact(entry);
        }
        return (confirmed: batch.length, newlyRepeated: 0, stopped: false);
      }
      // A partial (or malformed) confirmation: the server
      // applies a batch all-or-nothing, so this response cannot
      // be trusted as a whole — re-send one by one to isolate
      // which entries actually applied.
      return await _uploadSingles(
          outbox, batch, ingest, attemptedThisRun, epoch);
    } on SyncIngestException catch (e) {
      if (e.status == 400) {
        // One bad entry rejected the whole batch: isolate it
        // with single sends.
        return await _uploadSingles(
            outbox, batch, ingest, attemptedThisRun, epoch);
      }
      // 401, 500 or any other rejection: singles would fail the
      // same way, so only the head entry takes a failed attempt
      // and the run stops. A 401 while the clock skew is beyond
      // the proof window is recorded as a clock problem (P-11).
      _noteClockSkewIf401(e);
      if (!DataEpoch.isCurrent(epoch)) {
        return (confirmed: 0, newlyRepeated: 0, stopped: true);
      }
      await outbox.markFailed(
        batch.first.id,
        e.toString(),
        expectedPayloadJson: batch.first.payloadJson,
      );
      final repeated =
          reachesRepeatedFailureThreshold(batch.first.attempts) ? 1 : 0;
      return (confirmed: 0, newlyRepeated: repeated, stopped: true);
    } catch (e) {
      // Offline or any other failure before a response: same as
      // above — the head entry takes the failed attempt and the
      // run stops. A stale (pre-wipe) completion mutates
      // nothing: the queue was cleared by the wipe (F-14).
      if (!DataEpoch.isCurrent(epoch)) {
        return (confirmed: 0, newlyRepeated: 0, stopped: true);
      }
      await outbox.markFailed(
        batch.first.id,
        e.toString(),
        expectedPayloadJson: batch.first.payloadJson,
      );
      final repeated =
          reachesRepeatedFailureThreshold(batch.first.attempts) ? 1 : 0;
      return (confirmed: 0, newlyRepeated: repeated, stopped: true);
    }
  }

  /// Uploads [batch] one entry at a time, in order. Used after a
  /// batch 400, so one bad entry can be isolated, and after a
  /// partial batch response. An entry-specific rejection (400,
  /// or a response that does not confirm that entry) keeps the
  /// entry queued, records it in [attemptedThisRun] so this run
  /// does not retry it, and CONTINUES with the later entries —
  /// one permanently-failing entry must not block the queue
  /// (audit Batch 1, item 6). Any other failure (401, 500,
  /// network) stops the run: later entries would fail the same
  /// way. Returns how many entries were confirmed, how many
  /// just hit the repeated-failure threshold or quarantine,
  /// and whether the run stopped early.
  Future<({int confirmed, int newlyRepeated, bool stopped})> _uploadSingles(
    SyncOutbox outbox,
    List<OutboxEntry> batch,
    Future<Map<String, dynamic>> Function(List<OutboxEntry> entries) ingest,
    Set<String> attemptedThisRun,
    int epoch,
  ) async {
    var confirmed = 0;
    var newlyRepeated = 0;
    for (final entry in batch) {
      if (!DataEpoch.isCurrent(epoch)) {
        return (
          confirmed: confirmed,
          newlyRepeated: newlyRepeated,
          stopped: true
        );
      }
      if (!outbox.entries.any((e) => e.id == entry.id)) {
        continue;
      }
      try {
        final data = await ingest([entry]);
        final applied = data['applied'];
        final skipped = data['skipped'];
        if (applied is! int || skipped is! int || applied + skipped < 1) {
          throw const SyncIngestException(
            'sync-ingest did not confirm the entry',
            entrySpecific: true,
          );
        }
        if (!DataEpoch.isCurrent(epoch)) {
          return (
            confirmed: confirmed,
            newlyRepeated: newlyRepeated,
            stopped: true
          );
        }
        outbox.removeConfirmedExact(entry);
        confirmed++;
      } catch (e) {
        // Keep the entry queued for a later retry. Never delete
        // on failure.
        if (e is SyncIngestException) {
          _noteClockSkewIf401(e);
        }
        final entrySpecific =
            e is SyncIngestException && (e.entrySpecific || e.status == 400);
        final quarantined = await outbox.markFailed(
          entry.id,
          e.toString(),
          entrySpecific: entrySpecific,
          expectedPayloadJson: entry.payloadJson,
        );
        if (reachesRepeatedFailureThreshold(entry.attempts) || quarantined) {
          newlyRepeated++;
        }
        if (quarantined) {
          // Surfaced, never silent: the entry stays stored and
          // pending, the owner gets the sync-problem
          // notification through the repeated-failure hook, and
          // this log line names the entry (never its payload).
          debugPrint(
            'SupabaseService: outbox entry ${entry.id} '
            '(${entry.entity}) quarantined after '
            '${entry.attempts + 1} failed attempts; kept queued '
            'and retried after the quarantine expires.',
          );
        }
        if (entrySpecific) {
          attemptedThisRun.add('${entry.id}|${entry.payloadHash}');
          continue;
        }
        return (
          confirmed: confirmed,
          newlyRepeated: newlyRepeated,
          stopped: true,
        );
      }
    }
    return (confirmed: confirmed, newlyRepeated: newlyRepeated, stopped: false);
  }

  /// Records a 'clock_skew' diagnostic when [error] is a 401
  /// rejection and the measured clock skew is beyond the proof
  /// window (P-11): the phone clock is wrong, and the owner
  /// needs that explanation in Settings instead of a generic
  /// "failed". Never throws.
  void _noteClockSkewIf401(SyncIngestException error) {
    if (error.status == 401 && ClockSkew.isBeyondProofWindow) {
      lastErrorKind = 'clock_skew';
      _noteDiagnostics();
    }
  }

  /// Signs and sends a batch of outbox entries to sync-ingest
  /// (D-033) and returns the response object. The body is signed
  /// with the device key (exact JSON string, sent verbatim) so
  /// the server's HMAC over the raw body matches; without the
  /// proof headers sync-ingest answers 401. Throws
  /// [SyncIngestException] (with the HTTP status) on a non-200
  /// status or a non-object response, so the caller keeps the
  /// entries queued.
  Future<Map<String, dynamic>> _ingestBatch(List<OutboxEntry> entries) async {
    // Path-bound proof (R-357 transition): sync-ingest is signed
    // like every other endpoint now; the server still accepts
    // the old pathless form from v1.9.11 clients in the field.
    final signed = await DeviceAuth().signedCall(
      {
        'entries': [
          for (final entry in entries)
            {
              'entity': entry.entity,
              'entity_id': entry.entityId,
              'payload': jsonDecode(entry.payloadJson),
            },
        ],
      },
      functionName: 'sync-ingest',
    );
    late final FunctionResponse response;
    try {
      // F-32: same 30 s bound as every sibling invoke — a hung
      // ingest must not wedge the coordinator forever.
      response = await client.functions
          .invoke(
            'sync-ingest',
            body: signed.bodyJson,
            headers: signed.headers,
          )
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      noteServerUnreachable();
      throw const SyncIngestException(
        'sync-ingest timed out',
        status: null,
      );
    } on FunctionException catch (e) {
      // Status 0 = no HTTP response: the path is down (F-34).
      if (e.status == 0) {
        noteServerUnreachable();
      } else {
        noteServerReachable();
      }
      // functions_client 2.7+ throws on every non-2xx status
      // instead of returning it (D-109): the status arrives here,
      // on the exception, and keeps SyncIngestException's contract
      // (a 400 isolates a bad entry, a 401/500 stops the run) —
      // exactly as before the client library changed its mind.
      // FunctionsFetchException (no response at all) carries
      // status 0 and is reported with a null status.
      throw SyncIngestException(
        'sync-ingest rejected the batch (status ${e.status})',
        status: e.status == 0 ? null : e.status,
      );
    }
    noteServerReachable();
    if (response.status != 200) {
      throw SyncIngestException(
        'sync-ingest did not confirm the batch '
        '(status ${response.status})',
        status: response.status,
      );
    }
    final data = response.data;
    if (data is! Map<String, dynamic>) {
      throw SyncIngestException(
        'sync-ingest returned a non-object response',
        status: response.status,
      );
    }
    // Anchor the device clock to server time (R-357).
    final serverTime = data['server_time'];
    if (serverTime is String) {
      final parsed = DateTime.tryParse(serverTime);
      if (parsed != null) ClockSkew.recordServerDate(parsed);
    }
    return data;
  }

  /// Registers (or rotates) the device sync key on the server
  /// (D-033, F-08): pin-register confirms the device's random
  /// sync key from secure storage (a legacy install's PIN-derived
  /// key until it migrates), so the protected functions accept
  /// this device's proofs. Best-effort and idempotent: when the key is already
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
        // Already registered: finish any staged rotation
        // (legacy migration, PIN change, 180-day age — F-37)
        // in the background of this call. Best-effort: a failed
        // rotation keeps the old key signing.
        if (await auth.keyRotationDue &&
            await auth.loadPendingKeyHex() == null) {
          await auth.rotateKeyForPinChange();
        }
        await _tryMigrateSyncKey();
        return true;
      }
      // R-369: a never-registered device registers ONLY with
      // the owner code word, asked for on the first-run screen.
      // The lazy sync-time path must not fire codeless attempts
      // (they can only fail now, and must not burn the server's
      // attempt quota). A staged rotation (prev key present)
      // still goes through below with its proof.
      if (await auth.codeWordRequired) {
        return false;
      }
      final keyHex = await auth.loadKeyHex();
      if (keyHex == null) {
        return false;
      }
      // The body is passed so the legacy rotation fallback (if
      // it runs) can bind its proof to this exact body (P-02).
      final bodyJson = jsonEncode({
        'syncKeyHex': keyHex,
        'label': Platform.isWindows ? 'ویندوز' : 'گوشی',
        'platform': Platform.operatingSystem,
      });
      final rotation = await auth.rotationHeaders(bodyJson: bodyJson);
      final response = await client.functions.invoke(
        'pin-register',
        body: bodyJson,
        headers: {'Content-Type': 'application/json', ...rotation},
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

  /// Registers THIS device with the owner code word (R-369):
  /// the first-run gate, before PIN setup. Deliberately a plain
  /// HTTPS call, not the Supabase client: SupabaseBootstrap only
  /// mounts after unlock, and registration must happen before
  /// the PIN exists. The device key is generated first
  /// ([DeviceAuth.ensureDeviceKey]); the code word is sent once
  /// over HTTPS and never stored or logged. On success the
  /// local registration flag is set, so this device never sees
  /// the code-word screen again. Never throws.
  Future<CodeWordRegistrationResult> registerDeviceWithCodeWord(
    String codeWord,
  ) async {
    final anonKey = _setting('SUPABASE_ANON_KEY');
    if (anonKey == null || anonKey.isEmpty) {
      return CodeWordRegistrationResult.unavailable;
    }
    final url = _setting('SUPABASE_URL') ?? paradiseSupabaseUrl;
    final auth = DeviceAuth();
    final String keyHex;
    final String deviceId;
    try {
      keyHex = await auth.ensureDeviceKey();
      deviceId = await auth.deviceId;
    } catch (_) {
      return CodeWordRegistrationResult.unavailable;
    }
    final bodyJson = jsonEncode({
      'syncKeyHex': keyHex,
      'label': Platform.isWindows ? 'ویندوز' : 'گوشی',
      'platform': Platform.operatingSystem,
      'codeWord': codeWord,
    });
    final client = HttpClient();
    try {
      client.connectionTimeout = const Duration(seconds: 15);
      final request = await client
          .postUrl(Uri.parse('$url/functions/v1/pin-register'))
          .timeout(const Duration(seconds: 30));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $anonKey');
      request.headers.set('apikey', anonKey);
      request.headers.contentType = ContentType.json;
      request.headers.set('X-Sync-Device', deviceId);
      request.write(bodyJson);
      final response =
          await request.close().timeout(const Duration(seconds: 30));
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      noteServerReachable();
      if (response.statusCode == 401) {
        return CodeWordRegistrationResult.wrongCode;
      }
      if (response.statusCode != 200) {
        return CodeWordRegistrationResult.unavailable;
      }
      final data = jsonDecode(text);
      final ok = data is Map &&
          (data['registered'] == true || data['rotated'] == true);
      if (!ok) return CodeWordRegistrationResult.unavailable;
      await auth.markRegistered(true);
      return CodeWordRegistrationResult.registered;
    } catch (_) {
      // Offline / timeout / malformed answer: one plain outcome,
      // the code word is never in any log or error.
      return CodeWordRegistrationResult.unavailable;
    } finally {
      client.close();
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
      final legacyKey = await auth.loadPrevKeyHex() ?? await auth.loadKeyHex();
      if (legacyKey == null) return;
      final pending = await auth.beginKeyMigration();
      if (pending == null) return;
      final bodyJson = jsonEncode({'syncKeyHex': pending});
      final headers = await auth.rotationHeadersForOldKey(legacyKey, bodyJson);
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
