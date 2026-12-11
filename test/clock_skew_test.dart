// Clock-skew tests (P-11, R-317).
//
// The server's `Date` header measures how far the phone clock
// is from the server clock. Proof timestamps are built from the
// corrected time, so a wrong-clock phone can still sync; a skew
// beyond the 300-second proof window is reported as a
// 'clock_skew' diagnostic instead of a generic failure.

import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/supabase/clock_skew.dart';

void main() {
  setUp(ClockSkew.resetForTest);
  tearDown(ClockSkew.resetForTest);

  group('ClockSkew', () {
    test('starts at zero and now() follows the device clock', () {
      expect(ClockSkew.offset, Duration.zero);
      expect(ClockSkew.isBeyondProofWindow, isFalse);
      final before = DateTime.now();
      final skewed = ClockSkew.now();
      final after = DateTime.now();
      expect(
        skewed.isAfter(before.subtract(const Duration(seconds: 1))),
        isTrue,
      );
      expect(
        skewed.isBefore(after.add(const Duration(seconds: 1))),
        isTrue,
      );
    });

    test('records the skew from a server date', () {
      final local = DateTime.utc(2026, 12, 11, 12, 0, 0);
      final server = DateTime.utc(2026, 12, 11, 12, 10, 0);
      ClockSkew.recordServerDate(server, localNow: local);
      expect(ClockSkew.offset, const Duration(minutes: 10));
      expect(ClockSkew.isBeyondProofWindow, isTrue);
      expect(
        ClockSkew.nowSeconds(),
        closeTo(
          DateTime.now()
                  .add(const Duration(minutes: 10))
                  .millisecondsSinceEpoch ~/
              1000,
          2,
        ),
      );
    });

    test('a skew inside the proof window is not a clock problem', () {
      final local = DateTime.utc(2026, 12, 11, 12, 0, 0);
      ClockSkew.recordServerDate(
        DateTime.utc(2026, 12, 11, 12, 4, 59),
        localNow: local,
      );
      expect(ClockSkew.offset, const Duration(minutes: 4, seconds: 59));
      expect(ClockSkew.isBeyondProofWindow, isFalse);
    });

    test('a skew just outside the window is a clock problem', () {
      final local = DateTime.utc(2026, 12, 11, 12, 0, 0);
      ClockSkew.recordServerDate(
        DateTime.utc(2026, 12, 11, 12, 5, 1),
        localNow: local,
      );
      expect(ClockSkew.isBeyondProofWindow, isTrue);
    });

    test('a negative skew counts the same way', () {
      final local = DateTime.utc(2026, 12, 11, 12, 10, 0);
      ClockSkew.recordServerDate(
        DateTime.utc(2026, 12, 11, 12, 0, 0),
        localNow: local,
      );
      expect(ClockSkew.offset, const Duration(minutes: -10));
      expect(ClockSkew.isBeyondProofWindow, isTrue);
    });

    test('an absurd skew is ignored, the old offset stays', () {
      final local = DateTime.utc(2026, 12, 11, 12, 0, 0);
      ClockSkew.recordServerDate(
        DateTime.utc(2026, 12, 11, 12, 1, 0),
        localNow: local,
      );
      expect(ClockSkew.offset, const Duration(minutes: 1));
      // A server date a year away is a broken proxy clock, not
      // a phone clock: it must not shift every proof by a year.
      ClockSkew.recordServerDate(
        DateTime.utc(2027, 12, 11, 12, 0, 0),
        localNow: local,
      );
      expect(ClockSkew.offset, const Duration(minutes: 1));
    });

    test('resetForTest clears the offset', () {
      ClockSkew.recordServerDate(
        DateTime.utc(2026, 12, 11, 13, 0, 0),
        localNow: DateTime.utc(2026, 12, 11, 12, 0, 0),
      );
      expect(ClockSkew.isBeyondProofWindow, isTrue);
      ClockSkew.resetForTest();
      expect(ClockSkew.offset, Duration.zero);
      expect(ClockSkew.isBeyondProofWindow, isFalse);
    });
  });
}
