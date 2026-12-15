// PIN authentication — pure Dart logic (R-014, D-022, R-313, R-314).
//
// The app opens only with the owner's PIN. The PIN itself is never
// stored: only a salted PBKDF2-SHA256 hash is kept, in secure
// storage (see pin_store.dart), never in a committed file.
// This file has no Flutter imports, so the logic is testable with
// the Dart SDK alone (`dart test test/pin_auth_test.dart`).
//
// Rules (matching the old Paradise pin-auth Edge Function, old
// R-211, read-only reference):
//   - PIN is 4-8 digits. Persian and Arabic-Indic digits are
//     normalized to Latin digits before anything else, so a PIN
//     typed with a Persian keyboard still matches.
//   - Hash: PBKDF2-HMAC-SHA256, 600,000 iterations (OWASP target,
//     R-314), 16-byte random salt, 32-byte key. The salt is fresh
//     on every set/change. Records written before R-314 carry
//     100,000 iterations (or no iterations field, which means
//     100,000); a successful verify re-hashes them to the current
//     target, so old records upgrade without asking the owner.
//   - The hash never runs on the UI isolate (P-09): 600,000
//     iterations of pure-Dart HMAC would visibly freeze the lock
//     screen. On Android the platform's native crypto computes it
//     instead (R-343, see pbkdf2_native.dart) — same algorithm,
//     same iterations, same output, roughly ten times faster, so
//     unlocking takes a few hundred milliseconds instead of the
//     ~2 seconds pure Dart needed on the owner's phone. Every
//     other platform, and any native failure, falls back to the
//     pure-Dart worker isolate ([pbkdf2Sha256Async]).
//   - Lockout: 5 wrong attempts in a row lock the PIN screen for
//     30 seconds. A lockout that expires and is followed by 5 more
//     wrong attempts locks again for twice as long (60s, 120s,
//     240s, 480s), capped at 10 minutes. A correct PIN clears the
//     failure count and the lockout growth. The lockout clock is
//     monotonic (R-314): the record keeps the latest time ever
//     seen, so turning the phone clock back cannot shorten a
//     lockout that is already running.
//   - PIN change requires the old PIN, and a wrong old PIN counts
//     toward the same lockout as a wrong unlock attempt.
//   - Corrupt record (F-02): the PIN status is three-state
//     ([PinStatus] absent / valid / corrupt). A stored record
//     that cannot be read — bad JSON, bad structure, unknown
//     version, storage read error — is corrupt, never absent:
//     it cannot be verified, cannot be overwritten by a fresh
//     setup, and the app stays fail-closed behind the recovery
//     screen in lib/auth/pin_lock.dart.
//
// The PIN locks the app on the device AND authenticates sync calls
// server-side (D-033, replaces D-012): every protected Edge Function
// verifies an HMAC proof made with the device sync key, so the anon
// key alone is no longer enough. The PIN hash itself never leaves
// the device.

import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// PBKDF2 iterations for a newly written PIN hash (R-314): the
/// current OWASP recommendation for PBKDF2-HMAC-SHA256 is
/// ~600,000. Tests pass a much smaller number so the suite stays
/// fast.
const int defaultPbkdf2Iterations = 600000;

/// PBKDF2 iterations every record written before R-314 used (and
/// the value assumed for a record with no `iterations` field):
/// the old app's pin-auth function and the old default.
const int legacyPbkdf2Iterations = 100000;

/// Hard ceiling for a stored record's iteration count (audit
/// Low, batch 11): a record claiming more is corrupt, never
/// verified — 10^9 iterations would hang unlock for minutes.
/// The ceiling is generous headroom over the 600,000 target so
/// a future target raise still verifies old records.
const int maxPbkdf2Iterations = 2000000;

/// The record format version written by [PinRecord.toJson].
/// A stored record with any other version is unreadable (F-02):
/// it is treated as corrupt, never migrated silently.
const int pinRecordVersion = 1;

/// Whether a PIN record exists, is readable, or is unreadable
/// (F-02). Three states, not two: the old code collapsed
/// "corrupt" into "absent" (a failed JSON parse returned null,
/// exactly like no record at all), so a damaged record opened
/// the new-PIN setup form and overwrote the old record — unlocking
/// the app, and the old ledger with it, to anyone holding the
/// phone. Only [PinStatus.absent] may show the setup form; a
/// corrupt record stays fail-closed behind the recovery screen
/// (see lib/auth/pin_lock.dart).
enum PinStatus {
  /// No PIN record is stored: first launch, or after a wipe/reset.
  absent,

  /// A readable PIN record is stored (version [pinRecordVersion],
  /// salt and hash present).
  valid,

  /// A record is stored but cannot be read: unreadable JSON,
  /// unexpected structure, an unknown record version, or a
  /// storage read error. The old PIN cannot be verified, so the
  /// app must not open and must not offer a fresh setup.
  corrupt,
}

/// Minimum and maximum PIN length, in digits (old R-211).
const int pinMinLength = 4;
const int pinMaxLength = 8;

/// Wrong attempts in a row before the PIN screen locks.
const int maxPinFailures = 5;

/// First lockout length. Each further lockout doubles, up to
/// [maxLockoutSeconds].
const int baseLockoutSeconds = 30;

/// Longest lockout, in seconds (10 minutes).
const int maxLockoutSeconds = 600;

/// Length of the random salt, in bytes.
const int pinSaltBytes = 16;

/// Length of the derived PBKDF2 key, in bytes.
const int pinKeyBytes = 32;

/// Storage for the PIN record. Implemented by
/// [SecurePinStore] in pin_store.dart; tests use an
/// in-memory fake. One JSON string holds the whole record.
abstract class PinStore {
  /// Reads the stored record JSON, or null when no PIN is set.
  Future<String?> readRecord();

  /// Writes the record JSON. Returns false when the write failed.
  Future<bool> writeRecord(String json);

  /// Deletes the record (PIN forgotten / reset path). Returns false
  /// when the delete failed.
  Future<bool> deleteRecord();
}

/// Result of setting a PIN for the first time.
enum PinSetupResult {
  /// The PIN was stored.
  ok,

  /// The PIN is not 4-8 digits.
  invalidFormat,

  /// The two entries do not match.
  mismatch,

  /// A PIN is already set; use changePin instead.
  alreadySet,

  /// The record could not be saved on the device.
  storageFailed,
}

/// Result of one PIN check.
enum PinVerifyResult {
  /// The PIN is correct.
  ok,

  /// The PIN is wrong; [PinCheck.remainingAttempts] says how many
  /// tries are left before the lockout.
  wrong,

  /// The PIN screen is locked; [PinCheck.retryAfterSeconds] says
  /// how long to wait.
  locked,

  /// No PIN is set yet; the setup screen owns this case.
  notSet,

  /// The entered text is not 4-8 digits.
  invalidFormat,
}

/// Result of changing the PIN.
enum PinChangeResult {
  /// The PIN was changed.
  ok,

  /// The old PIN is wrong; the attempt counted toward the lockout.
  wrongOldPin,

  /// The PIN screen is locked; try again later.
  locked,

  /// The new PIN is not 4-8 digits.
  invalidFormat,

  /// The two new-PIN entries do not match.
  mismatch,

  /// No PIN is set yet; the setup screen owns this case.
  notSet,

  /// The record could not be saved on the device.
  storageFailed,
}

/// Outcome of a PIN verify attempt, with the detail the screen
/// needs to show (tries left, or seconds until the lockout ends).
class PinCheck {
  const PinCheck({
    required this.result,
    this.remainingAttempts = 0,
    this.retryAfterSeconds = 0,
  });

  final PinVerifyResult result;

  /// Wrong attempts left before the lockout (only for
  /// [PinVerifyResult.wrong]).
  final int remainingAttempts;

  /// Seconds until the lockout ends (only for
  /// [PinVerifyResult.locked]).
  final int retryAfterSeconds;
}

/// The stored PIN record: salted hash plus the failure state.
/// Versioned JSON so a future format can migrate instead of
/// crashing on an old record.
class PinRecord {
  const PinRecord({
    required this.saltHex,
    required this.hashHex,
    this.iterations = legacyPbkdf2Iterations,
    this.failedAttempts = 0,
    this.lockedUntilMillis,
    this.lockoutCount = 0,
    this.pinLength,
    this.lastSeenMillis,
  });

  factory PinRecord.fromJson(
    Map<String, dynamic> json, {
    int minIterations = legacyPbkdf2Iterations,
  }) {
    final version = json['version'];
    // An unknown record version is unreadable (F-02): a future
    // format must never be verified against this build's hash
    // layout. A missing version is a legacy record (written
    // before the version field existed) and still verifies.
    if (version != null && version != pinRecordVersion) {
      throw const FormatException('unknown PIN record version');
    }
    final salt = json['saltHex'];
    final hash = json['hashHex'];
    // Hex shape is validated here, at load (audit Low, batch
    // 11): a non-hex salt used to throw inside verify and leave
    // the keypad stuck instead of routing to the corrupt-PIN
    // recovery flow. Salt is pinSaltBytes, hash pinKeyBytes.
    final hex = RegExp(r'^[0-9a-fA-F]+$');
    if (salt is! String ||
        hash is! String ||
        salt.length != pinSaltBytes * 2 ||
        hash.length != pinKeyBytes * 2 ||
        !hex.hasMatch(salt) ||
        !hex.hasMatch(hash)) {
      throw const FormatException('bad PIN record');
    }
    final iters = json['iterations'];
    // Iteration bounds (audit Low, batch 11): below the floor a
    // record verifies trivially (iterations: 1), above the
    // ceiling it hangs unlock. Both are corrupt, never
    // verified. The floor is the legacy count in production;
    // tests construct PinAuth with a small target and pass
    // that as the floor for their own records.
    if (iters != null &&
        (iters is! int ||
            iters < minIterations ||
            iters > maxPbkdf2Iterations)) {
      throw const FormatException('bad PIN iterations');
    }
    final failed = json['failedAttempts'];
    final lockedUntil = json['lockedUntilMillis'];
    final lockouts = json['lockoutCount'];
    final length = json['pinLength'];
    if (length != null &&
        (length is! int || length < pinMinLength || length > pinMaxLength)) {
      throw const FormatException('bad PIN length');
    }
    final lastSeen = json['lastSeenMillis'];
    return PinRecord(
      saltHex: salt,
      hashHex: hash,
      // A record with no iterations field was written before
      // R-314, always with 100,000 iterations.
      iterations: iters is int ? iters : legacyPbkdf2Iterations,
      failedAttempts: failed is int ? failed : 0,
      lockedUntilMillis: lockedUntil is int ? lockedUntil : null,
      lockoutCount: lockouts is int ? lockouts : 0,
      pinLength: length is int ? length : null,
      lastSeenMillis: lastSeen is int ? lastSeen : null,
    );
  }

  /// Random salt, hex-encoded.
  final String saltHex;

  /// PBKDF2-SHA256 of the PIN with [saltHex], hex-encoded.
  final String hashHex;

  /// PBKDF2 iterations [hashHex] was computed with. Records
  /// written before R-314 read as [legacyPbkdf2Iterations].
  /// A successful verify re-hashes the record up to the current
  /// target when this is lower (see [PinAuth.verify]).
  final int iterations;

  /// Consecutive wrong attempts since the last correct PIN or
  /// expired lockout.
  final int failedAttempts;

  /// Epoch millis until which the PIN screen is locked, or null
  /// when it is not locked.
  final int? lockedUntilMillis;

  /// How many lockouts have happened since the last correct PIN.
  /// Each lockout doubles the lockout length (up to the cap).
  final int lockoutCount;

  /// Length of the PIN, in digits. Stored so the lock screen can
  /// auto-submit the moment the last digit is typed: a variable
  /// 4-8 digit PIN has no other "done" signal. The length alone
  /// reveals nothing about the PIN itself. Null for records
  /// written before this field existed; those are migrated on the
  /// next successful verify (see [PinAuth.verify]).
  final int? pinLength;

  /// The latest wall-clock time (epoch millis) ever seen while
  /// this record was written (R-314, monotonic lockout guard).
  /// The effective "now" is never earlier than this: turning the
  /// phone clock back cannot move a running lockout's end
  /// earlier. Null for records written before this field existed;
  /// those gain one on the next write.
  final int? lastSeenMillis;

  Map<String, dynamic> toJson() => {
        'version': pinRecordVersion,
        'saltHex': saltHex,
        'hashHex': hashHex,
        'iterations': iterations,
        'failedAttempts': failedAttempts,
        'lockedUntilMillis': lockedUntilMillis,
        'lockoutCount': lockoutCount,
        if (pinLength != null) 'pinLength': pinLength,
        if (lastSeenMillis != null) 'lastSeenMillis': lastSeenMillis,
      };

  PinRecord copyWith({
    String? saltHex,
    String? hashHex,
    int? iterations,
    int? failedAttempts,
    int? lockedUntilMillis,
    int? lockoutCount,
    int? pinLength,
    int? lastSeenMillis,
    bool clearLock = false,
  }) {
    return PinRecord(
      saltHex: saltHex ?? this.saltHex,
      hashHex: hashHex ?? this.hashHex,
      iterations: iterations ?? this.iterations,
      failedAttempts: failedAttempts ?? this.failedAttempts,
      lockedUntilMillis:
          clearLock ? null : lockedUntilMillis ?? this.lockedUntilMillis,
      lockoutCount: lockoutCount ?? this.lockoutCount,
      pinLength: pinLength ?? this.pinLength,
      lastSeenMillis: lastSeenMillis ?? this.lastSeenMillis,
    );
  }
}

/// Normalizes a typed PIN: Persian (۰-۹) and Arabic-Indic (٠-٩)
/// digits become Latin digits, and surrounding whitespace is
/// dropped — the same normalization the old app's pin-auth function
/// applies, so a PIN typed on a Persian keyboard matches.
String normalizePinDigits(String raw) {
  final out = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final code = raw.codeUnitAt(i);
    if (code >= 0x06F0 && code <= 0x06F9) {
      out.writeCharCode(code - 0x06F0 + 0x30);
    } else if (code >= 0x0660 && code <= 0x0669) {
      out.writeCharCode(code - 0x0660 + 0x30);
    } else {
      out.writeCharCode(code);
    }
  }
  return out.toString().trim();
}

/// True when [pin] (after digit normalization) is 4-8 digits.
bool isValidPinFormat(String pin) {
  final normalized = normalizePinDigits(pin);
  return normalized.length >= pinMinLength &&
      normalized.length <= pinMaxLength &&
      normalized.codeUnits.every((c) => c >= 0x30 && c <= 0x39);
}

/// PBKDF2-HMAC-SHA256, implemented on the `crypto` package's HMAC.
/// [keyLength] is in bytes. The old app derives 256 bits with
/// 100,000 iterations; this is the same construction.
List<int> pbkdf2Sha256({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int keyLength,
}) {
  final hmac = Hmac(sha256, password);
  final blockCount = (keyLength + 31) ~/ 32;
  final out = <int>[];
  for (var block = 1; block <= blockCount; block++) {
    final blockBytes = <int>[
      (block >> 24) & 0xFF,
      (block >> 16) & 0xFF,
      (block >> 8) & 0xFF,
      block & 0xFF,
    ];
    var u = hmac.convert([...salt, ...blockBytes]).bytes;
    final t = List<int>.from(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.addAll(t);
  }
  return out.sublist(0, keyLength);
}

/// A PBKDF2-HMAC-SHA256 derivation: same inputs, same output,
/// whichever implementation computes it (the construction is
/// deterministic — RFC 8018). [pbkdf2Sha256] is the pure-Dart
/// reference; the Android native implementation installed through
/// [pbkdf2NativeDerive] must return byte-identical results.
typedef Pbkdf2DeriveFunction = Future<List<int>> Function({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int keyLength,
});

/// Optional native PBKDF2 implementation (R-343), installed once
/// at startup by the Flutter layer on Android
/// (`installNativePbkdf2` in pbkdf2_native.dart, which talks to
/// javax.crypto through a platform channel). Null everywhere
/// else — Windows, the background SMS engine, tests — where
/// [pbkdf2Sha256Async] uses the pure-Dart worker isolate exactly
/// as before. This file stays pure Dart: the hook is a plain
/// function value, no Flutter import crosses into the logic.
Pbkdf2DeriveFunction? pbkdf2NativeDerive;

/// PBKDF2-HMAC-SHA256 off the UI isolate (P-09), native when
/// available (R-343): 600,000 iterations of pure-Dart HMAC took
/// ~2 seconds on the owner's phone, while the platform crypto
/// does the same work in a few hundred milliseconds. The
/// security parameters do not change — same iterations, same
/// salt, same stored record, byte-identical output.
///
/// The native path can never lock the owner out: any failure
/// (channel missing, algorithm unavailable on an old Android,
/// a result of the wrong length) falls back silently to the
/// pure-Dart worker isolate, which is slower but always correct.
/// The arguments are plain lists of ints, so they cross the
/// isolate boundary by value; the closure captures nothing else.
Future<List<int>> pbkdf2Sha256Async({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int keyLength,
}) async {
  final native = pbkdf2NativeDerive;
  if (native != null) {
    try {
      final derived = await native(
        password: password,
        salt: salt,
        iterations: iterations,
        keyLength: keyLength,
      );
      if (derived.length == keyLength) {
        return derived;
      }
      // A wrong-length result means the native side is broken;
      // fall through to the reference implementation instead of
      // failing the unlock.
    } catch (_) {
      // Native crypto unavailable or failed: fall through to the
      // pure-Dart isolate. Unlocking must never depend on the
      // platform channel being healthy.
    }
  }
  return Isolate.run(
    () => pbkdf2Sha256(
      password: password,
      salt: salt,
      iterations: iterations,
      keyLength: keyLength,
    ),
  );
}

/// Constant-time hex comparison, so a wrong PIN takes the same
/// time no matter how many leading characters match.
bool constantTimeEqualHex(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

String _bytesToHex(List<int> bytes) {
  final out = StringBuffer();
  for (final b in bytes) {
    out.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

List<int> _hexToBytes(String hex) {
  final out = <int>[];
  for (var i = 0; i + 1 < hex.length; i += 2) {
    out.add(int.parse(hex.substring(i, i + 2), radix: 16));
  }
  return out;
}

/// PIN authentication: setup, verify and change, with the
/// 5-failure lockout. All state lives in the injected [PinStore];
/// the clock is injectable so tests can fast-forward a lockout.
/// [iterations] is the target for newly written hashes and for
/// rehash-on-login: a record stored with fewer iterations is
/// re-hashed at this target on the next successful verify.
class PinAuth {
  PinAuth({
    required PinStore store,
    this.iterations = defaultPbkdf2Iterations,
    DateTime Function()? now,
  })  : _store = store,
        _now = now ?? DateTime.now;

  final PinStore _store;
  final int iterations;
  final DateTime Function() _now;

  /// Iteration floor for a stored record: the legacy count in
  /// production, or this instance's (test) target when lower.
  int get _minRecordIterations => iterations >= legacyPbkdf2Iterations
      ? legacyPbkdf2Iterations
      : (iterations < 100 ? iterations : 100);

  /// In-memory failure/lockout state (audit Low, batch 11):
  /// when persisting a wrong-attempt or lockout record fails,
  /// the state is kept here for this process so the lockout
  /// still engages instead of silently never counting. A
  /// successful persist clears it (the store is authoritative
  /// again). Restarting the app loses it — the stored record
  /// then governs, exactly as before this fallback existed.
  PinRecord? _volatileRecord;

  Future<void> _persist(PinRecord record) async {
    var ok = false;
    try {
      ok = await _store.writeRecord(jsonEncode(record.toJson()));
    } catch (_) {
      ok = false;
    }
    _volatileRecord = ok ? null : record;
  }

  /// The effective "now" for a lockout decision (R-314): the
  /// wall clock, but never earlier than the latest time ever
  /// seen in the record. Turning the phone clock back cannot
  /// shorten a running lockout or revive an expired one early.
  int _effectiveNowMillis(PinRecord? record) {
    final now = _now().millisecondsSinceEpoch;
    final lastSeen = record?.lastSeenMillis;
    if (lastSeen != null && lastSeen > now) {
      return lastSeen;
    }
    return now;
  }

  /// True when a PIN is already set.
  Future<bool> get isSet async {
    final record = await _load();
    return record != null;
  }

  /// Three-state PIN status (F-02): absent, valid, or corrupt.
  /// Never throws: a storage read error is corrupt, not absent —
  /// an unreadable store must fail closed, never open the setup
  /// form as if no PIN had ever been set.
  Future<PinStatus> get status async {
    if (_volatileRecord != null) return PinStatus.valid;
    String? raw;
    try {
      raw = await _store.readRecord();
    } catch (_) {
      return PinStatus.corrupt;
    }
    if (raw == null) {
      return PinStatus.absent;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return PinStatus.corrupt;
      }
      // Throws on a bad structure or an unknown version.
      PinRecord.fromJson(decoded, minIterations: _minRecordIterations);
      return PinStatus.valid;
    } catch (_) {
      return PinStatus.corrupt;
    }
  }

  /// Consecutive wrong attempts right now (0 when no PIN is set).
  Future<int> get failedAttempts async {
    final record = await _load();
    return record?.failedAttempts ?? 0;
  }

  /// Length of the set PIN, in digits, or null when no PIN is set
  /// or the record predates the length field. The lock screen
  /// auto-submits when the typed PIN reaches this length.
  Future<int?> get expectedPinLength async {
    final record = await _load();
    return record?.pinLength;
  }

  /// Seconds until the lockout ends, or 0 when not locked.
  /// Measured against the monotonic "now" (see
  /// [_effectiveNowMillis]), so a clock turned back still shows
  /// the full remaining lockout.
  Future<int> remainingLockoutSeconds() async {
    final record = await _load();
    final lockedUntil = record?.lockedUntilMillis;
    if (lockedUntil == null) {
      return 0;
    }
    final remaining = lockedUntil - _effectiveNowMillis(record);
    return remaining > 0 ? (remaining / 1000).ceil() : 0;
  }

  /// Sets the PIN for the first time. The two entries must match.
  Future<PinSetupResult> setPin(String pin, String confirm) async {
    // F-02: a corrupt record must never be silently overwritten
    // by a fresh setup — that would unlock the old ledger to
    // anyone holding the phone. The recovery screen owns the
    // corrupt case; setup reports "already set" here so the lock
    // screen never opens the setup form for a corrupt record.
    // (No new enum value: PinSetupResult is switched on
    // exhaustively in the lock screen, and "already set" is the
    // honest answer — a record is present, it just cannot be
    // verified.)
    if (await status != PinStatus.absent) {
      return PinSetupResult.alreadySet;
    }
    if (!isValidPinFormat(pin)) {
      return PinSetupResult.invalidFormat;
    }
    if (normalizePinDigits(pin) != normalizePinDigits(confirm)) {
      return PinSetupResult.mismatch;
    }
    final record = await _newRecord(normalizePinDigits(pin));
    final ok = await _store.writeRecord(jsonEncode(record.toJson()));
    return ok ? PinSetupResult.ok : PinSetupResult.storageFailed;
  }

  /// Checks one PIN entry. A correct PIN clears the failure count
  /// and the lockout growth. A wrong PIN counts toward the lockout;
  /// the 5th wrong attempt locks the screen.
  Future<PinCheck> verify(String pin) async {
    final record = await _load();
    if (record == null) {
      return const PinCheck(result: PinVerifyResult.notSet);
    }
    if (!isValidPinFormat(pin)) {
      return const PinCheck(result: PinVerifyResult.invalidFormat);
    }
    // Monotonic "now" (R-314): the clock, floored at the latest
    // time ever seen in the record, so turning the clock back
    // cannot shorten a running lockout.
    final nowMillis = _effectiveNowMillis(record);
    final lockedUntil = record.lockedUntilMillis;
    if (lockedUntil != null && lockedUntil > nowMillis) {
      return PinCheck(
        result: PinVerifyResult.locked,
        retryAfterSeconds: ((lockedUntil - nowMillis) / 1000).ceil(),
      );
    }
    // A lockout that already expired stops counting: the next
    // round of 5 starts fresh, but the lockout growth stays.
    var current = record;
    if (lockedUntil != null && lockedUntil <= nowMillis) {
      current = record.copyWith(
        failedAttempts: 0,
        clearLock: true,
        lastSeenMillis: nowMillis,
      );
    }
    final normalized = normalizePinDigits(pin);
    // The stored record's own iteration count decides the check:
    // a legacy record was hashed with 100,000, a current one
    // with 600,000. The hash runs on a worker isolate (P-09).
    final derived = _bytesToHex(
      await pbkdf2Sha256Async(
        password: utf8.encode(normalized),
        salt: _hexToBytes(current.saltHex),
        iterations: current.iterations,
        keyLength: pinKeyBytes,
      ),
    );
    if (constantTimeEqualHex(derived, current.hashHex)) {
      // A correct PIN also migrates the record: a legacy record
      // without a length gains one, so the next unlock can
      // auto-submit on the last digit — and a record stored with
      // fewer iterations than the current target is re-hashed
      // (fresh salt, target iterations), so old records upgrade
      // to the OWASP target without asking the owner (R-314).
      PinRecord migrated;
      if (current.iterations < iterations) {
        migrated = await _newRecord(normalized);
        migrated = migrated.copyWith(
          failedAttempts: 0,
          lockoutCount: 0,
          clearLock: true,
          lastSeenMillis: nowMillis,
        );
      } else {
        migrated = current.copyWith(
          failedAttempts: 0,
          lockoutCount: 0,
          pinLength: normalized.length,
          clearLock: true,
          lastSeenMillis: nowMillis,
        );
      }
      await _persist(migrated);
      return const PinCheck(result: PinVerifyResult.ok);
    }
    final failures = current.failedAttempts + 1;
    if (failures >= maxPinFailures) {
      // Lockout, growing: 30s, then 60s, 120s, 240s, 480s,
      // capped at 10 minutes.
      var seconds = baseLockoutSeconds;
      for (var i = 0; i < current.lockoutCount; i++) {
        seconds *= 2;
      }
      if (seconds > maxLockoutSeconds) {
        seconds = maxLockoutSeconds;
      }
      final locked = current.copyWith(
        failedAttempts: 0,
        lockedUntilMillis: nowMillis + seconds * 1000,
        lockoutCount: current.lockoutCount + 1,
        lastSeenMillis: nowMillis,
      );
      await _persist(locked);
      return PinCheck(
        result: PinVerifyResult.locked,
        retryAfterSeconds: seconds,
      );
    }
    await _persist(
      current.copyWith(
        failedAttempts: failures,
        lastSeenMillis: nowMillis,
      ),
    );
    return PinCheck(
      result: PinVerifyResult.wrong,
      remainingAttempts: maxPinFailures - failures,
    );
  }

  /// Changes the PIN. The old PIN must be correct, and a wrong old
  /// PIN counts toward the lockout exactly like a wrong unlock.
  Future<PinChangeResult> changePin(
    String oldPin,
    String newPin,
    String confirm,
  ) async {
    final record = await _load();
    if (record == null) {
      return PinChangeResult.notSet;
    }
    final check = await verify(oldPin);
    if (check.result == PinVerifyResult.locked) {
      return PinChangeResult.locked;
    }
    if (check.result != PinVerifyResult.ok) {
      return PinChangeResult.wrongOldPin;
    }
    if (!isValidPinFormat(newPin)) {
      return PinChangeResult.invalidFormat;
    }
    if (normalizePinDigits(newPin) != normalizePinDigits(confirm)) {
      return PinChangeResult.mismatch;
    }
    // A fresh salt on every change: the old hash is useless even
    // if it leaked. The failure state is cleared, since the owner
    // just proved they know the PIN.
    final fresh = await _newRecord(normalizePinDigits(newPin));
    final ok = await _store.writeRecord(jsonEncode(fresh.toJson()));
    return ok ? PinChangeResult.ok : PinChangeResult.storageFailed;
  }

  /// Deletes the stored PIN record. There is no "forgot PIN"
  /// recovery in the app: this is only called from a deliberate
  /// reset path, never automatically.
  Future<bool> clear() async {
    _volatileRecord = null;
    return _store.deleteRecord();
  }

  Future<PinRecord?> _load() async {
    if (_volatileRecord != null) return _volatileRecord;
    // A storage read error is unreadable, not absent: callers
    // treat null as "no usable record" (verify reports notSet,
    // isSet is false), while [status] is what distinguishes
    // absent from corrupt for the lock screen.
    String? raw;
    try {
      raw = await _store.readRecord();
    } catch (_) {
      return null;
    }
    if (raw == null) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      return PinRecord.fromJson(decoded, minIterations: _minRecordIterations);
    } catch (_) {
      return null;
    }
  }

  Future<PinRecord> _newRecord(String pin) async {
    final salt = List<int>.generate(
      pinSaltBytes,
      (_) => Random.secure().nextInt(256),
    );
    // The hash runs on a worker isolate (P-09), at the current
    // target iteration count.
    final hash = _bytesToHex(
      await pbkdf2Sha256Async(
        password: utf8.encode(pin),
        salt: salt,
        iterations: iterations,
        keyLength: pinKeyBytes,
      ),
    );
    return PinRecord(
      saltHex: _bytesToHex(salt),
      hashHex: hash,
      iterations: iterations,
      pinLength: normalizePinDigits(pin).length,
      lastSeenMillis: _now().millisecondsSinceEpoch,
    );
  }
}
