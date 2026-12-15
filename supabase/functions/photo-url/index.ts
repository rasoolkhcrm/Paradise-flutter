// photo-url Edge Function (Paradise-Flutter, D-030).
//
// Resolves a Storage reference (`property-photos/<property uuid>/
// <file>`) to a short-lived signed URL for display. The bucket is
// private and the anon key cannot read it directly, so the app
// asks this function (verify_jwt true) and the function signs the
// URL with the service_role key (D-012). Device authentication
// (D-033): the caller must also prove it knows the device sync key
// with the X-Sync-Timestamp / X-Sync-Proof headers.
//
// Behaviour:
// - Accepts POST { ref }.
// - ref must be exactly `property-photos/<property uuid>/
//   <file uuid>.<ext>` AND still listed in that property's
//   photo_urls (audit F-27): an orphaned object — removed
//   photo, deleted property, trash awaiting purge — is never
//   signable, and no other object in the bucket can be signed
//   by crafting a path.
// - Returns { url }, a signed URL valid for one hour. The app
//   caches it in memory for the session and re-resolves it when it
//   expires; the storage reference itself never expires.
// - Any invalid request is rejected with 400.

import {
  deviceAuthClient,
  PHOTO_URL_PATH,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";
import { parsePropertyPhotoRef } from "../_shared/photo_guard.ts";

const BUCKET = "property-photos";
const EXPIRES_IN_SECONDS = 3600;

/** Request body cap (R-341): a photo-url request is one ref. */
const MAX_BODY_BYTES = 16 * 1024;

type JsonObject = Record<string, unknown>;

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function jsonResponse(
  status: number,
  body: { url?: string; errors: string[] },
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/**
 * The photo-url handler, exported for unit tests with a mocked
 * Supabase client (R-341).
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
    PHOTO_URL_PATH,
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

  const ref = body.ref;
  if (typeof ref !== "string") {
    return jsonResponse(400, { errors: ["ref must be text"] });
  }
  const parsed = parsePropertyPhotoRef(ref);
  if (parsed === null) {
    return jsonResponse(400, {
      errors: ["ref must be a property photo reference"],
    });
  }
  const objectPath = parsed.objectPath;
  // F-27: the photo must still belong to a live property that
  // lists it. A removed photo or a deleted (trashed) property
  // leaves an object behind until cleanup; it must not stay
  // reachable through a remembered reference.
  const { data: property, error: propertyError } = await supabase
    .from("properties")
    .select("photo_urls")
    .eq("id", parsed.propertyId)
    .maybeSingle();
  if (propertyError) {
    logServerError("photo-url: failed to check property", propertyError);
    return jsonResponse(500, { errors: ["cannot sign this photo"] });
  }
  const listed = property && Array.isArray(property.photo_urls) &&
    property.photo_urls.includes(ref);
  if (!listed) {
    return jsonResponse(404, { errors: ["cannot sign this photo"] });
  }

  const { data, error } = await supabase.storage
    .from(BUCKET)
    .createSignedUrl(objectPath, EXPIRES_IN_SECONDS);
  if (error || !data) {
    if (error) logServerError("photo-url: cannot sign this photo", error);
    return jsonResponse(404, { errors: ["cannot sign this photo"] });
  }

  return jsonResponse(200, { url: data.signedUrl, errors: [] });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
