// photo-delete Edge Function (audit F-27/F-30).
//
// Deletes ONE property-photo object from the private Storage
// bucket `property-photos`: the orphan cleanup for a photo the
// owner removed, or a queued upload whose property was deleted
// before the drain registered it. sync-ingest also removes
// objects when a property's photo_urls shrink or its trash is
// purged; this function is the client's direct path so cleanup
// does not wait for the next property sync.
//
// Security rules (same pattern as photo-upload, D-012/D-033):
// - Device authentication required; the anon key alone is
//   never enough, and there are no permissive Storage policies.
// - ref must be exactly `property-photos/<property uuid>/
//   <file uuid>.<ext>` (F-27 shape check).
// - A photo still listed in its property's photo_urls is NOT
//   deleted here (409): the removal must land on the property
//   row first, so this endpoint can never make a live photo
//   vanish from under the other device. Orphans only.
// - Idempotent: deleting a missing object succeeds, so a
//   retried cleanup never wedges the queue.

import {
  deviceAuthClient,
  PHOTO_DELETE_PATH,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";
import { parsePropertyPhotoRef } from "../_shared/photo_guard.ts";
import { isWipeInProgress, wipeInProgressBody } from "../_shared/wipe_guard.ts";

const BUCKET = "property-photos";
const MAX_BODY_BYTES = 16 * 1024;

type JsonObject = Record<string, unknown>;

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function jsonResponse(
  status: number,
  body: { deleted?: boolean; errors: string[] },
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/**
 * The photo-delete handler, exported for unit tests with a
 * mocked Supabase client.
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
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, { errors: ["request body is too large"] });
  }
  const deviceCheck = await verifyDeviceAuth(
    req,
    supabase,
    rawBody,
    PHOTO_DELETE_PATH,
  );
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      errors: [deviceCheck.error ?? "device authentication failed"],
    });
  }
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

  // Orphans only: a still-listed photo is refused.
  const { data: property, error: propertyError } = await supabase
    .from("properties")
    .select("photo_urls")
    .eq("id", parsed.propertyId)
    .maybeSingle();
  if (propertyError) {
    logServerError("photo-delete: failed to check property", propertyError);
    return jsonResponse(500, { errors: ["failed to delete photo"] });
  }
  if (
    property && Array.isArray(property.photo_urls) &&
    property.photo_urls.includes(ref)
  ) {
    return jsonResponse(409, {
      errors: ["photo is still listed on its property"],
    });
  }

  const { error: removeError } = await supabase.storage
    .from(BUCKET)
    .remove([parsed.objectPath]);
  if (removeError) {
    logServerError("photo-delete: failed to remove object", removeError);
    return jsonResponse(500, { errors: ["failed to delete photo"] });
  }
  return jsonResponse(200, { deleted: true, errors: [] });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
