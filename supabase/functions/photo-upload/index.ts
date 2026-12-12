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
// - content_base64 must decode to at most 5 MB and must start with
//   JPEG, PNG or WebP magic bytes (old R-136), checked server-side
//   as well as in the app.
// - Returns { ref } where ref is
//   `property-photos/<property uuid>/<file uuid>.<ext>` (bucket +
//   object path). The app records the ref in the property row and
//   syncs it; the ref itself never expires. Display uses short
//   signed URLs from the photo-url function.
// - Any invalid request is rejected with 400 and nothing is
//   stored; a missing property is 404.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.120.0";
import { PHOTO_UPLOAD_PATH, verifyDeviceAuth } from "../_shared/device_auth.ts";

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const BUCKET = "property-photos";
const MAX_BYTES = 5 * 1024 * 1024;

const EXTENSIONS: Record<string, { ext: string; contentType: string }> = {
  jpg: { ext: "jpg", contentType: "image/jpeg" },
  jpeg: { ext: "jpg", contentType: "image/jpeg" },
  png: { ext: "png", contentType: "image/png" },
  webp: { ext: "webp", contentType: "image/webp" },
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

/// True when the bytes start with a JPEG, PNG or WebP magic header
/// (old R-136, same rule as the app's isSupportedImageBytes).
function isSupportedImageBytes(bytes: Uint8Array): boolean {
  if (
    bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 &&
    bytes[2] === 0xff
  ) {
    return true; // JPEG
  }
  if (
    bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 &&
    bytes[2] === 0x4e && bytes[3] === 0x47 && bytes[4] === 0x0d &&
    bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a
  ) {
    return true; // PNG
  }
  if (
    bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 &&
    bytes[2] === 0x46 && bytes[3] === 0x46 && bytes[8] === 0x57 &&
    bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50
  ) {
    return true; // WebP
  }
  return false;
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

Deno.serve(async (req: Request) => {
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

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(500, { errors: ["server is not configured"] });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // Device authentication (D-033): the proof is computed over the
  // exact raw body bytes, so the body is read as text first.
  const rawBody = await req.text();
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
  const bytes = base64ToBytes(contentBase64);
  if (bytes === null) {
    return jsonResponse(400, {
      errors: ["content_base64 must be valid base64"],
    });
  }
  if (bytes.length > MAX_BYTES) {
    return jsonResponse(400, {
      errors: ["photo must be at most 5 MB"],
    });
  }
  if (!isSupportedImageBytes(bytes)) {
    return jsonResponse(400, {
      errors: ["photo must be a JPEG, PNG or WebP image"],
    });
  }

  const { data: property, error: propertyError } = await supabase
    .from("properties")
    .select("id")
    .eq("id", propertyId)
    .maybeSingle();
  if (propertyError) {
    return jsonResponse(500, {
      errors: [`failed to check property: ${propertyError.message}`],
    });
  }
  if (!property) {
    return jsonResponse(404, { errors: ["unknown property_id"] });
  }

  const objectPath = `${propertyId}/${crypto.randomUUID()}.${ext.ext}`;
  const { error: uploadError } = await supabase.storage
    .from(BUCKET)
    .upload(objectPath, bytes, { contentType: ext.contentType, upsert: false });
  if (uploadError) {
    return jsonResponse(500, {
      errors: [`failed to store photo: ${uploadError.message}`],
    });
  }

  return jsonResponse(200, { ref: `${BUCKET}/${objectPath}`, errors: [] });
});
