// Notification icon tests (R-257).
//
// The owner reported from his v1.2.0 screenshot (2026-12-10):
// the small icon was TOO SMALL — a tiny palm inside a teal
// circle — and the green-and-gold palm logo on the right of the
// expanded notification (the large icon) is extra and unwanted.
//
// These tests prove: the white palm small icon exists at every
// density, is a white-only silhouette, and fills the canvas
// (so it reads at 24 dp in the status bar); and no large icon
// exists anywhere — neither the resource file nor a
// setLargeIcon call in the native notification code.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

const _densities = <String, int>{
  'drawable-mdpi': 24,
  'drawable-hdpi': 36,
  'drawable-xhdpi': 48,
  'drawable-xxhdpi': 72,
  'drawable-xxxhdpi': 96,
};

Future<ui.Image> _decode(String path) async {
  final bytes = await File(path).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

/// Returns the bounding box of the visible (alpha > 10) pixels,
/// as (left, top, right, bottom) in image pixels.
Future<List<int>> _visibleBox(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bytes = data!.buffer.asUint8List();
  var left = image.width;
  var top = image.height;
  var right = -1;
  var bottom = -1;
  var nonWhiteVisible = 0;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final i = (y * image.width + x) * 4;
      final r = bytes[i];
      final g = bytes[i + 1];
      final b = bytes[i + 2];
      final a = bytes[i + 3];
      if (a > 10) {
        // The small icon is a WHITE silhouette: every visible
        // pixel must be grey (R == G == B, no colour tint — a
        // coloured pixel would render as a broken tinted shape
        // on the lock screen), and its brightness must match its
        // opacity (a white shape over transparency has
        // R == alpha; a soft anti-aliased edge pixel is dimmer
        // only because it is more transparent, never because it
        // is a different colour). Tolerance 2 covers PNG
        // decode rounding. The previous version of this check
        // wrongly required every near-opaque pixel to be exactly
        // 255, which flags correct soft-edge pixels.
        if (r != g ||
            g != b ||
            (r - a).abs() > 2) {
          nonWhiteVisible++;
        }
        if (x < left) left = x;
        if (x > right) right = x;
        if (y < top) top = y;
        if (y > bottom) bottom = y;
      }
    }
  }
  expect(nonWhiteVisible, 0,
      reason: 'small icon must be a pure-white (grey-scale) silhouette');
  return <int>[left, top, right, bottom];
}

void main() {
  group('notification small icon', () {
    for (final entry in _densities.entries) {
      final density = entry.key;
      final size = entry.value;
      test('$density exists, is a $size px white palm filling the canvas',
          () async {
        final path =
            'android/app/src/main/res/$density/ic_notification.png';
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '$path must exist');

        // A real PNG (magic bytes), not a placeholder.
        final bytes = await file.readAsBytes();
        expect(
          bytes.sublist(0, 8),
          Uint8List.fromList(
              <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
          reason: '$path must be a PNG file',
        );

        final image = await _decode(path);
        expect(image.width, size);
        expect(image.height, size);
        final box = await _visibleBox(image);
        final widthCoverage = (box[2] - box[0] + 1) / size;
        final heightCoverage = (box[3] - box[1] + 1) / size;
        // The old icon covered only ~56% of the canvas at
        // xxxhdpi by this same measure (alpha > 10) and read as
        // a tiny dot at 24 dp. The palm must now fill the safe
        // area. The thresholds are a little lower than the raw
        // file bbox (83-85%) because the soft anti-aliased edge
        // pixels (alpha <= 10) do not count as visible here, and
        // at 24 px that edge is a real fraction of the canvas;
        // xxxhdpi, the reference density, still clears 0.75.
        expect(widthCoverage, greaterThanOrEqualTo(0.70),
            reason: '$density palm covers only '
                '${(widthCoverage * 100).round()}% of the width');
        expect(heightCoverage, greaterThanOrEqualTo(0.65),
            reason: '$density palm covers only '
                '${(heightCoverage * 100).round()}% of the height');
      });
    }
  });

  test('no large icon is set anywhere', () {
    // The resource itself is gone...
    expect(
      File('android/app/src/main/res/drawable-xxxhdpi/'
              'ic_notification_large.png')
          .existsSync(),
      isFalse,
      reason: 'the large-icon resource must be deleted',
    );
    expect(
      File('android/app/src/main/res/drawable/ic_notification_large.xml')
          .existsSync(),
      isFalse,
    );

    // ...and no notification builder sets one. (The Kotlin file
    // still mentions the deleted file's name in one explanatory
    // comment documenting the removal — that is not a reference:
    // what must not remain is a code reference to the resource
    // or a setLargeIcon call.)
    final kotlin = File(
      'android/app/src/main/kotlin/com/paradise/paradise/'
      'ParadiseForegroundService.kt',
    ).readAsStringSync();
    expect(kotlin, isNot(contains('setLargeIcon')),
        reason: 'no notification may set a large icon');
    expect(kotlin, isNot(contains('R.drawable.ic_notification_large')),
        reason: 'no code reference to the deleted large icon may remain');
  });
}
