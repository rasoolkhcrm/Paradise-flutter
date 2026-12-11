// In-memory fake for [SecureKeyStore] (see
// lib/supabase/device_auth.dart), so tests can drive secure
// storage without the platform plugin — the real store has no
// implementation under widget tests.
//
// Shared by the PIN-store, background-gate, corrupt-PIN and
// device-auth tests: they all need the same fake type, and a
// record written through one store must be visible to another
// store sharing the same fake instance.

import 'package:paradise/supabase/device_auth.dart';

/// A [SecureKeyStore] backed by a plain map.
class MemorySecureKeyStore implements SecureKeyStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// A [SecureKeyStore] whose every call throws, to prove a broken
/// secure store fails closed (or falls back to the legacy copy)
/// instead of crashing.
class ThrowingSecureKeyStore implements SecureKeyStore {
  @override
  Future<String?> read(String key) async {
    throw Exception('secure storage read failed');
  }

  @override
  Future<void> write(String key, String value) async {
    throw Exception('secure storage write failed');
  }

  @override
  Future<void> delete(String key) async {
    throw Exception('secure storage delete failed');
  }
}
