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

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:paradise/supabase/device_auth.dart';
import 'package:paradise/sync/sync_outbox.dart';

/// The new Paradise-Flutter project. The URL is public; the anon key is
/// a publishable key that must still never be committed (see .env).
const String paradiseSupabaseUrl =
    'https://rswkfachflzbpzzhhesg.supabase.co';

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
  String? _setting(String key) {
    final fromDefine = String.fromEnvironment(key);
    if (fromDefine.isNotEmpty) {
      return fromDefine;
    }
    final fromEnv = dotenv.env[key];
    if (fromEnv != null && fromEnv.isNotEmpty) {
      return fromEnv;
    }
    return null;
  }

  /// Loads `.env` if it exists (it does not exist on CI) and
  /// initializes Supabase. Returns false instead of throwing when
  /// there is no internet or no key, so the app keeps working
  /// offline (R-019). The caller must check the return value.
  ///
  /// Timeout (R-028, D-015): both the `.env` load and
  /// `Supabase.initialize()` are wrapped in 8-second timeouts.
  /// `Supabase.initialize()` (GoTrue session restore) can hang
  /// indefinitely on a slow or blocked network — the owner saw
  /// exactly that on v0.1.0, a bare spinner forever after the
  /// permission gate. A timeout returns false like any other
  /// failure, so the app opens offline instead of hanging.
  Future<bool> initialize() async {
    if (_initialized) {
      return true;
    }
    try {
      await dotenv
          .load(fileName: '.env')
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // No local .env file (for example on CI), or the load timed
      // out: fall back to --dart-define values. Missing keys are
      // handled below.
    }
    final url = _setting('SUPABASE_URL') ?? paradiseSupabaseUrl;
    final anonKey = _setting('SUPABASE_ANON_KEY');
    if (anonKey == null || anonKey.isEmpty) {
      return false;
    }
    try {
      await Supabase.initialize(url: url, anonKey: anonKey)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      return false;
    }
    _initialized = true;
    isConnected.value = true;
    return true;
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
        return true;
      }
      final keyHex = await auth.loadKeyHex();
      if (keyHex == null) {
        return false;
      }
      final rotation = await auth.rotationHeaders();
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
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  Future<int> uploadOutbox(SyncOutbox outbox) async {
    if (!_initialized) {
      return 0;
    }
    // Device authentication (D-033): no signed call succeeds
    // before the key is registered. A failure here only delays
    // the upload: the entries stay queued.
    await ensureDeviceRegistered();
    var confirmed = 0;
    var newlyRepeated = 0;
    while (true) {
      final entry = outbox.next;
      if (entry == null) {
        return confirmed;
      }
      try {
        final payload = jsonDecode(entry.payloadJson);
        final response = await client.functions.invoke(
          'sync-ingest',
          body: {
            'entries': [
              {
                'entity': entry.entity,
                'entity_id': entry.entityId,
                'payload': payload,
              },
            ],
          },
        );
        // The function answers {applied, skipped, errors}. A single
        // valid entry is either applied (1) or skipped (1, because
        // its sms_hash was already stored); anything else means the
        // entry was not confirmed and must stay queued.
        final data = response.data;
        final applied = data is Map ? data['applied'] : null;
        final skipped = data is Map ? data['skipped'] : null;
        if (response.status != 200 ||
            applied is! int ||
            skipped is! int ||
            applied + skipped < 1) {
          throw Exception(
            'sync-ingest did not confirm the entry '
            '(status ${response.status})',
          );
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
