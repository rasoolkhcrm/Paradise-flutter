// R-347 tests: gentle photo compression decision logic.
//
// Oversize photos re-encode (longest side capped at 1920,
// JPEG quality 82, smaller bytes); small or already-compressed
// photos keep their original bytes; transparency and undecodable
// bytes are never touched.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:paradise/sync/photo_compression.dart';

/// A noisy photo-like image: random pixels compress badly, like
/// a real camera photo, so size comparisons are honest.
img.Image _noisy(int width, int height, {bool alpha = false}) {
  final random = Random(42);
  final image = img.Image(
    width: width,
    height: height,
    numChannels: alpha ? 4 : 3,
  );
  for (final pixel in image) {
    pixel
      ..r = random.nextInt(256)
      ..g = random.nextInt(256)
      ..b = random.nextInt(256);
    if (alpha) pixel.a = 128;
  }
  return image;
}

void main() {
  group('gentle photo compression (R-347)', () {
    test('an oversize photo re-encodes smaller, capped at 1920', () {
      final original = img.encodeJpg(_noisy(2600, 1600), quality: 95);
      final result = compressPhotoBytes(original);
      expect(result.reEncoded, isTrue);
      expect(result.bytes.length, lessThan(original.length));
      final decoded = img.decodeImage(Uint8List.fromList(result.bytes))!;
      expect(decoded.width, maxLongestSide);
      expect(decoded.height, lessThanOrEqualTo(maxLongestSide));
    });

    test('a small photo keeps its original bytes', () {
      final smooth = img.Image(width: 800, height: 600);
      for (final pixel in smooth) {
        pixel
          ..r = pixel.x * 255 ~/ 800
          ..g = pixel.y * 255 ~/ 600
          ..b = 128;
      }
      final original = img.encodeJpg(smooth, quality: 90);
      expect(original.length, lessThan(alreadySmallBytes));
      final result = compressPhotoBytes(original);
      expect(result.reEncoded, isFalse);
      expect(result.bytes, same(original));
    });

    test('an already-compressed photo within the cap is untouched', () {
      // Within the side cap and already small on disk: no
      // re-encode, no quality loss.
      final flat = img.Image(width: 1600, height: 1200)
        ..clear(img.ColorRgb8(120, 140, 130));
      final original = img.encodeJpg(flat, quality: 80);
      expect(original.length, lessThan(alreadySmallBytes));
      final result = compressPhotoBytes(original);
      expect(result.reEncoded, isFalse);
      expect(result.bytes, same(original));
    });

    test('transparency is never destroyed', () {
      final original = img.encodePng(_noisy(2600, 1600, alpha: true));
      final result = compressPhotoBytes(original);
      expect(result.reEncoded, isFalse);
      expect(result.bytes, same(original));
    });

    test('undecodable bytes upload as the original', () {
      final original = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];
      final result = compressPhotoBytes(original);
      expect(result.reEncoded, isFalse);
      expect(result.bytes, same(original));
    });
  });
}
