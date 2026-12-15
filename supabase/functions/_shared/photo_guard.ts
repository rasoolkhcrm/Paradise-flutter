// Photo metadata/dimension guard (audit F-27).
//
// The server must GUARANTEE that no GPS EXIF (or any other
// embedded metadata) is stored or served in a property photo,
// even when a share link has allow_location=false and even if
// an old or modified client uploads camera originals. The app
// also strips metadata before upload (lib/sync/photo_metadata
// .dart), but the guarantee lives here: photo-upload stores
// ONLY the bytes this module returns, and anything whose
// structure cannot be parsed well enough to strip safely is
// rejected instead of stored.
//
// Stripping is container surgery, never re-encoding: JPEG APP1
// (EXIF/XMP) and COM segments are dropped and the compressed
// scan data is copied verbatim; PNG text/EXIF chunks are
// dropped; WebP EXIF/XMP chunks are dropped and the VP8X
// feature flags cleared. Pixels are untouched, so the owner's
// gentle-compression rule (small photos untouched) still holds
// for the image itself — only metadata leaves.
//
// Dimensions are read from the headers (never decoded) and
// capped, so a small file cannot declare decompression-bomb
// dimensions for every viewer that opens it.

export type PhotoKind = "jpeg" | "png" | "webp";

/** Longest allowed side in pixels (camera photos are ~8000). */
export const MAX_PHOTO_SIDE = 12000;

/** Total pixel cap: 50 megapixels is beyond any phone photo. */
export const MAX_PHOTO_PIXELS = 50_000_000;

/** Photos one property may hold in Storage (quota, F-27). */
export const MAX_PHOTOS_PER_PROPERTY = 60;

/** Uploads per property per minute (rate limit, F-27). */
export const MAX_UPLOADS_PER_MINUTE = 30;

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";

/** The only object shape photo-upload ever creates:
 *  `<property uuid>/<file uuid>.<ext>`. photo-url signs
 *  nothing else (F-27: any-object signing). */
export const PROPERTY_PHOTO_PATH_RE = new RegExp(
  `^(${UUID})/(${UUID})\\.(jpg|png|webp)$`,
  "i",
);

/** Parses a storage reference, or null when it is not exactly
 *  `property-photos/<property uuid>/<file uuid>.<ext>`. */
export function parsePropertyPhotoRef(
  ref: string,
): { propertyId: string; objectPath: string } | null {
  const prefix = "property-photos/";
  if (!ref.startsWith(prefix)) return null;
  const objectPath = ref.slice(prefix.length);
  const match = PROPERTY_PHOTO_PATH_RE.exec(objectPath);
  if (!match) return null;
  return { propertyId: match[1].toLowerCase(), objectPath };
}

function concat(parts: Uint8Array[]): Uint8Array {
  const total = parts.reduce((sum, part) => sum + part.length, 0);
  const out = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

// --- JPEG ---------------------------------------------------------------

/** Walks JPEG segments. Returns the stripped bytes and the
 *  SOF dimensions, or null when the structure is not a
 *  well-formed JPEG we can strip safely. */
function guardJpeg(
  bytes: Uint8Array,
): { bytes: Uint8Array; width: number; height: number } | null {
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) {
    return null;
  }
  const parts: Uint8Array[] = [bytes.slice(0, 2)];
  let width = 0;
  let height = 0;
  let i = 2;
  while (i < bytes.length) {
    if (bytes[i] !== 0xff) return null;
    // Skip fill bytes; the marker is the first non-0xff byte.
    let markerAt = i + 1;
    while (markerAt < bytes.length && bytes[markerAt] === 0xff) markerAt++;
    if (markerAt >= bytes.length) return null;
    const marker = bytes[markerAt];
    if (marker === 0xd9) {
      // EOI: keep it and drop anything trailing (appended data
      // is a classic metadata/payload hiding place).
      parts.push(new Uint8Array([0xff, 0xd9]));
      i = bytes.length;
      break;
    }
    if (marker === 0xda) {
      // SOS: header segment, then entropy-coded data up to EOI.
      // The scan data is copied verbatim; it cannot carry EXIF.
      if (markerAt + 3 > bytes.length) return null;
      const headerLength = (bytes[markerAt + 1] << 8) | bytes[markerAt + 2];
      if (headerLength < 2 || markerAt + 1 + headerLength > bytes.length) {
        return null;
      }
      // Find the EOI that ends the scan, honouring 0xff00 byte
      // stuffing and restart markers.
      let j = markerAt + 1 + headerLength;
      let eoiAt = -1;
      while (j + 1 < bytes.length) {
        if (bytes[j] !== 0xff) {
          j++;
          continue;
        }
        const next = bytes[j + 1];
        if (next === 0x00 || (next >= 0xd0 && next <= 0xd7)) {
          j += 2;
          continue;
        }
        if (next === 0xd9) {
          eoiAt = j;
          break;
        }
        // Another marker inside the scan (progressive JPEGs
        // have several scans): hand back to the segment loop.
        break;
      }
      if (eoiAt >= 0) {
        parts.push(bytes.slice(i, eoiAt + 2));
        i = bytes.length;
        break;
      }
      if (j + 1 >= bytes.length) return null; // truncated scan
      parts.push(bytes.slice(i, j));
      i = j;
      continue;
    }
    if (marker >= 0xd0 && marker <= 0xd7) {
      // Restart marker outside a scan: two bytes, keep.
      parts.push(bytes.slice(i, markerAt + 1));
      i = markerAt + 1;
      continue;
    }
    if (markerAt + 3 > bytes.length) return null;
    const length = (bytes[markerAt + 1] << 8) | bytes[markerAt + 2];
    if (length < 2 || markerAt + 1 + length > bytes.length) return null;
    const segment = bytes.slice(i, markerAt + 1 + length);
    const isApp1 = marker === 0xe1; // EXIF and XMP live here
    const isComment = marker === 0xfe;
    const isApp13 = marker === 0xed; // Photoshop IRB / IPTC
    if (!isApp1 && !isComment && !isApp13) {
      parts.push(segment);
    }
    if (
      marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 &&
      marker !== 0xc8 && marker !== 0xcc
    ) {
      // Start of frame: precision, height, width.
      if (length < 7) return null;
      height = (bytes[markerAt + 4] << 8) | bytes[markerAt + 5];
      width = (bytes[markerAt + 6] << 8) | bytes[markerAt + 7];
    }
    i = markerAt + 1 + length;
  }
  if (width === 0 || height === 0) return null;
  return { bytes: concat(parts), width, height };
}

// --- PNG ----------------------------------------------------------------

const PNG_DROP_CHUNKS = new Set(["eXIf", "tEXt", "iTXt", "zTXt", "tIME"]);

function guardPng(
  bytes: Uint8Array,
): { bytes: Uint8Array; width: number; height: number } | null {
  const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  if (bytes.length < 8) return null;
  for (let k = 0; k < 8; k++) {
    if (bytes[k] !== signature[k]) return null;
  }
  const parts: Uint8Array[] = [bytes.slice(0, 8)];
  let width = 0;
  let height = 0;
  let sawIend = false;
  let i = 8;
  while (i + 8 <= bytes.length) {
    const length = ((bytes[i] << 24) | (bytes[i + 1] << 16) |
      (bytes[i + 2] << 8) | bytes[i + 3]) >>> 0;
    const type = String.fromCharCode(
      bytes[i + 4],
      bytes[i + 5],
      bytes[i + 6],
      bytes[i + 7],
    );
    const chunkEnd = i + 8 + length + 4; // header + data + CRC
    if (chunkEnd > bytes.length) return null;
    if (type === "IHDR") {
      if (length < 8) return null;
      width = ((bytes[i + 8] << 24) | (bytes[i + 9] << 16) |
        (bytes[i + 10] << 8) | bytes[i + 11]) >>> 0;
      height = ((bytes[i + 12] << 24) | (bytes[i + 13] << 16) |
        (bytes[i + 14] << 8) | bytes[i + 15]) >>> 0;
    }
    if (!PNG_DROP_CHUNKS.has(type)) {
      parts.push(bytes.slice(i, chunkEnd));
    }
    i = chunkEnd;
    if (type === "IEND") {
      sawIend = true;
      break; // trailing bytes after IEND are dropped
    }
  }
  if (!sawIend || width === 0 || height === 0) return null;
  return { bytes: concat(parts), width, height };
}

// --- WebP ---------------------------------------------------------------

function guardWebp(
  bytes: Uint8Array,
): { bytes: Uint8Array; width: number; height: number } | null {
  if (bytes.length < 20) return null;
  const riff = String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3]);
  const webp = String.fromCharCode(bytes[8], bytes[9], bytes[10], bytes[11]);
  if (riff !== "RIFF" || webp !== "WEBP") return null;
  const chunks: Uint8Array[] = [];
  let width = 0;
  let height = 0;
  let i = 12;
  while (i + 8 <= bytes.length) {
    const type = String.fromCharCode(
      bytes[i],
      bytes[i + 1],
      bytes[i + 2],
      bytes[i + 3],
    );
    const length = (bytes[i + 4] | (bytes[i + 5] << 8) |
      (bytes[i + 6] << 16) | (bytes[i + 7] << 24)) >>> 0;
    const padded = length + (length % 2);
    const chunkEnd = i + 8 + padded;
    if (chunkEnd > bytes.length) return null;
    const dataAt = i + 8;
    if (type === "VP8X" && length >= 10) {
      width = 1 + (bytes[dataAt + 4] | (bytes[dataAt + 5] << 8) |
        (bytes[dataAt + 6] << 16));
      height = 1 + (bytes[dataAt + 7] | (bytes[dataAt + 8] << 8) |
        (bytes[dataAt + 9] << 16));
      // Clear the EXIF (0x08) and XMP (0x04) feature flags:
      // those chunks are dropped below, and a set flag with no
      // chunk makes some decoders reject the file.
      const chunk = bytes.slice(i, chunkEnd);
      chunk[8] &= ~(0x08 | 0x04);
      chunks.push(chunk);
    } else if (type === "VP8 " && length >= 10 && width === 0) {
      // Lossy keyframe: 3-byte tag, 3-byte magic, then 14-bit
      // width/height with 2 scale bits each.
      width = (bytes[dataAt + 6] | (bytes[dataAt + 7] << 8)) & 0x3fff;
      height = (bytes[dataAt + 8] | (bytes[dataAt + 9] << 8)) & 0x3fff;
      chunks.push(bytes.slice(i, chunkEnd));
    } else if (type === "VP8L" && length >= 5 && width === 0) {
      // Lossless: 1 signature byte, then 14-bit (width-1) and
      // 14-bit (height-1) packed little-endian.
      const bits = (bytes[dataAt + 1] | (bytes[dataAt + 2] << 8) |
        (bytes[dataAt + 3] << 16) | (bytes[dataAt + 4] << 24)) >>> 0;
      width = (bits & 0x3fff) + 1;
      height = ((bits >> 14) & 0x3fff) + 1;
      chunks.push(bytes.slice(i, chunkEnd));
    } else if (type === "EXIF" || type === "XMP ") {
      // Dropped: GPS and every other metadata payload.
    } else {
      chunks.push(bytes.slice(i, chunkEnd));
    }
    i = chunkEnd;
  }
  if (width === 0 || height === 0 || chunks.length === 0) return null;
  const body = concat(chunks);
  const out = new Uint8Array(12 + body.length);
  out.set(bytes.slice(0, 12), 0);
  const riffSize = 4 + body.length;
  out[4] = riffSize & 0xff;
  out[5] = (riffSize >> 8) & 0xff;
  out[6] = (riffSize >> 16) & 0xff;
  out[7] = (riffSize >> 24) & 0xff;
  out.set(body, 12);
  return { bytes: out, width, height };
}

/**
 * Strips all embedded metadata from [bytes] and reports the
 * declared dimensions. Returns null when the container cannot
 * be parsed safely or the dimensions exceed the caps — the
 * caller must reject the upload, never store the original.
 */
export function guardPhotoBytes(
  bytes: Uint8Array,
  kind: PhotoKind,
): { bytes: Uint8Array; width: number; height: number } | null {
  const guarded = kind === "jpeg"
    ? guardJpeg(bytes)
    : kind === "png"
    ? guardPng(bytes)
    : guardWebp(bytes);
  if (guarded === null) return null;
  if (
    guarded.width > MAX_PHOTO_SIDE || guarded.height > MAX_PHOTO_SIDE ||
    guarded.width * guarded.height > MAX_PHOTO_PIXELS
  ) {
    return null;
  }
  return guarded;
}
