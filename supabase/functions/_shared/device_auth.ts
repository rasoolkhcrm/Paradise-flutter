// Device authentication for Edge Functions (D-033, replaces D-012).
//
// The owner's app proves it knows the device sync key on every
// protected call: two headers, X-Sync-Timestamp (unix seconds) and
// X-Sync-Proof (lowercase hex HMAC-SHA256 of
// `timestamp + "\n" + raw request body`, keyed by the registered
// sync key). The timestamp must be within 300 seconds of the
// server clock, so a captured proof cannot be replayed later.
//
// The sync key is derived on the device from the owner's PIN
// (PBKDF2, fixed salt "paradise-sync-v1", 100k iterations, 32
// bytes) and registered through the pin-register function; the
// server stores only the hex key, never the PIN.
//
// Lockout: 5 failed proofs lock the device for 5 minutes. A
// successful proof resets the counter.
//
// Usage in a function handler (after the Authorization check,
// before reading the JSON body):
//   const rawBody = await req.text();
//   const check = await verifyDeviceAuth(req, supabase, rawBody);
//   if (!check.ok) return jsonResponse(401, { errors: [check.error] });
//   const body = JSON.parse(rawBody);
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

/** The single device-auth row id (single-manager app, D-018). */
export const DEVICE_AUTH_ID = "primary";

/** Timestamp window in seconds: proofs older or newer are refused. */
export const PROOF_WINDOW_SECONDS = 300;

/** Failed proofs before the device locks. */
export const MAX_PROOF_FAILURES = 5;

/** Lock duration in minutes after too many failed proofs. */
export const PROOF_LOCK_MINUTES = 5;

/// A service_role client for reading the device_auth table. The
/// caller passes its own client when it already has one.
export function deviceAuthClient() {
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return null;
  }
  return createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

function hexToBytes(hex: string): Uint8Array | null {
  if (!/^[0-9a-fA-F]+$/.test(hex) || hex.length % 2 !== 0) {
    return null;
  }
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

async function hmacHex(
  keyBytes: Uint8Array,
  message: string,
): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    // hexToBytes returns a fresh array with offset 0, so its
    // buffer is exactly the 32 key bytes.
    keyBytes.buffer as ArrayBuffer,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(message),
  );
  return [...new Uint8Array(signature)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

/// Constant-time comparison of two lowercase hex strings: same
/// length required, every byte compared, no early exit.
function constantTimeEqualHex(a: string, b: string): boolean {
  if (a.length !== b.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

/// Verifies one proof against the registered sync key. [message]
/// is the exact string that was signed (for normal calls:
/// `timestamp + "\n" + raw body`). Counts a failure and locks the
/// device after too many. Returns the error message, or null when
/// the proof is valid.
export async function verifyDeviceProof(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  timestamp: string,
  proof: string,
  message: string,
): Promise<string | null> {
  const timestampSeconds = Number(timestamp);
  if (!Number.isInteger(timestampSeconds) || timestamp.length === 0) {
    return "X-Sync-Timestamp must be unix seconds";
  }
  const nowSeconds = Math.floor(Date.now() / 1000);
  if (Math.abs(nowSeconds - timestampSeconds) > PROOF_WINDOW_SECONDS) {
    return "X-Sync-Timestamp is outside the allowed window";
  }
  if (!/^[0-9a-f]{64}$/.test(proof)) {
    return "X-Sync-Proof must be a lowercase hex HMAC-SHA256";
  }
  const { data, error } = await supabase
    .from("device_auth")
    .select("sync_key, failed_attempts, locked_until")
    .eq("id", DEVICE_AUTH_ID)
    .maybeSingle();
  if (error) {
    return "device lookup failed";
  }
  if (data === null) {
    return "device is not registered";
  }
  if (data.locked_until !== null &&
    new Date(data.locked_until).getTime() > Date.now()) {
    return "device is locked after too many failed proofs";
  }
  const keyBytes = hexToBytes(data.sync_key as string);
  if (keyBytes === null || keyBytes.length !== 32) {
    return "registered key is invalid";
  }
  const expected = await hmacHex(keyBytes, message);
  if (!constantTimeEqualHex(expected, proof)) {
    const failures = (data.failed_attempts as number) + 1;
    const lockedUntil = failures >= MAX_PROOF_FAILURES
      ? new Date(Date.now() + PROOF_LOCK_MINUTES * 60 * 1000)
        .toISOString()
      : null;
    await supabase.from("device_auth").update({
      failed_attempts: failures,
      locked_until: lockedUntil,
      updated_at: new Date().toISOString(),
    }).eq("id", DEVICE_AUTH_ID);
    return "proof does not match";
  }
  await supabase.from("device_auth").update({
    failed_attempts: 0,
    locked_until: null,
    updated_at: new Date().toISOString(),
  }).eq("id", DEVICE_AUTH_ID);
  return null;
}

/// Verifies the device headers of a protected call against its
/// raw request body. Returns { ok: true } or { ok: false, error }.
export async function verifyDeviceAuth(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
  rawBody: string,
): Promise<{ ok: boolean; error?: string }> {
  const timestamp = req.headers.get("X-Sync-Timestamp");
  const proof = req.headers.get("X-Sync-Proof");
  if (timestamp === null || proof === null) {
    return { ok: false, error: "missing X-Sync-Timestamp / X-Sync-Proof" };
  }
  const error = await verifyDeviceProof(
    supabase,
    timestamp,
    proof,
    `${timestamp}\n${rawBody}`,
  );
  if (error !== null) {
    return { ok: false, error };
  }
  return { ok: true };
}
