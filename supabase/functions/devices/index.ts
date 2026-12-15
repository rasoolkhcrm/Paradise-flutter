// devices Edge Function (deep-audit batch 9, F-37): the
// owner's per-device lifecycle list. First registration stays
// open (D-106, owner's accepted risk) — this function does not
// lock registration; it lets the owner SEE every registered
// device and REVOKE a lost one, after which that device's key
// is rejected everywhere (verifyDeviceAuth + pin-register).
// Revoking your own current device is refused, so the owner
// cannot lock themselves out from the only device in hand;
// revoke the lost device from a surviving one.
//
// - POST { action: 'list' } -> { ok, devices: [{ id, label,
//   platform, created_at, last_seen_at, key_expires_at,
//   revoked, current }] } (never the sync key).
// - POST { action: 'revoke', device_id } -> { ok: true }.
// Device-proof authenticated like every protected function.

import {
  AUTH_FAILED_ERROR,
  deviceAuthClient,
  DEVICES_PATH,
  isValidDeviceId,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  hasValidAuthorization,
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";

const MAX_BODY_BYTES = 16 * 1024;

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

export async function handleRequest(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { status: 204 });
  if (req.method !== "POST") {
    return jsonResponse(405, { ok: false, errors: ["only POST is allowed"] });
  }
  if (!hasValidAuthorization(req)) {
    return jsonResponse(401, {
      ok: false,
      errors: ["missing or invalid Authorization"],
    });
  }
  if (supabase === null) {
    return jsonResponse(500, {
      ok: false,
      errors: ["server is not configured"],
    });
  }
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, {
      ok: false,
      errors: ["request body is too large"],
    });
  }
  const check = await verifyDeviceAuth(req, supabase, rawBody, DEVICES_PATH);
  if (!check.ok) {
    return jsonResponse(check.code === "unavailable" ? 503 : 401, {
      ok: false,
      errors: [check.error ?? AUTH_FAILED_ERROR],
      code: check.code ?? "auth",
    });
  }
  let body: unknown;
  try {
    body = JSON.parse(rawBody);
  } catch {
    return jsonResponse(400, {
      ok: false,
      errors: ["request body must be valid JSON"],
    });
  }
  if (!isRecord(body)) {
    return jsonResponse(400, {
      ok: false,
      errors: ["request body must be an object"],
    });
  }

  if (body.action === "list") {
    let result = await supabase
      .from("device_auth")
      .select(
        "id, label, platform, created_at, last_seen_at, " +
          "key_expires_at, revoked_at",
      )
      .order("created_at", { ascending: true });
    if (
      result.error &&
      (result.error.code === "42703" || result.error.code === "PGRST204")
    ) {
      result = await supabase.from("device_auth")
        .select("id, created_at")
        .order("created_at", { ascending: true });
    }
    if (result.error) {
      logServerError("devices: list failed", result.error);
      return jsonResponse(500, { ok: false, errors: ["device list failed"] });
    }
    const devices = (result.data ?? []).map((row: JsonObject) => ({
      id: row.id,
      label: row.label ?? "",
      platform: row.platform ?? "",
      created_at: row.created_at ?? null,
      last_seen_at: row.last_seen_at ?? null,
      key_expires_at: row.key_expires_at ?? null,
      revoked: row.revoked_at != null,
      current: row.id === check.deviceId,
    }));
    return jsonResponse(200, { ok: true, devices });
  }

  if (body.action === "revoke") {
    const target = body.device_id;
    if (!isValidDeviceId(typeof target === "string" ? target : null)) {
      return jsonResponse(400, {
        ok: false,
        errors: ["device_id must be a UUID"],
      });
    }
    if (target === check.deviceId) {
      return jsonResponse(400, {
        ok: false,
        errors: ["the current device cannot revoke itself"],
      });
    }
    const { data, error } = await supabase
      .from("device_auth")
      .update({
        revoked_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      })
      .eq("id", target)
      .select("id");
    if (error) {
      logServerError("devices: revoke failed", error);
      return jsonResponse(500, { ok: false, errors: ["revoke failed"] });
    }
    if (!data || data.length === 0) {
      return jsonResponse(404, { ok: false, errors: ["unknown device"] });
    }
    return jsonResponse(200, { ok: true });
  }

  return jsonResponse(400, {
    ok: false,
    errors: ["action must be 'list' or 'revoke'"],
  });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
