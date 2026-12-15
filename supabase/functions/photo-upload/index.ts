// photo-upload Edge Function (Paradise-Flutter, D-030).
//
// Uploads one property photo into the private Storage bucket
// `property-photos`. The Flutter app calls this function with the
// anon key; the function validates the image and writes it with
// the service_role key, which bypasses Row Level Security.
//
// Security rules (same pattern as sync-ingest, D-012):
// - The anon key cannot write the bucket directly: the bucket is
//   private and there are deliberately NO permissive Storage
//   policies. Do NOT "fix" a rejected upload by adding a public
//   policy.
// - The service_role key comes ONLY from the Deno environment
//   (SUPABASE_SERVICE_ROLE_KEY, injected automatically by
//   Supabase). It is never hard-coded, never logged and never
//   returned.
// - Device authentication (D-033): the caller must also prove
//   it knows the device sync key (derived from the owner's PIN)
//   with the X-Sync-Timestamp / X-Sync-Proof headers. The
//   anon-key JWT alone is no longer enough.
//
// Behaviour:
// - Accepts POST { property_id, filename, content_base64 }.
// - property_id must be the uuid of an existing property; the
//   photo is stored under that property's folder, so a photo can
//   never be attached to a property that does not exist.
// - filename must end in .jpg, .jpeg, .png or .webp; the stored
//   object name is a fresh random uuid, never the uploaded name,
//   so a crafted filename can never overwrite another photo or
//   escape the property folder.
// - Embedded metadata (GPS EXIF, XMP, PNG text chunks) is
//   stripped server-side before storage (audit F-27, see
//   _shared/photo_guard.ts) and declared dimensions are
//   capped; only stripped bytes are ever stored or served.
//   One property holds at most 60 photos and accepts at most
//   30 uploads per minute.
// - content_base64 must decode to at most 5 MB and must start with
//   JPEG, PNG or WebP magic bytes (old R-136), checked server-side
//   as well as in the app. The decoded size is estimated from
//   the base64 length and rejected BEFORE decoding (R-341), the
//   whole request body is capped, and the magic bytes must
//   match the filename extension — a PNG named .jpg is refused
//   instead of being stored under the wrong type.
// - Returns { ref } where ref is
//   `property-photos/<property uuid>/<file uuid>.<ext>` (bucket +
//   object path). The app records the ref in the property row and
//   syncs it; the ref itself never expires. Display uses short
//   signed URLs from the photo-url function.
// - Any invalid request is rejected with 400 and nothing is
//   stored; a missing property is 404.

import {
  deviceAuthClient,
  PHOTO_UPLOAD_PATH,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";
import { isWipeInProgress, wipeInProgressBody } from "../_shared/wipe_guard.ts";
import {
  guardPhotoBytes,
  MAX_PHOTOS_PER_PROPERTY,
  MAX_UPLOADS_PER_MINUTE,
} from "../_shared/photo_guard.ts";

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const BUCKET = "property-photos";
const MAX_BYTES = 5 * 1024 * 1024;

/** Request body cap (R-341): base64 inflates 5 MiB to about
 *  6.7 MiB, plus the JSON wrapper; 8 MiB covers a maximum-size
 *  photo and nothing much larger. */
const MAX_BODY_BYTES = 8 * 1024 * 1024;

type ImageKind = "jpeg" | "png" | "webp";

const EXTENSIONS: Record<
  string,
  { ext: string; contentType: string; kind: ImageKind }
> = {
  jpg: { ext: "jpg", contentType: "image/jpeg", kind: "jpeg" },
  jpeg: { ext: "jpg", contentType: "image/jpeg", kind: "jpeg" },
  png: { ext: "png", contentType: "image/png", kind: "png" },
  webp: { ext: "webp", contentType: "image/webp", kind: "webp" },
};

type JsonObject = Record<string, unknown>;

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function jsonResponse(
  status: number,
  body: { ref?: string; errors: string[] },
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/// The image kind the magic bytes declare (old R-136, same rule
/// as the app's isSupportedImageBytes), or null when the bytes
/// start with none of the JPEG, PNG or WebP headers. Exported
/// for unit tests (R-341): the kind must match the filename
/// extension, so the stored object never lies about its type.
export function detectImageKind(bytes: Uint8Array): ImageKind | null {
  if (
    bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 &&
    bytes[2] === 0xff
  ) {
    return "jpeg";
  }
  if (
    bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 &&
    bytes[2] === 0x4e && bytes[3] === 0x47 && bytes[4] === 0x0d &&
    bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a
  ) {
    return "png";
  }
  if (
    bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 &&
    bytes[2] === 0x46 && bytes[3] === 0x46 && bytes[8] === 0x57 &&
    bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50
  ) {
    return "webp";
  }
  return null;
}

/**
 * The decoded byte count of a base64 string, computed from its
 * length and padding WITHOUT decoding it (R-341), or null when
 * the string is not well-formed base64 (bad characters, bad
 * padding, whitespace — the app sends plain base64Encode
 * output). Lets the handler reject an oversize photo before
 * allocating the decoded bytes.
 */
export function decodedBase64Size(value: string): number | null {
  if (value.length === 0 || value.length % 4 !== 0) return null;
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(value)) return null;
  const padding = value.endsWith("==") ? 2 : value.endsWith("=") ? 1 : 0;
  // Padding is only valid in the final group, which the regex
  // plus the length check already enforce; a single '=' after
  // two data chars etc. is exactly what atob accepts.
  return (value.length / 4) * 3 - padding;
}

function base64ToBytes(value: string): Uint8Array | null {
  try {
    const binary = atob(value);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    return bytes;
  } catch {
    return null;
  }
}

/**
 * The photo-upload handler, exported for unit tests with a
 * mocked Supabase client (R-341).
 */
export async function handleRequest(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response> {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204 });
  }
  if (req.method !== "POST") {
    return jsonResponse(405, { errors: ["only POST is allowed"] });
  }

  const auth = req.headers.get("Authorization");
  if (auth === null || !auth.startsWith("Bearer ") || auth.length < 10) {
    return jsonResponse(401, {
      errors: ["missing Authorization Bearer token"],
    });
  }

  if (supabase === null) {
    return jsonResponse(500, { errors: ["server is not configured"] });
  }

  // Device authentication (D-033): the proof is computed over the
  // exact raw body bytes, so the body is read as text first.
  // The read is size-capped (R-341) before anything hashes it.
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, { errors: ["request body is too large"] });
  }
  const deviceCheck = await verifyDeviceAuth(
    req,
    supabase,
    rawBody,
    PHOTO_UPLOAD_PATH,
  );
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      errors: [deviceCheck.error ?? "device authentication failed"],
    });
  }

  // F-24 wipe guard: no photo object lands while a wipe is in
  // progress; the client keeps it queued and retries.
  if (await isWipeInProgress(supabase)) {
    return jsonResponse(409, wipeInProgressBody());
  }

  let body: unknown;
  try {
    body = JSON.parse(rawBody);
  } catch {
    return jsonResponse(400, { errors: ["request body must be valid JSON"] });
  }
  if (!isRecord(body)) {
    return jsonResponse(400, { errors: ["request body must be an object"] });
  }

  const propertyId = body.property_id;
  if (typeof propertyId !== "string" || !UUID_RE.test(propertyId)) {
    return jsonResponse(400, { errors: ["property_id must be a uuid"] });
  }
  const filename = body.filename;
  if (typeof filename !== "string" || filename.length === 0) {
    return jsonResponse(400, { errors: ["filename must be non-empty text"] });
  }
  const baseName = filename.split("/").pop()?.split("\\").pop() ?? "";
  const dot = baseName.lastIndexOf(".");
  const extKey = dot >= 0 ? baseName.slice(dot + 1).toLowerCase() : "";
  const ext = EXTENSIONS[extKey];
  if (!ext) {
    return jsonResponse(400, {
      errors: ["filename must end in .jpg, .jpeg, .png or .webp"],
    });
  }
  const contentBase64 = body.content_base64;
  if (typeof contentBase64 !== "string" || contentBase64.length === 0) {
    return jsonResponse(400, {
      errors: ["content_base64 must be non-empty text"],
    });
  }
  // Size first, from the base64 length alone (R-341): an
  // oversize photo is rejected before a single byte is decoded.
  const decodedSize = decodedBase64Size(contentBase64);
  if (decodedSize === null) {
    return jsonResponse(400, {
      errors: ["content_base64 must be valid base64"],
    });
  }
  if (decodedSize > MAX_BYTES) {
    return jsonResponse(400, {
      errors: ["photo must be at most 5 MB"],
    });
  }
  const bytes = base64ToBytes(contentBase64);
  if (bytes === null || bytes.length !== decodedSize) {
    return jsonResponse(400, {
      errors: ["content_base64 must be valid base64"],
    });
  }
  const kind = detectImageKind(bytes);
  if (kind === null) {
    return jsonResponse(400, {
      errors: ["photo must be a JPEG, PNG or WebP image"],
    });
  }
  if (kind !== ext.kind) {
    return jsonResponse(400, {
      errors: ["photo content does not match its filename extension"],
    });
  }
  // F-27: strip ALL embedded metadata (GPS EXIF, XMP, text
  // chunks) server-side and cap the declared dimensions. Only
  // the stripped bytes are ever stored, so no signed URL or
  // share link can serve GPS data — whatever the client sent.
  // A container that cannot be parsed safely is rejected.
  const guarded = guardPhotoBytes(bytes, kind);
  if (guarded === null) {
    return jsonResponse(400, {
      errors: ["photo is malformed or its dimensions are too large"],
    });
  }

  const { data: property, error: propertyError } = await supabase
    .from("properties")
    .select("id")
    .eq("id", propertyId)
    .maybeSingle();
  if (propertyError) {
    logServerError("photo-upload: failed to check property", propertyError);
    return jsonResponse(500, { errors: ["failed to check property"] });
  }
  if (!property) {
    return jsonResponse(404, { errors: ["unknown property_id"] });
  }

  // F-27 quota + rate limit: one property folder may hold at
  // most MAX_PHOTOS_PER_PROPERTY objects, and at most
  // MAX_UPLOADS_PER_MINUTE may land in any rolling minute
  // (object created_at from the Storage listing). A listing
  // failure fails closed: an unbounded bucket is worse than a
  // retryable rejection, and the client keeps the photo queued.
  const { data: existing, error: listError } = await supabase.storage
    .from(BUCKET)
    .list(propertyId, { limit: MAX_PHOTOS_PER_PROPERTY + 1 });
  if (listError || !Array.isArray(existing)) {
    logServerError("photo-upload: failed to list property photos", listError);
    return jsonResponse(500, { errors: ["failed to store photo"] });
  }
  const objects = existing.filter(
    (item: { id?: unknown }) =>
      item && item.id !== null &&
      item.id !== undefined,
  );
  if (objects.length >= MAX_PHOTOS_PER_PROPERTY) {
    return jsonResponse(400, {
      errors: ["this property already has the maximum number of photos"],
    });
  }
  const minuteAgo = Date.now() - 60_000;
  const recent = objects.filter((item: { created_at?: unknown }) => {
    const created = typeof item.created_at === "string"
      ? Date.parse(item.created_at)
      : NaN;
    return !Number.isNaN(created) && created >= minuteAgo;
  });
  if (recent.length >= MAX_UPLOADS_PER_MINUTE) {
    return jsonResponse(429, {
      errors: ["too many photo uploads; try again in a minute"],
    });
  }

  const objectPath = `${propertyId}/${crypto.randomUUID()}.${ext.ext}`;
  const { error: uploadError } = await supabase.storage
    .from(BUCKET)
    .upload(objectPath, guarded.bytes, {
      contentType: ext.contentType,
      upsert: false,
    });
  if (uploadError) {
    logServerError("photo-upload: failed to store photo", uploadError);
    return jsonResponse(500, { errors: ["failed to store photo"] });
  }

  return jsonResponse(200, { ref: `${BUCKET}/${objectPath}`, errors: [] });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
