// Gentle photo compression before upload (R-347).
//
// Property photos used to upload byte-for-byte as picked — a
// modern phone photo is several megabytes, slow to upload and
// slow for a customer to open from a share link. The owner
// asked for GENTLE compression only («فشرده‌سازی ملایم»):
//
// - longest side capped at [maxLongestSide] (1920px), never
//   upscaled;
// - JPEG quality [jpegQuality] (82) — clearly good for property
//   photos, far smaller than a camera original;
// - the original bytes are kept whenever compression would not
//   actually shrink the file, or the photo is already small;
// - orientation is baked in, so a rotated phone photo stays
//   upright after re-encoding (EXIF is dropped by the encode);
// - PNG/WebP transparency is never destroyed: an image with
//   real alpha is uploaded untouched, and anything that fails
//   to decode uploads as the original bytes.
//
// The re-encode happens in the upload path (not at pick time),
// so photos already sitting in the upload queue compress too.
// Pure Dart (`image` package): no native code, Android and
// Windows behave the same.
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Longest-side cap in pixels. 1920 keeps a full-screen phone
/// view crisp while cutting a 12MP camera photo down hard.
const int maxLongestSide = 1920;

/// JPEG quality for the re-encode. 82 is the usual sweet spot:
/// no visible damage on property photos, a fraction of the size.
const int jpegQuality = 82;

/// At or below this size (and within the side cap) a photo is
/// already small: the original bytes upload untouched.
const int alreadySmallBytes = 600 * 1024;

/// The outcome of [compressPhotoBytes]: the bytes to upload and
/// whether they are a re-encoded JPEG (the caller then sends a
/// `.jpg` filename, because the server checks the magic bytes
/// against the extension).
typedef CompressedPhoto = ({List<int> bytes, bool reEncoded});

/// Applies the gentle-compression rules to [original]. Never
/// throws: any surprise returns the original bytes untouched.
CompressedPhoto compressPhotoBytes(List<int> original) {
  try {
    final decoded = img.decodeImage(Uint8List.fromList(original));
    if (decoded == null) return (bytes: original, reEncoded: false);

    final longest =
        decoded.width > decoded.height ? decoded.width : decoded.height;
    if (longest <= maxLongestSide && original.length <= alreadySmallBytes) {
      return (bytes: original, reEncoded: false);
    }

    // Transparency is never destroyed: real alpha means the
    // original uploads untouched.
    if (decoded.numChannels == 4 && _hasRealAlpha(decoded)) {
      return (bytes: original, reEncoded: false);
    }

    var image = img.bakeOrientation(decoded);
    final bakedLongest =
        image.width > image.height ? image.width : image.height;
    if (bakedLongest > maxLongestSide) {
      // copyResize keeps the aspect ratio when one side is
      // given; the longest side becomes the cap, never upscale.
      image = image.width >= image.height
          ? img.copyResize(image,
              width: maxLongestSide, interpolation: img.Interpolation.average)
          : img.copyResize(image,
              height: maxLongestSide, interpolation: img.Interpolation.average);
    }

    final encoded = img.encodeJpg(image, quality: jpegQuality);
    if (encoded.length >= original.length) {
      // Compression would not shrink this file: keep the
      // original bytes exactly as picked.
      return (bytes: original, reEncoded: false);
    }
    return (bytes: encoded, reEncoded: true);
  } catch (_) {
    // In doubt, upload the original.
    return (bytes: original, reEncoded: false);
  }
}

/// True when any pixel is not fully opaque.
bool _hasRealAlpha(img.Image image) {
  for (final pixel in image) {
    if (pixel.a < 255) return true;
  }
  return false;
}
