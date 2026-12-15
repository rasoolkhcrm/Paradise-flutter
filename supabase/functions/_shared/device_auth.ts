// Device authentication for Edge Functions (D-033, replaces D-012).
//
// The owner's app proves it knows the device sync key on every
// protected call, with a replay-proof v2 protocol (F-01):
//
//   X-Sync-Device     the device id (client-generated UUID v4;
//                     NOT a secret — it names the device_auth row)
//   X-Sync-Timestamp  unix seconds, within 300 s of the server clock
//   X-Sync-Nonce      32 lowercase hex chars, fresh per request
//   X-Sync-Proof      lowercase hex HMAC-SHA256 of
//                     `POST\n/functions/v1/<endpoint>\n<timestamp>\n`
//                     `<nonce>\n<sha256 hex of the raw body>`
//
// The signed data binds the proof to the method, the endpoint, the
// moment and the exact body: a sync-pull proof is not a wipe-data
// proof, and a captured proof cannot be replayed — the nonce is
// claimed in device_nonces (one row per (device_id, nonce),
// endpoint recorded) AFTER the HMAC checks, and a second use of
// the same nonce is rejected. The one exception is sync-ingest,
// whose single call site signs without knowing the endpoint name:
// it sends the pathless form
// `POST\n<timestamp>\n<nonce>\n<sha256(body)>`, accepted ONLY on
// the sync-ingest path, and the nonce claim still binds it to
// that endpoint — a pathless proof replayed at another endpoint
// is rejected as a cross-endpoint replay.
//
// The sync key is a random 32-byte key per device (F-08), stored
// in secure storage on the device and registered through
// pin-register; the server stores only the hex key, never the PIN.
// One device_auth row exists per device (single-manager app,
// D-018 — one owner, several devices of their own).
//
// Lockout (F-04, P-07): per-source rate limiting — 5 failed proofs from
// one source (cf-connecting-ip, x-real-ip, or the last
// x-forwarded-for entry) lock that source for 5 minutes — plus a
// per-device backstop: 20 failures in a rolling 1-hour window lock
// the device for 15 minutes. The per-source counter also has a
// 1-hour window (migration 20261211000004): failures spread over
// months no longer accumulate into a lock. Both counters are
// updated by atomic Postgres RPCs, never read-modify-write.
// Malformed proofs never count; well-formed wrong HMACs and
// replays do. A successful proof resets both counters.
//
// Wipe confirmation (F-01): wipe-data additionally requires the
// X-Wipe-Confirm header, a second HMAC over
// `wipe-confirm\n<timestamp>\n<nonce>` with the same timestamp
// and nonce as the device proof. A sync-pull proof is not a wipe
// confirmation.
//
// Usage in a function handler (after the Authorization check,
// before reading the JSON body):
//   const rawBody = await req.text();
//   const check = await verifyDeviceAuth(req, supabase, rawBody,
//     WIPE_DATA_PATH); // this function's own path constant
//   if (!check.ok) return jsonResponse(401, { errors: [check.error] });
//   const body = JSON.parse(rawBody);
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.120.0";

/** Timestamp window in seconds: proofs older or newer are refused. */
export const PROOF_WINDOW_SECONDS = 300;

/** Failed proofs from one source before that source locks. */
export const MAX_SOURCE_FAILURES = 5;

/** Source lock duration in minutes after too many failed proofs. */
export const SOURCE_LOCK_MINUTES = 5;

/** Failed proofs for one device (rolling 1-hour window) before
 *  the device locks. */
export const MAX_DEVICE_FAILURES = 20;

/** Device lock duration in minutes after too many failed proofs. */
export const DEVICE_LOCK_MINUTES = 15;

/** The sync-ingest endpoint path: the only path that accepts the
 *  pathless proof form. */
export const SYNC_INGEST_PATH = "/functions/v1/sync-ingest";

/** The pin-register endpoint path, for rotation proofs. */
export const PIN_REGISTER_PATH = "/functions/v1/pin-register";

// Endpoint paths, as the APP signs them (D-107). The Supabase
// gateway strips the `/functions/v1` prefix from req.url before
// a function sees it, so a proof verified against
// new URL(req.url).pathname ("/wipe-data") never matches the
// app's signature ("/functions/v1/wipe-data") — the wipe was dead
// in production while every unit test passed, because the tests
// build requests with the full URL. Each function passes ITS OWN
// constant to verifyDeviceAuth, so the proof binds to the path
// the caller actually signs, gateway or no gateway.

/** The sync-pull endpoint path, as the app signs it. */
export const SYNC_PULL_PATH = "/functions/v1/sync-pull";

/** The wipe-data endpoint path, as the app signs it. */
export const WIPE_DATA_PATH = "/functions/v1/wipe-data";

/** The photo-upload endpoint path, as the app signs it. */
export const PHOTO_UPLOAD_PATH = "/functions/v1/photo-upload";

/** The photo-url endpoint path, as the app signs it. */
export const PHOTO_URL_PATH = "/functions/v1/photo-url";

/** The photo-delete endpoint path, as the app signs it. */
export const PHOTO_DELETE_PATH = "/functions/v1/photo-delete";

/** The share-links endpoint path, as the app signs it. */
export const SHARE_LINKS_PATH = "/functions/v1/share-links";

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

export async function sha256Hex(message: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(message),
  );
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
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

/// The rate-limit source of a request (P-07). The first
/// x-forwarded-for entry is client-controlled and spoofable, so
/// it is never trusted: the platform-set headers come first
/// (cf-connecting-ip, then x-real-ip), and only when neither is
/// present is the LAST x-forwarded-for entry used — the one the
/// trusted proxy appended. The key is capped at 64 characters so
/// a crafted header cannot grow the proof_failures table.
/// One source's failures never lock out another source.
export function clientSourceKey(req: Request): string {
  const connecting = req.headers.get("cf-connecting-ip");
  if (connecting !== null && connecting.trim().length > 0) {
    return connecting.trim().slice(0, 64);
  }
  const realIp = req.headers.get("x-real-ip");
  if (realIp !== null && realIp.trim().length > 0) {
    return realIp.trim().slice(0, 64);
  }
  const forwarded = req.headers.get("x-forwarded-for");
  if (forwarded !== null) {
    const entries = forwarded.split(",").map((s) => s.trim())
      .filter((s) => s.length > 0);
    if (entries.length > 0) {
      return entries[entries.length - 1].slice(0, 64);
    }
  }
  return "unknown";
}

async function recordFailure(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  source: string,
  deviceId: string | null,
): Promise<void> {
  try {
    await supabase.rpc("record_proof_failure", {
      p_source: source,
      p_device_id: deviceId,
    });
  } catch (_) {
    // A failed counter update must never turn a rejected proof
    // into a 500: the rejection itself is the safe answer.
  }
  // Housekeeping also runs on failed-proof paths (audit L10):
  // nonce/failure pruning used to happen only inside a
  // successful proof, so an attacker-only traffic pattern grew
  // both tables without bound. Pruning only deletes day-old
  // rows, so it is safe on every path; fire-and-forget.
  pruneNonces(supabase).catch(() => {});
  pruneProofFailures(supabase).catch(() => {});
}

async function resetFailures(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  source: string,
  deviceId: string,
): Promise<void> {
  try {
    await supabase.rpc("reset_proof_failures", {
      p_source: source,
      p_device_id: deviceId,
    });
  } catch (_) {
    // Same as above: the proof already verified.
  }
}

/// Claims a nonce for one endpoint, after the HMAC already
/// verified. Returns null on success, or the rejection reason:
/// the nonce was already used at this endpoint, or at another
/// endpoint (a cross-endpoint replay). Nonces are never claimed
/// before the HMAC checks, so an attacker cannot burn the
/// owner's nonces with bad proofs.
async function claimNonce(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
  nonce: string,
  endpoint: string,
): Promise<string | null> {
  const { error } = await supabase.from("device_nonces").insert({
    device_id: deviceId,
    nonce,
    endpoint,
  });
  if (error === null) return null;
  if (error.code !== "23505") return "nonce claim failed";
  const { data } = await supabase.from("device_nonces")
    .select("endpoint")
    .eq("device_id", deviceId)
    .eq("nonce", nonce)
    .maybeSingle();
  if (data !== null && data.endpoint !== endpoint) {
    return "nonce was already used for a different endpoint " +
      "(cross-endpoint replay)";
  }
  return "nonce has already been used";
}

/// Deletes nonce claims older than a day, so the table stays
/// small. Best-effort and unawaited by callers: a failed prune
/// must never fail a request.
async function pruneNonces(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<void> {
  try {
    const cutoff = new Date(Date.now() - 24 * 60 * 60 * 1000)
      .toISOString();
    await supabase.from("device_nonces").delete().lt("used_at", cutoff);
  } catch (_) {
    // Pruning is housekeeping, never load-bearing.
  }
}

/// Deletes stale per-source failure rows (P-07): rows untouched
/// for a day whose lock has expired or never existed. Without
/// this the proof_failures table grows forever — one row per
/// source key, including keys an attacker invents. Best-effort
/// and unawaited, like pruneNonces.
async function pruneProofFailures(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<void> {
  try {
    const cutoff = new Date(Date.now() - 24 * 60 * 60 * 1000)
      .toISOString();
    const now = new Date().toISOString();
    await supabase.from("proof_failures").delete()
      .lt("updated_at", cutoff)
      .is("locked_until", null);
    await supabase.from("proof_failures").delete()
      .lt("updated_at", cutoff)
      .lt("locked_until", now);
  } catch (_) {
    // Pruning is housekeeping, never load-bearing.
  }
}

/// Validates the timestamp header alone. Returns the error
/// message, or null when it is well-formed. Malformed proofs
/// never count toward the lockout.
function validateTimestamp(timestamp: string | null): string | null {
  if (timestamp === null || timestamp.length === 0) {
    return "missing X-Sync-Timestamp";
  }
  const timestampSeconds = Number(timestamp);
  if (!Number.isInteger(timestampSeconds)) {
    return "X-Sync-Timestamp must be unix seconds";
  }
  const nowSeconds = Math.floor(Date.now() / 1000);
  if (Math.abs(nowSeconds - timestampSeconds) > PROOF_WINDOW_SECONDS) {
    return "X-Sync-Timestamp is outside the allowed window";
  }
  return null;
}

/// Validates the nonce header alone.
function validateNonce(nonce: string | null): string | null {
  if (nonce === null || !/^[0-9a-f]{32}$/.test(nonce)) {
    return "X-Sync-Nonce must be 32 lowercase hex chars";
  }
  return null;
}

/// Validates the timestamp and nonce headers together.
function validateTimestampAndNonce(
  timestamp: string | null,
  nonce: string | null,
): string | null {
  return validateTimestamp(timestamp) ?? validateNonce(nonce);
}

/// Loads one device row: the sync key and its lock state, or null
/// when the device never registered.
async function loadDevice(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
  // deno-lint-ignore no-explicit-any
): Promise<{ keyBytes: Uint8Array; row: any } | null> {
  const { data, error } = await supabase
    .from("device_auth")
    .select("sync_key, locked_until")
    .eq("id", deviceId)
    .maybeSingle();
  if (error || data === null) return null;
  const keyBytes = hexToBytes(data.sync_key as string);
  if (keyBytes === null || keyBytes.length !== 32) return null;
  return { keyBytes, row: data };
}

/// Verifies the device headers of a protected call against its
/// raw request body. [endpointPath] is the path the CLIENT signs
/// — one of the exported *_PATH constants of this module, never
/// new URL(req.url).pathname (the gateway strips the /functions/v1
/// prefix, D-107). Returns { ok: true, deviceId } or
/// { ok: false, error }. The deviceId is the caller's device id
/// (for the handler's own use, e.g. wipe-data records it).
export async function verifyDeviceAuth(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
  rawBody: string,
  endpointPath: string,
): Promise<{ ok: boolean; error?: string; deviceId?: string }> {
  const deviceId = req.headers.get("X-Sync-Device");
  const timestamp = req.headers.get("X-Sync-Timestamp");
  const nonce = req.headers.get("X-Sync-Nonce");
  const proof = req.headers.get("X-Sync-Proof");
  const source = clientSourceKey(req);
  if (deviceId === null || deviceId.length === 0) {
    return { ok: false, error: "missing X-Sync-Device" };
  }
  if (proof === null) {
    return { ok: false, error: "missing X-Sync-Proof" };
  }
  const malformed = validateTimestampAndNonce(timestamp, nonce);
  if (malformed !== null) {
    return { ok: false, error: malformed };
  }
  if (!/^[0-9a-f]{64}$/.test(proof)) {
    return {
      ok: false,
      error: "X-Sync-Proof must be a lowercase hex HMAC-SHA256",
    };
  }

  // Source lockout first: a locked source is rejected without
  // touching the device row.
  const { data: sourceRow } = await supabase
    .from("proof_failures")
    .select("locked_until")
    .eq("source_key", source)
    .maybeSingle();
  if (
    sourceRow !== null && sourceRow.locked_until !== null &&
    new Date(sourceRow.locked_until).getTime() > Date.now()
  ) {
    return {
      ok: false,
      error: "source is locked after too many failed proofs",
    };
  }

  const device = await loadDevice(supabase, deviceId);
  if (device === null) {
    await recordFailure(supabase, source, null);
    return { ok: false, error: "device is not registered" };
  }
  if (
    device.row.locked_until !== null &&
    new Date(device.row.locked_until).getTime() > Date.now()
  ) {
    return {
      ok: false,
      error: "device is locked after too many failed proofs",
    };
  }

  const bodyHash = await sha256Hex(rawBody);
  // D-107: the endpoint path comes from the call site's constant,
  // exactly as the client signs it. new URL(req.url).pathname is
  // WRONG here in production: the Supabase gateway strips the
  // /functions/v1 prefix, so the app's proof never matched.
  const path = endpointPath;
  const ts = timestamp as string;
  const nc = nonce as string;

  // The path-bound form: the normal case for every call site
  // that knows its endpoint name.
  const pathBound = await hmacHex(
    device.keyBytes,
    `POST\n${path}\n${ts}\n${nc}\n${bodyHash}`,
  );
  if (constantTimeEqualHex(pathBound, proof)) {
    const claimError = await claimNonce(supabase, deviceId, nc, path);
    if (claimError !== null) {
      await recordFailure(supabase, source, deviceId);
      return { ok: false, error: claimError };
    }
    await resetFailures(supabase, source, deviceId);
    pruneNonces(supabase).catch(() => {});
    pruneProofFailures(supabase).catch(() => {});
    return { ok: true, deviceId };
  }

  // The pathless form: accepted ONLY on the sync-ingest path,
  // whose call site signs without knowing the endpoint name.
  // The nonce claim still binds it to sync-ingest.
  const pathless = await hmacHex(
    device.keyBytes,
    `POST\n${ts}\n${nc}\n${bodyHash}`,
  );
  if (constantTimeEqualHex(pathless, proof)) {
    if (path !== SYNC_INGEST_PATH) {
      // A valid sync-ingest proof presented elsewhere: if its
      // nonce was already claimed at sync-ingest this is a
      // cross-endpoint replay; otherwise it is simply the wrong
      // endpoint for a pathless proof. Either way the nonce is
      // NOT claimed here, so the real sync-ingest call can
      // still use it.
      const { data: existing } = await supabase.from("device_nonces")
        .select("endpoint")
        .eq("device_id", deviceId)
        .eq("nonce", nc)
        .maybeSingle();
      await recordFailure(supabase, source, deviceId);
      if (existing !== null && existing.endpoint !== path) {
        return {
          ok: false,
          error: "nonce was already used for a different endpoint " +
            "(cross-endpoint replay)",
        };
      }
      return {
        ok: false,
        error: "pathless proof is only accepted by sync-ingest",
      };
    }
    const claimError = await claimNonce(
      supabase,
      deviceId,
      nc,
      SYNC_INGEST_PATH,
    );
    if (claimError !== null) {
      await recordFailure(supabase, source, deviceId);
      return { ok: false, error: claimError };
    }
    await resetFailures(supabase, source, deviceId);
    pruneNonces(supabase).catch(() => {});
    pruneProofFailures(supabase).catch(() => {});
    return { ok: true, deviceId };
  }

  await recordFailure(supabase, source, deviceId);
  return { ok: false, error: "proof does not match" };
}

/// Verifies a key-rotation proof for pin-register. The v2 message
/// binds the rotation to the endpoint, the moment, the nonce and
/// the exact body (`pin-register\nPOST\n/functions/v1/pin-register`
/// `\n<timestamp>\n<nonce>\n<sha256(body)>`); the legacy message
/// (`pin-register\n<timestamp>\n<sha256(body)>`) is still accepted,
/// because clients that do not know the v2 form use it — but it is
/// bound to the exact body too: a captured legacy proof can only
/// re-apply the identical key change from the identical body, and
/// cannot be replayed with a different body (an attacker's own
/// syncKeyHex). A v2 rotation nonce is claimed exactly once, like
/// any other nonce. Returns { ok, deviceId } or
/// { ok: false, error }.
export async function verifyRotationProof(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  timestamp: string | null,
  proof: string | null,
  rawBody: string,
  nonce: string | null,
  method: string,
  path: string,
  source: string,
  deviceId: string,
): Promise<{ ok: boolean; error?: string; deviceId?: string }> {
  if (timestamp === null || proof === null) {
    return { ok: false, error: "missing rotation proof headers" };
  }
  // A legacy rotation has no nonce header, so the timestamp is
  // validated alone; a v2 rotation validates both.
  const tsError = validateTimestamp(timestamp);
  if (tsError !== null) {
    return { ok: false, error: tsError };
  }
  if (nonce !== null) {
    const nonceError = validateNonce(nonce);
    if (nonceError !== null) {
      return { ok: false, error: nonceError };
    }
  }
  if (!/^[0-9a-f]{64}$/.test(proof)) {
    return {
      ok: false,
      error: "X-Sync-Proof must be a lowercase hex HMAC-SHA256",
    };
  }
  const device = await loadDevice(supabase, deviceId);
  if (device === null) {
    await recordFailure(supabase, source, null);
    return { ok: false, error: "device is not registered" };
  }
  if (
    device.row.locked_until !== null &&
    new Date(device.row.locked_until).getTime() > Date.now()
  ) {
    return {
      ok: false,
      error: "device is locked after too many failed proofs",
    };
  }
  const ts = timestamp as string;
  const bodyHash = await sha256Hex(rawBody);
  if (nonce !== null) {
    const v2 = await hmacHex(
      device.keyBytes,
      `pin-register\n${method}\n${path}\n${ts}\n${nonce}\n${bodyHash}`,
    );
    if (constantTimeEqualHex(v2, proof)) {
      const claimError = await claimNonce(
        supabase,
        deviceId,
        nonce,
        PIN_REGISTER_PATH,
      );
      if (claimError !== null) {
        await recordFailure(supabase, source, deviceId);
        return { ok: false, error: claimError };
      }
      await resetFailures(supabase, source, deviceId);
      return { ok: true, deviceId };
    }
  }
  // The legacy form: still accepted, but bound to the exact
  // body (P-02). A proof captured from one rotation cannot be
  // reused with a different body: the HMAC covers the body
  // hash, so swapping in an attacker's syncKeyHex fails the
  // check. The 300-second window still applies (validateTimestamp
  // above).
  const legacy = await hmacHex(
    device.keyBytes,
    `pin-register\n${ts}\n${bodyHash}`,
  );
  if (constantTimeEqualHex(legacy, proof)) {
    await resetFailures(supabase, source, deviceId);
    return { ok: true, deviceId };
  }
  await recordFailure(supabase, source, deviceId);
  return { ok: false, error: "proof does not match" };
}

/// Verifies the wipe-confirm header for wipe-data: a second,
/// domain-separated HMAC over `wipe-confirm\n<timestamp>\n<nonce>`
/// with the same timestamp and nonce as the device proof. The
/// device proof alone never authorizes a wipe. Returns the error
/// message, or null when the confirmation is valid. A wrong
/// confirmation does NOT count toward the lockout: the device
/// proof already verified, so the caller holds the key — a
/// missing confirmation is a client bug, not an attack.
export async function verifyWipeConfirm(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
  timestamp: string | null,
  nonce: string | null,
  confirm: string | null,
): Promise<string | null> {
  if (timestamp === null || nonce === null || confirm === null) {
    return "missing X-Wipe-Confirm";
  }
  if (!/^[0-9a-f]{64}$/.test(confirm)) {
    return "X-Wipe-Confirm must be a lowercase hex HMAC-SHA256";
  }
  const device = await loadDevice(supabase, deviceId);
  if (device === null) {
    return "device is not registered";
  }
  const expected = await hmacHex(
    device.keyBytes,
    `wipe-confirm\n${timestamp}\n${nonce}`,
  );
  if (!constantTimeEqualHex(expected, confirm)) {
    return "wipe confirmation does not match";
  }
  return null;
}
