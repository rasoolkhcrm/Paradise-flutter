// Supabase wiring for Paradise-Flutter (R-006, R-008, R-019, D-009).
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
// Security note: Row Level Security is enabled on every table in the
// new Paradise-Flutter project and there are deliberately NO permissive
// policies yet, so an anon-key upload is currently rejected by the
// database and the entry stays queued. That is the secure default.
// Authenticated policies (or an Edge Function write path) are a later
// phase; do NOT "fix" this by adding a public policy. See
// supabase/migrations/20261210000001_core_schema.sql and STATUS.md.

import 'dart:convert';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../sync/sync_outbox.dart';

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
  Future<bool> initialize() async {
    if (_initialized) {
      return true;
    }
    try {
      await dotenv.load(fileName: '.env');
    } catch (_) {
      // No local .env file (for example on CI): fall back to
      // --dart-define values. Missing keys are handled below.
    }
    final url = _setting('SUPABASE_URL') ?? paradiseSupabaseUrl;
    final anonKey = _setting('SUPABASE_ANON_KEY');
    if (anonKey == null || anonKey.isEmpty) {
      return false;
    }
    try {
      await Supabase.initialize(url: url, anonKey: anonKey);
    } catch (_) {
      return false;
    }
    _initialized = true;
    return true;
  }

  /// Uploads every queued outbox entry to the `sync_outbox` table,
  /// oldest first. An entry is removed from the local queue only
  /// after Supabase confirms it. A failed entry stays queued with a
  /// growing attempt count (see lib/sync/sync_outbox.dart).
  ///
  /// Returns the number of entries confirmed in this run.
  Future<int> uploadOutbox(SyncOutbox outbox) async {
    if (!_initialized) {
      return 0;
    }
    var confirmed = 0;
    while (true) {
      final entry = outbox.next;
      if (entry == null) {
        return confirmed;
      }
      try {
        final payload = jsonDecode(entry.payloadJson);
        await client.from('sync_outbox').insert({
          'entity': entry.entity,
          'entity_id': entry.entityId,
          'payload': payload,
          'status': 'pending',
        });
        outbox.removeConfirmed(entry.id);
        confirmed++;
      } catch (e) {
        // Offline, RLS rejection, or any other failure: keep the
        // entry queued for a later retry. Never delete on failure.
        outbox.markFailed(entry.id, e.toString());
        return confirmed;
      }
    }
  }
}
