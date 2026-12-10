// pin-register Edge Function (Paradise-Flutter, D-033).
//
// Registers (or rotates) the device sync key that the protected
// Edge Functions verify on every call. The key is derived on the
// device from the owner's PIN (PBKDF2, fixed salt
// "paradise-sync-v1", 100k iterations, 32 bytes, hex); the server
// stores only the hex key, never the PIN. verify_jwt true: the
// caller presents the anon-key JWT, like every other function.
//
// - First registration: POST { syncKeyHex } with no proof headers.
//   Inserts the single device_auth row (id 'primary') when none
//   exists.
// - Rotation (PIN changed): the same body, plus the proof headers
//   X-Sync-Timestamp and X-Sync-Proof, where the proof is the
//   HMAC-SHA256 of `"pin-register\n" + timestamp` keyed by the OLD
//   sync key. The old key authenticates the rotation; the body
//   carries the new key.
//
// Known limitation, recorded honestly: the FIRST registration is
// unauthenticated beyond the anon JWT, so anyone holding the anon
// key could register first and block the owner (they gain nothing
// else: the key proves possession for ingest only, and it cannot
// read any data). The remedy is deleting the device_auth row in
// the Supabase dashboard and re-registering from the app. The
// owner registers immediately after first setup, before any sync
// runs, so the window is short.
//
// Behaviour:
// - Accepts POST { syncKeyHex } (64 lowercase hex chars).
// - Returns JSON { registered: true } or { rotated: true }.
// - A wrong rotation proof counts toward the 5-failure lockout,
//   like any other failed proof.
// - syncKeyHex is validated as a 64-char hex string; anything
//   else is 400. The key is never logged or returned.

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  DEVICE_AUTH_ID,
  verifyDeviceProof,
} from "../_shared/device_auth.ts";

type JsonObject = Record<string, unknown>;

function jsonResponse(status: number, body: JsonObject): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204 });
  }
  if (req.method !== "POST") {
    return jsonResponse(405, { errors: ["only POST is allowed"] });
  }

  const auth = req.headers.get("Authorization");
  if (auth === null || !auth.startsWith("Bearer ") || auth.length < 10) {
    return jsonResponse(401, { errors: ["missing Authorization Bearer <redacted>"] });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(500, { errors: ["server is not configured"] });
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return jsonResponse(400, { errors: ["request body must be valid JSON"] });
  }
  if (!isRecord(body)) {
    return jsonResponse(400, { errors: ["request body must be an object"] });
  }
  const syncKeyHex = body.syncKeyHex;
  if (
    typeof syncKeyHex !== "string" || !/^[0-9a-f]{64}$/.test(syncKeyHex)
  ) {
    return jsonResponse(400, {
      errors: ["syncKeyHex must be 64 lowercase hex chars"],
    });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  const { data: existing, error: readError } = await supabase
    .from("device_auth")
    .select("id")
    .eq("id", DEVICE_AUTH_ID)
    .maybeSingle();
  if (readError) {
    return jsonResponse(500, { errors: ["device lookup failed"] });
  }

  if (existing === null) {
    const { error } = await supabase.from("device_auth").insert({
      id: DEVICE_AUTH_ID,
      sync_key: syncKeyHex,
      failed_attempts: 0,
      locked_until: null,
    });
    if (error) {
      return jsonResponse(500, { errors: ["registration failed"] });
    }
    return jsonResponse(200, { registered: true });
  }

  // A device is already registered: rotation needs the old-key
  // proof over the fixed rotation message.
  const timestamp = req.headers.get("X-Sync-Timestamp");
  const proof = req.headers.get("X-Sync-Proof");
  if (timestamp === null || proof === null) {
    return jsonResponse(401, {
      errors: ["device already registered: rotation needs a proof"],
    });
  }
  const proofError = await verifyDeviceProof(
    supabase,
    timestamp,
    proof,
    `pin-register\n${timestamp}`,
  );
  if (proofError !== null) {
    return jsonResponse(401, { errors: [proofError] });
  }
  const { error } = await supabase.from("device_auth").update({
    sync_key: syncKeyHex,
    failed_attempts: 0,
    locked_until: null,
    updated_at: new Date().toISOString(),
  }).eq("id", DEVICE_AUTH_ID);
  if (error) {
    return jsonResponse(500, { errors: ["rotation failed"] });
  }
  return jsonResponse(200, { rotated: true });
});
