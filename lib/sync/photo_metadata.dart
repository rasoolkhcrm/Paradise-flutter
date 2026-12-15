// Client-side photo metadata stripping (audit F-27).
//
// A camera photo carries EXIF — including GPS coordinates.
// The gentle-compression re-encode drops it, but a small
// photo uploads untouched by design (owner rule), and a
// photo with transparency uploads untouched too. So every
// upload passes through here first: container surgery that
// drops metadata segments/chunks without touching a single
// pixel (JPEG APP1 EXIF/XMP + comments, PNG text/EXIF
// chunks, WebP EXIF/XMP chunks). The server strips again and
// stores only stripped bytes (_shared/photo_guard.ts), so
// the guarantee does not depend on this code — this keeps
// GPS off the wire in the first place.
//
// Pure Dart, never throws: anything unparseable returns the
// original bytes and the server decides (it rejects what it
// cannot strip safely).
library;

import 'dart:typed_data';

/// Returns [bytes] with embedded metadata removed, or the
/// original list when there is nothing to strip or the
/// container cannot be parsed.
List<int> stripPhotoMetadata(List<int> bytes) {
  try {
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return _stripJpeg(bytes) ?? bytes;
    }
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47) {
      return _stripPng(bytes) ?? bytes;
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return _stripWebp(bytes) ?? bytes;
    }
  } catch (_) {
    return bytes;
  }
  return bytes;
}

List<int>? _stripJpeg(List<int> bytes) {
  final out = BytesBuilder()..add([0xff, 0xd8]);
  var i = 2;
  var changed = false;
  while (i < bytes.length) {
    if (bytes[i] != 0xff) return null;
    var markerAt = i + 1;
    while (markerAt < bytes.length && bytes[markerAt] == 0xff) {
      markerAt++;
    }
    if (markerAt >= bytes.length) return null;
    final marker = bytes[markerAt];
    if (marker == 0xd9) {
      out.add([0xff, 0xd9]);
      if (markerAt + 1 < bytes.length) changed = true;
      return changed ? out.toBytes() : bytes;
    }
    if (marker == 0xda) {
      // SOS: copy header + scan verbatim up to EOI (or the
      // next marker of a progressive file).
      if (markerAt + 3 > bytes.length) return null;
      final headerLength = (bytes[markerAt + 1] << 8) | bytes[markerAt + 2];
      if (headerLength < 2 || markerAt + 1 + headerLength > bytes.length) {
        return null;
      }
      var j = markerAt + 1 + headerLength;
      while (j + 1 < bytes.length) {
        if (bytes[j] != 0xff) {
          j++;
          continue;
        }
        final next = bytes[j + 1];
        if (next == 0x00 || (next >= 0xd0 && next <= 0xd7)) {
          j += 2;
          continue;
        }
        break;
      }
      if (j + 1 >= bytes.length) return null;
      if (bytes[j + 1] == 0xd9) {
        out.add(bytes.sublist(i, j + 2));
        if (j + 2 < bytes.length) changed = true;
        return changed ? out.toBytes() : bytes;
      }
      out.add(bytes.sublist(i, j));
      i = j;
      continue;
    }
    if (marker >= 0xd0 && marker <= 0xd7) {
      out.add(bytes.sublist(i, markerAt + 1));
      i = markerAt + 1;
      continue;
    }
    if (markerAt + 3 > bytes.length) return null;
    final length = (bytes[markerAt + 1] << 8) | bytes[markerAt + 2];
    if (length < 2 || markerAt + 1 + length > bytes.length) return null;
    final isMetadata = marker == 0xe1 || // APP1: EXIF + XMP
        marker == 0xfe || // COM
        marker == 0xed; // APP13: IPTC/IRB
    if (isMetadata) {
      changed = true;
    } else {
      out.add(bytes.sublist(i, markerAt + 1 + length));
    }
    i = markerAt + 1 + length;
  }
  return null;
}

List<int>? _stripPng(List<int> bytes) {
  const drop = {'eXIf', 'tEXt', 'iTXt', 'zTXt', 'tIME'};
  final out = BytesBuilder()..add(bytes.sublist(0, 8));
  var i = 8;
  var changed = false;
  while (i + 8 <= bytes.length) {
    final length = (bytes[i] << 24) |
        (bytes[i + 1] << 16) |
        (bytes[i + 2] << 8) |
        bytes[i + 3];
    final type = String.fromCharCodes(bytes.sublist(i + 4, i + 8));
    final chunkEnd = i + 8 + length + 4;
    if (length < 0 || chunkEnd > bytes.length) return null;
    if (drop.contains(type)) {
      changed = true;
    } else {
      out.add(bytes.sublist(i, chunkEnd));
    }
    i = chunkEnd;
    if (type == 'IEND') {
      if (i < bytes.length) changed = true;
      return changed ? out.toBytes() : bytes;
    }
  }
  return null;
}

List<int>? _stripWebp(List<int> bytes) {
  final chunks = BytesBuilder();
  var i = 12;
  var changed = false;
  while (i + 8 <= bytes.length) {
    final type = String.fromCharCodes(bytes.sublist(i, i + 4));
    final length = bytes[i + 4] |
        (bytes[i + 5] << 8) |
        (bytes[i + 6] << 16) |
        (bytes[i + 7] << 24);
    final chunkEnd = i + 8 + length + (length % 2);
    if (length < 0 || chunkEnd > bytes.length) return null;
    if (type == 'EXIF' || type == 'XMP ') {
      changed = true;
    } else if (type == 'VP8X' && length >= 1) {
      final chunk = Uint8List.fromList(bytes.sublist(i, chunkEnd));
      // Clear EXIF (0x08) + XMP (0x04) feature flags.
      if (chunk[8] & 0x0c != 0) changed = true;
      chunk[8] &= ~0x0c;
      chunks.add(chunk);
    } else {
      chunks.add(bytes.sublist(i, chunkEnd));
    }
    i = chunkEnd;
  }
  if (!changed) return bytes;
  final body = chunks.toBytes();
  final out = Uint8List(12 + body.length);
  out.setRange(0, 12, bytes);
  final riffSize = 4 + body.length;
  out[4] = riffSize & 0xff;
  out[5] = (riffSize >> 8) & 0xff;
  out[6] = (riffSize >> 16) & 0xff;
  out[7] = (riffSize >> 24) & 0xff;
  out.setRange(12, out.length, body);
  return out;
}
