// Device/server clock skew (P-11, R-317).
//
// A device proof is only valid inside a +/-300-second window
// around the server clock ([proofWindowSeconds]). A phone whose
// clock is wrong — set by hand, or never synced — gets a 401 on
// every signed call, forever, with no explanation. This holder
// measures the skew from the server's `Date` response header
// (read by the reachability probe in SupabaseService, the one
// plain-HTTP call the app makes before any signed call) and
// applies it when proof timestamps are built, so a wrong-clock
// phone can still sync once the skew is known.
//
// Pure Dart, no Flutter imports, so tests can drive it directly.
// The offset is process-global mutable state, like the
// connection diagnostics in SupabaseService: tests must call
// [resetForTest] when they set it.

/// The proof validity window, in seconds: the server accepts a
/// proof timestamp at most this far from its own clock. Matches
/// the server's PROOF_WINDOW_SECONDS (the server owns that
/// number; this is only the client's copy for diagnostics).
const int proofWindowSeconds = 300;

/// The largest skew ever trusted from a `Date` header. Beyond
/// this the header is treated as garbage (a broken proxy clock)
/// and ignored, so a bogus date cannot shift every proof by
/// days. A real phone clock is never this far off.
const Duration maxTrustedClockSkew = Duration(days: 30);

/// The measured server-minus-local clock skew.
class ClockSkew {
  ClockSkew._();

  static Duration _offset = Duration.zero;

  /// The current skew: server time minus local time. Zero until
  /// the first `Date` header is seen.
  static Duration get offset => _offset;

  /// "Now" corrected for the measured skew: the time the server
  /// believes it is. Proof timestamps are built from this, never
  /// from the raw device clock.
  static DateTime now() => DateTime.now().add(_offset);

  /// [now] as unix seconds, for proof headers.
  static int nowSeconds() => now().millisecondsSinceEpoch ~/ 1000;

  /// True when the measured skew alone would push a proof
  /// outside the server's validity window: a phone this far off
  /// cannot authenticate until its clock is fixed (or the skew
  /// is applied — see [now]).
  static bool get isBeyondProofWindow =>
      _offset.abs() > const Duration(seconds: proofWindowSeconds);

  /// Records the skew from one server `Date` header value:
  /// offset = serverNow - localNow. Ignores absurd values (see
  /// [maxTrustedClockSkew]) and never throws: a bad header
  /// simply leaves the previous offset in place. [localNow] is
  /// injectable so tests can pin the local clock.
  static void recordServerDate(DateTime serverNow, {DateTime? localNow}) {
    final local = localNow ?? DateTime.now();
    final skew = serverNow.difference(local);
    if (skew.abs() > maxTrustedClockSkew) {
      return;
    }
    _offset = skew;
  }

  /// Resets the offset to zero (audit F-31): the wipe/reset
  /// clears it so post-wipe proofs and diagnostics never carry
  /// a measurement from the wiped registration. The next server
  /// contact re-measures it.
  static void reset() {
    _offset = Duration.zero;
  }

  /// Resets the offset to zero. Tests only.
  static void resetForTest() => reset();
}
