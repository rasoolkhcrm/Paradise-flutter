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
// Lockout (F-38): pair-keyed source+device counting — 5 failed
// proofs from one source against one device lock that PAIR for
// 5 minutes; a source-only backstop (50/hour) and a device-only
// backstop (100/hour, 15 minutes) sit behind it, so knowing a
// device id is not a cheap remote DoS lever and a shared
// carrier-NAT address does not lock every device behind it.
// Only cf-connecting-ip is trusted as the source (gateway-set;
// live behaviour unverified from the repo) unless
// PARADISE_TRUST_PROXY_HEADERS=1 explicitly enables x-real-ip /
// last x-forwarded-for. Counters are atomic Postgres RPCs.
// Malformed proofs never count; well-formed wrong HMACs and
// replays do. A successful proof resets only its pair counter.
// DB/lockout-store errors fail closed with a generic 503-class
// result and are logged; they never count as proof failures.
// Every auth failure returns the same uniform error (no device
// enumeration oracle); a coarse code distinguishes only clock
// skew and server unavailability, which reveal nothing about
// the device. Revoked devices and expired keys are refused
// (rotation proof in pin-register may still renew an expired,
// unrevoked key). Successful calls are quota-limited per
// device (600/minute) through check_and_record_rate.
//
// Legacy proofs (pathless sync-ingest, no-nonce rotation) are
// transition-only for v1.9.12 clients: presenting a nonce
// forces the v2 form (no downgrade), a legacy rotation proof
// is single-use (its hash is claimed as a nonce), and
// PARADISE_DISABLE_LEGACY_PROOFS=1 turns both off. Removal
// trigger: every owner device on a post-transition release
// for 30 days, then set the env flag, then delete the code in
// the next batch (docs/SECURITY_LIFECYCLE.md).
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

/** Failed proofs from one source against one device (rolling
 *  1-hour window) before that pair locks. */
export const MAX_PAIR_FAILURES = 5;

/** Pair/source lock duration in minutes. */
export const SOURCE_LOCK_MINUTES = 5;

/** Failed proofs from one source against any devices before
 *  the source locks (high: carrier-NAT fairness). */
export const MAX_SOURCE_FAILURES = 50;

/** Failed proofs for one device (rolling 1-hour window) before
 *  the device locks (high: a known device id must not be a
 *  cheap remote DoS lever). */
export const MAX_DEVICE_FAILURES = 100;

/** Device lock duration in minutes after too many failed proofs. */
export const DEVICE_LOCK_MINUTES = 15;

/** Successful authenticated calls per device per minute. */
export const MAX_CALLS_PER_MINUTE = 600;

/** The one uniform client-facing auth error (F-38). */
export const AUTH_FAILED_ERROR = "device authentication failed";

/** Generic server-side failure (DB/lockout store down). */
export const AUTH_UNAVAILABLE_ERROR = "authentication unavailable";

export const DEVICES_PATH = "/functions/v1/devices";

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function isValidDeviceId(value: string | null): value is string {
  return value !== null && UUID_RE.test(value);
}

function legacyProofsDisabled(): boolean {
  try {
    return Deno.env.get("PARADISE_DISABLE_LEGACY_PROOFS") === "1";
  } catch (_) {
    return false;
  }
}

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

/// The rate-limit source of a request (F-38). Only
/// cf-connecting-ip is trusted by default: it is set by the
/// gateway edge (which strips any client-supplied copy) —
/// live gateway behaviour is unverified from this repo, so
/// when it is absent the source is the shared key "unknown"
/// and the pair/device counters still apply. x-real-ip and
/// x-forwarded-for are client-presentable and honoured ONLY
/// when the operator explicitly sets
/// PARADISE_TRUST_PROXY_HEADERS=1 (a deployment known to sit
/// behind a proxy that overwrites them); then the LAST
/// forwarded entry (the one the trusted proxy appended) is
/// used, never the spoofable first. Capped at 64 characters.
export function clientSourceKey(req: Request): string {
  const connecting = req.headers.get("cf-connecting-ip");
  if (connecting !== null && connecting.trim().length > 0) {
    return connecting.trim().slice(0, 64);
  }
  let trustProxy = false;
  try {
    trustProxy = Deno.env.get("PARADISE_TRUST_PROXY_HEADERS") === "1";
  } catch (_) {
    trustProxy = false;
  }
  if (!trustProxy) return "unknown";
  const realIp = req.headers.get("x-real-ip");
  if (realIp !== null && realIp.trim().length > 0) {
    return realIp.trim().slice(0, 64);
  }
  const forwarded = req.headers.get("x-forwarded-for");
  if (forwarded !== null) {
    const entries = forwarded.split(",").map((x) => x.trim())
      .filter((x) => x.length > 0);
    if (entries.length > 0) {
      return entries[entries.length - 1].slice(0, 64);
    }
  }
  return "unknown";
}

/// The proof_failures key for one source+device pair.
export function pairLockKey(source: string, deviceId: string): string {
  return `pair|${source.slice(0, 64)}|${deviceId.slice(0, 64)}`;
}

/// The proof_failures key for the source-only backstop.
export function sourceLockKey(source: string): string {
  return `src|${source.slice(0, 64)}`;
}

/// Result of an auth check. [error] is always the uniform
/// client-facing string; [code] is coarse and non-enumerating:
/// 'auth' (any credential failure), 'clock' (timestamp outside
/// the window — reveals nothing about the device, lets the
/// client fix its clock), 'unavailable' (DB/lockout store
/// error, fail closed), 'rate' (successful-call quota).
export interface AuthResult {
  ok: boolean;
  error?: string;
  code?: "auth" | "clock" | "unavailable" | "rate";
  deviceId?: string;
}

function authFail(): AuthResult {
  return { ok: false, error: AUTH_FAILED_ERROR, code: "auth" };
}

function authUnavailable(context: string, error: unknown): AuthResult {
  console.error(
    `${context}: ${
      error instanceof Error ? error.message : JSON.stringify(error)
    }`,
  );
  return { ok: false, error: AUTH_UNAVAILABLE_ERROR, code: "unavailable" };
}

/// Records one proof failure. Returns false when the lockout
/// store could not be updated: the caller still rejects the
/// proof (fail closed for this request) and the failure is
/// logged, never silently ignored (F-38).
async function recordFailure(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  source: string,
  deviceId: string | null,
): Promise<boolean> {
  let ok = true;
  try {
    const { error } = await supabase.rpc("record_proof_failure", {
      p_source: source,
      p_device_id: deviceId,
    });
    if (error) {
      ok = false;
      console.error(
        `record_proof_failure failed: ${error.message ?? error.code ?? ""}`,
      );
    }
  } catch (e) {
    ok = false;
    console.error(`record_proof_failure threw: ${e}`);
  }
  // Pruning is awaited but bounded (F-38): it only deletes
  // day-old rows, and awaiting keeps an attacker-only traffic
  // pattern from growing the tables without bound.
  await pruneNonces(supabase);
  await pruneProofFailures(supabase);
  return ok;
}

async function resetFailures(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  source: string,
  deviceId: string,
): Promise<void> {
  try {
    const { error } = await supabase.rpc("reset_proof_failures", {
      p_source: source,
      p_device_id: deviceId,
    });
    if (error) {
      console.error(
        `reset_proof_failures failed: ${error.message ?? error.code ?? ""}`,
      );
    }
  } catch (e) {
    console.error(`reset_proof_failures threw: ${e}`);
  }
}

/// Successful-call quota (F-37/F-38): at most
/// MAX_CALLS_PER_MINUTE authenticated calls per device per
/// minute, counted atomically. A missing RPC (pre-migration
/// server) logs and allows — deploy order is migration first,
/// and quota must not lock the owner out during the window;
/// any other error fails closed.
export async function checkCallRate(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
): Promise<boolean> {
  try {
    const { data, error } = await supabase.rpc("check_and_record_rate", {
      p_kind: "call",
      p_key: deviceId,
      p_limit: MAX_CALLS_PER_MINUTE,
      p_window_seconds: 60,
    });
    if (error) {
      if (error.code === "PGRST202" || error.code === "42883") {
        console.error("check_and_record_rate missing (pre-migration)");
        return true;
      }
      console.error(
        `check_and_record_rate failed: ${error.message ?? error.code ?? ""}`,
      );
      return false;
    }
    return data === true;
  } catch (e) {
    console.error(`check_and_record_rate threw: ${e}`);
    return false;
  }
}

/// Claims a nonce for one endpoint, after the HMAC already
/// verified. Returns 'ok', 'replay' (already claimed), or
/// 'error' (store failure — fail closed, do not count as a
/// proof failure). Nonces are never claimed before the HMAC
/// checks, so an attacker cannot burn the owner's nonces.
async function claimNonce(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
  nonce: string,
  endpoint: string,
): Promise<"ok" | "replay" | "error"> {
  const { error } = await supabase.from("device_nonces").insert({
    device_id: deviceId,
    nonce,
    endpoint,
  });
  if (error === null) return "ok";
  if (error.code === "23505") return "replay";
  console.error(`nonce claim failed: ${error.message ?? error.code ?? ""}`);
  return "error";
}

async function pruneNonces(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<void> {
  try {
    const cutoff = new Date(Date.now() - 24 * 60 * 60 * 1000)
      .toISOString();
    const { error } = await supabase.from("device_nonces").delete()
      .lt("used_at", cutoff);
    if (error) console.error(`nonce prune failed: ${error.message ?? ""}`);
  } catch (e) {
    console.error(`nonce prune threw: ${e}`);
  }
}

async function pruneProofFailures(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<void> {
  try {
    const cutoff = new Date(Date.now() - 24 * 60 * 60 * 1000)
      .toISOString();
    const now = new Date().toISOString();
    const first = await supabase.from("proof_failures").delete()
      .lt("updated_at", cutoff)
      .is("locked_until", null);
    if (first.error) {
      console.error(`proof-failure prune failed: ${first.error.message ?? ""}`);
    }
    const second = await supabase.from("proof_failures").delete()
      .lt("updated_at", cutoff)
      .lt("locked_until", now);
    if (second.error) {
      console.error(
        `proof-failure prune failed: ${second.error.message ?? ""}`,
      );
    }
  } catch (e) {
    console.error(`proof-failure prune threw: ${e}`);
  }
}

/// Validates the timestamp header alone. Returns 'clock' when
/// well-formed but outside the window, 'malformed' otherwise,
/// null when valid. Malformed proofs never count.
function validateTimestamp(
  timestamp: string | null,
): "clock" | "malformed" | null {
  if (timestamp === null || timestamp.length === 0) return "malformed";
  const timestampSeconds = Number(timestamp);
  if (!Number.isInteger(timestampSeconds)) return "malformed";
  const nowSeconds = Math.floor(Date.now() / 1000);
  if (Math.abs(nowSeconds - timestampSeconds) > PROOF_WINDOW_SECONDS) {
    return "clock";
  }
  return null;
}

function validateNonce(nonce: string | null): boolean {
  return nonce !== null && /^[0-9a-f]{32}$/.test(nonce);
}

type DeviceLoad =
  // deno-lint-ignore no-explicit-any
  | { kind: "ok"; keyBytes: Uint8Array; row: any }
  | { kind: "missing" }
  | { kind: "error"; error: unknown };

/// Loads one device row. A DB error is NOT "not registered"
/// (F-38): it must neither count as a proof failure nor lock
/// the owner out, so it is reported distinctly and the caller
/// fails closed with 'unavailable'. Pre-migration servers lack
/// revoked_at/key_expires_at: that exact shape retries with
/// the old column list (deploy order is migration first).
async function loadDevice(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
): Promise<DeviceLoad> {
  let result = await supabase
    .from("device_auth")
    .select("sync_key, locked_until, revoked_at, key_expires_at")
    .eq("id", deviceId)
    .maybeSingle();
  if (
    result.error &&
    (result.error.code === "42703" || result.error.code === "PGRST204")
  ) {
    result = await supabase
      .from("device_auth")
      .select("sync_key, locked_until")
      .eq("id", deviceId)
      .maybeSingle();
  }
  if (result.error) return { kind: "error", error: result.error };
  if (result.data === null) return { kind: "missing" };
  const keyBytes = hexToBytes(result.data.sync_key as string);
  if (keyBytes === null || keyBytes.length !== 32) {
    return { kind: "missing" };
  }
  return { kind: "ok", keyBytes, row: result.data };
}

function isLockedUntil(value: unknown): boolean {
  return typeof value === "string" &&
    new Date(value).getTime() > Date.now();
}

/// True when either the pair lock or the source-only backstop
/// is active. A read error fails closed ('error').
async function lockState(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  source: string,
  deviceId: string,
): Promise<"locked" | "open" | "error"> {
  for (const key of [pairLockKey(source, deviceId), sourceLockKey(source)]) {
    const { data, error } = await supabase
      .from("proof_failures")
      .select("locked_until")
      .eq("source_key", key)
      .maybeSingle();
    if (error) {
      console.error(`lockout read failed: ${error.message ?? ""}`);
      return "error";
    }
    if (data !== null && isLockedUntil(data.locked_until)) return "locked";
  }
  return "open";
}

/// Verifies the device headers of a protected call against its
/// raw request body. [endpointPath] is the path the CLIENT
/// signs — one of the exported *_PATH constants, never
/// new URL(req.url).pathname (D-107).
export async function verifyDeviceAuth(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
  rawBody: string,
  endpointPath: string,
): Promise<AuthResult> {
  const deviceId = req.headers.get("X-Sync-Device");
  const timestamp = req.headers.get("X-Sync-Timestamp");
  const nonce = req.headers.get("X-Sync-Nonce");
  const proof = req.headers.get("X-Sync-Proof");
  const source = clientSourceKey(req);
  if (!isValidDeviceId(deviceId)) return authFail();
  if (proof === null || !/^[0-9a-f]{64}$/.test(proof)) return authFail();
  const tsState = validateTimestamp(timestamp);
  if (tsState === "clock") {
    return { ok: false, error: AUTH_FAILED_ERROR, code: "clock" };
  }
  if (tsState !== null || !validateNonce(nonce)) return authFail();

  const locks = await lockState(supabase, source, deviceId);
  if (locks === "error") {
    return authUnavailable("lockout read", "proof_failures unreadable");
  }
  if (locks === "locked") return authFail();

  const device = await loadDevice(supabase, deviceId);
  if (device.kind === "error") {
    return authUnavailable("device lookup", device.error);
  }
  if (device.kind === "missing") {
    await recordFailure(supabase, source, deviceId);
    return authFail();
  }
  if (
    isLockedUntil(device.row.locked_until) ||
    device.row.revoked_at != null ||
    (typeof device.row.key_expires_at === "string" &&
      !isLockedUntil(device.row.key_expires_at))
  ) {
    // Locked, revoked, or expired key: one uniform answer.
    // (key_expires_at in the past means expired; a future
    // value is a live key.)
    return authFail();
  }

  const bodyHash = await sha256Hex(rawBody);
  const path = endpointPath;
  const ts = timestamp as string;
  const nc = nonce as string;

  const accept = async (): Promise<AuthResult> => {
    const claim = await claimNonce(supabase, deviceId, nc, path);
    if (claim === "error") {
      return authUnavailable("nonce claim", "device_nonces unwritable");
    }
    if (claim === "replay") {
      await recordFailure(supabase, source, deviceId);
      return authFail();
    }
    if (!await checkCallRate(supabase, deviceId)) {
      return { ok: false, error: AUTH_FAILED_ERROR, code: "rate" };
    }
    await resetFailures(supabase, source, deviceId);
    await pruneNonces(supabase);
    await pruneProofFailures(supabase);
    // Best-effort last-seen for the device list; never blocks.
    try {
      await supabase.from("device_auth")
        .update({ last_seen_at: new Date().toISOString() })
        .eq("id", deviceId);
    } catch (_) {
      // Pre-migration column or transient error: ignore.
    }
    return { ok: true, deviceId };
  };

  const pathBound = await hmacHex(
    device.keyBytes,
    `POST\n${path}\n${ts}\n${nc}\n${bodyHash}`,
  );
  if (constantTimeEqualHex(pathBound, proof)) return accept();

  // Legacy pathless form: sync-ingest only, transition-only,
  // and never when the v2 form was presented and failed for a
  // different endpoint (the nonce claim binds it regardless).
  if (path === SYNC_INGEST_PATH && !legacyProofsDisabled()) {
    const pathless = await hmacHex(
      device.keyBytes,
      `POST\n${ts}\n${nc}\n${bodyHash}`,
    );
    if (constantTimeEqualHex(pathless, proof)) return accept();
  }

  await recordFailure(supabase, source, deviceId);
  return authFail();
}

/// Verifies a key-rotation proof for pin-register. Presenting
/// a nonce forces the v2 form — a failed v2 proof never falls
/// through to the legacy form (no downgrade, F-37). The legacy
/// no-nonce form is transition-only and single-use: its proof
/// hash is claimed as a nonce, closing the 300-second replay
/// window that could revert a newer rotation. An expired (but
/// unrevoked) key may still rotate — that is how an offline
/// device renews; a revoked device may not.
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
): Promise<AuthResult> {
  if (!isValidDeviceId(deviceId)) return authFail();
  if (proof === null || !/^[0-9a-f]{64}$/.test(proof)) return authFail();
  const tsState = validateTimestamp(timestamp);
  if (tsState === "clock") {
    return { ok: false, error: AUTH_FAILED_ERROR, code: "clock" };
  }
  if (tsState !== null) return authFail();
  if (nonce !== null && !validateNonce(nonce)) return authFail();

  const locks = await lockState(supabase, source, deviceId);
  if (locks === "error") {
    return authUnavailable("lockout read", "proof_failures unreadable");
  }
  if (locks === "locked") return authFail();

  const device = await loadDevice(supabase, deviceId);
  if (device.kind === "error") {
    return authUnavailable("device lookup", device.error);
  }
  if (device.kind === "missing") {
    await recordFailure(supabase, source, deviceId);
    return authFail();
  }
  if (isLockedUntil(device.row.locked_until) || device.row.revoked_at != null) {
    return authFail();
  }
  const ts = timestamp as string;
  const bodyHash = await sha256Hex(rawBody);

  if (nonce !== null) {
    const v2 = await hmacHex(
      device.keyBytes,
      `pin-register\n${method}\n${path}\n${ts}\n${nonce}\n${bodyHash}`,
    );
    if (!constantTimeEqualHex(v2, proof)) {
      await recordFailure(supabase, source, deviceId);
      return authFail();
    }
    const claim = await claimNonce(
      supabase,
      deviceId,
      nonce,
      PIN_REGISTER_PATH,
    );
    if (claim === "error") {
      return authUnavailable("nonce claim", "device_nonces unwritable");
    }
    if (claim === "replay") {
      await recordFailure(supabase, source, deviceId);
      return authFail();
    }
    await resetFailures(supabase, source, deviceId);
    return { ok: true, deviceId };
  }

  if (legacyProofsDisabled()) return authFail();
  const legacy = await hmacHex(
    device.keyBytes,
    `pin-register\n${ts}\n${bodyHash}`,
  );
  if (!constantTimeEqualHex(legacy, proof)) {
    await recordFailure(supabase, source, deviceId);
    return authFail();
  }
  // Single-use: claim the proof hash so the identical legacy
  // proof can never be replayed inside its window.
  const claimKey = (await sha256Hex(`legacy-rotation\n${proof}`)).slice(0, 32);
  const claim = await claimNonce(
    supabase,
    deviceId,
    claimKey,
    PIN_REGISTER_PATH,
  );
  if (claim === "error") {
    return authUnavailable("nonce claim", "device_nonces unwritable");
  }
  if (claim === "replay") {
    await recordFailure(supabase, source, deviceId);
    return authFail();
  }
  await resetFailures(supabase, source, deviceId);
  return { ok: true, deviceId };
}

/// Verifies the wipe-confirm header for wipe-data: a second,
/// domain-separated HMAC over `wipe-confirm\n<timestamp>\n<nonce>`
/// with the same timestamp and nonce as the device proof.
/// Honesty (F-37): this is the SAME device key, auto-added by
/// the client — it stops cross-endpoint proof reuse, it is
/// NOT PIN proof and NOT a second factor. The PIN step is
/// enforced locally in the app before the wipe call; the
/// server never sees the PIN (a server-side PIN verifier for
/// a 4-digit PIN would be a brute-force target). Returns the
/// uniform error or null when valid.
export async function verifyWipeConfirm(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  deviceId: string,
  timestamp: string | null,
  nonce: string | null,
  confirm: string | null,
): Promise<string | null> {
  if (
    timestamp === null || nonce === null || confirm === null ||
    !/^[0-9a-f]{64}$/.test(confirm)
  ) {
    return AUTH_FAILED_ERROR;
  }
  const device = await loadDevice(supabase, deviceId);
  if (device.kind !== "ok") return AUTH_FAILED_ERROR;
  const expected = await hmacHex(
    device.keyBytes,
    `wipe-confirm\n${timestamp}\n${nonce}`,
  );
  if (!constantTimeEqualHex(expected, confirm)) return AUTH_FAILED_ERROR;
  return null;
}
