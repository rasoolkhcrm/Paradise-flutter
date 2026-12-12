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
// - ref must start with `property-photos/` and contain no `..`
//   segment, so only objects inside the bucket can be signed.
// - Returns { url }, a signed URL valid for one hour. The app
//   caches it in memory for the session and re-resolves it when it
//   expires; the storage reference itself never expires.
// - Any invalid request is rejected with 400.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.120.0";
import { PHOTO_URL_PATH, verifyDeviceAuth } from "../_shared/device_auth.ts";

const BUCKET = "property-photos";
const EXPIRES_IN_SECONDS = 3600;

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
  if (typeof ref !== "string" || !ref.startsWith(`${BUCKET}/`)) {
    return jsonResponse(400, {
      errors: ["ref must start with 'property-photos/'"],
    });
  }
  const objectPath = ref.slice(BUCKET.length + 1);
  if (
    objectPath.length === 0 || objectPath.includes("..") ||
    objectPath.includes("\\")
  ) {
    return jsonResponse(400, { errors: ["ref must be a plain object path"] });
  }

  const { data, error } = await supabase.storage
    .from(BUCKET)
    .createSignedUrl(objectPath, EXPIRES_IN_SECONDS);
  if (error || !data) {
    return jsonResponse(404, {
      errors: [`cannot sign this photo: ${error?.message ?? "unknown photo"}`],
    });
  }

  return jsonResponse(200, { url: data.signedUrl, errors: [] });
});
