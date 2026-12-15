// Structurally valid test images carrying metadata (F-27),
// shared by the photo guard / upload tests.
function segment(marker: number, payload: number[]): number[] {
  const length = payload.length + 2;
  return [0xff, marker, length >> 8, length & 0xff, ...payload];
}

/** A structurally valid 2x3 JPEG with an EXIF APP1 segment
 *  carrying a GPS marker string and a comment segment. */
export function jpegWithExif(): Uint8Array {
  const exif = [
    ...new TextEncoder().encode("Exif\0\0GPS-LAT-LON-SECRET"),
  ];
  const sof = segment(0xc0, [8, 0, 3, 0, 2, 1, 1, 0x11, 0]);
  const sos = segment(0xda, [1, 1, 0, 0, 63, 0]);
  return new Uint8Array([
    0xff,
    0xd8,
    ...segment(0xe1, exif),
    ...segment(0xfe, [...new TextEncoder().encode("a comment")]),
    ...sof,
    ...sos,
    0x12,
    0x34,
    0xff,
    0x00, // stuffed byte inside the scan
    0x56,
    0xff,
    0xd9,
    0x99, // trailing junk after EOI must be dropped
  ]);
}

function pngChunk(type: string, data: number[]): number[] {
  const length = data.length;
  return [
    length >> 24,
    (length >> 16) & 0xff,
    (length >> 8) & 0xff,
    length & 0xff,
    ...new TextEncoder().encode(type),
    ...data,
    0,
    0,
    0,
    0, // CRC (the guard does not verify it)
  ];
}

export function pngWithText(): Uint8Array {
  const ihdr = [0, 0, 0, 4, 0, 0, 0, 5, 8, 2, 0, 0, 0];
  return new Uint8Array([
    0x89,
    0x50,
    0x4e,
    0x47,
    0x0d,
    0x0a,
    0x1a,
    0x0a,
    ...pngChunk("IHDR", ihdr),
    ...pngChunk("tEXt", [...new TextEncoder().encode("GPS\0secret")]),
    ...pngChunk("eXIf", [1, 2, 3, 4]),
    ...pngChunk("IDAT", [0x78, 0x9c, 1, 2, 3]),
    ...pngChunk("IEND", []),
  ]);
}

function webpChunk(type: string, data: number[]): number[] {
  const padded = data.length % 2 === 1 ? [...data, 0] : data;
  return [
    ...new TextEncoder().encode(type),
    data.length & 0xff,
    (data.length >> 8) & 0xff,
    (data.length >> 16) & 0xff,
    (data.length >> 24) & 0xff,
    ...padded,
  ];
}

export function webpWithExif(): Uint8Array {
  // VP8X with EXIF+XMP flags set, 10x20 canvas, then EXIF and
  // XMP chunks and a VP8L chunk.
  const vp8x = [0x0c, 0, 0, 0, 9, 0, 0, 19, 0, 0];
  const vp8l = [0x2f, 9, 0, 0x4c, 0x04];
  const chunks = [
    ...webpChunk("VP8X", vp8x),
    ...webpChunk("EXIF", [...new TextEncoder().encode("GPSSECRET")]),
    ...webpChunk("XMP ", [...new TextEncoder().encode("<x:xmpmeta/>")]),
    ...webpChunk("VP8L", vp8l),
  ];
  const riffSize = 4 + chunks.length;
  return new Uint8Array([
    ...new TextEncoder().encode("RIFF"),
    riffSize & 0xff,
    (riffSize >> 8) & 0xff,
    (riffSize >> 16) & 0xff,
    (riffSize >> 24) & 0xff,
    ...new TextEncoder().encode("WEBP"),
    ...chunks,
  ]);
}
