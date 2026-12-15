// share-links Edge Function (Paradise-Flutter, D-031).
//
// Creates, lists and revokes public share links for property
// files. The Flutter app calls this function with the anon key
// (verify_jwt true); the function validates the request and writes
// the `share_links` table with the service_role key (D-012). Device
// authentication (D-033): the caller must also prove it knows the
// device sync key with the X-Sync-Timestamp / X-Sync-Proof headers. RLS
// is enabled on the table with deliberately NO permissive policies,
// so the anon key cannot read or write it directly.
//
// Behaviour:
// - Accepts POST { action, ... }.
// - action 'create': { property_id, expires_at, allow_location,
//   photo_paths }. The property must exist; expires_at must be an
//   ISO timestamp in the future, null (explicit never-expiring,
//   the owner's choice), or absent (defaults to 7 days, R-357:
//   links expire by default); every photo
//   path must be a storage reference inside this property's
//   folder (`property-photos/<property uuid>/...`) with no `..`
//   or backslash anywhere in it (R-341, the same rule photo-url
//   always applied), so a link can only share this file's own
//   uploaded photos and a crafted path cannot traverse out. The token is 32
//   random hex characters. Returns { link }, including the public
//   URL: the GitHub Pages static page (P-01), NOT the function
//   URL (public-share returns JSON only):
//   `https://rasoolkhcrm.github.io/Paradise-flutter/share/#token=<token>`
//   (fragment, audit Low batch 11: fragments never reach server
//   logs or history sync; the page still accepts old ?token=
//   links and strips the query from the address bar).
// - action 'list': { property_id }. Returns { links }, newest
//   first, each with its public URL.
// - action 'revoke': { token }. Sets enabled=false; the link
//   stops opening at once. Returns { ok: true }; an unknown token
//   is 404.
// - Any invalid request is rejected with 400 and nothing is
//   written. The public page itself is the static page in
//   docs/share/index.html (GitHub Pages, P-01); public-share only
//   returns the JSON it renders.

import {
  deviceAuthClient,
  SHARE_LINKS_PATH,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  hasValidAuthorization,
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";
import { parsePropertyPhotoRef } from "../_shared/photo_guard.ts";

/** Default share-link lifetime when the caller gives no
 *  expiry (R-357): links expire by default; never-expiring is
 *  an explicit owner choice (expires_at: null), not a default. */
export const DEFAULT_EXPIRY_DAYS = 7;

/** Server maximum for a finite expiry (audit Low, batch 11):
 *  one year. Explicit never-expiring (null) stays allowed —
 *  it is the owner's deliberate choice — but a finite date
 *  centuries out is a typo or abuse, not a choice. Legacy
 *  never-expiring rows are NOT backfilled: they cannot be
 *  told apart from an explicit owner choice, and breaking
 *  that choice is worse than keeping them (documented in
 *  the README; the owner can revoke any of them). */
export const MAX_EXPIRY_DAYS = 365;

/** List page bound (audit Low, batch 11): newest first, at
 *  most this many rows per call. */
export const MAX_LIST_LIMIT = 200;

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Request body cap (R-341) and photo_paths count cap: a share
 *  link carries at most a property's photo list. */
const MAX_BODY_BYTES = 64 * 1024;
const MAX_PHOTO_PATHS = 100;

type JsonObject = Record<string, unknown>;

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function jsonResponse(status: number, body: JsonObject): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function randomToken(): string {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// The public page URL for a share link (P-01): the static page
/// in docs/share/index.html, served by GitHub Pages. It reads the
/// token from the URL and fetches the JSON from public-share.
/// The function URL itself returns JSON only and is NOT the
/// customer-facing link anymore.
const SHARE_PAGE_URL = "https://rasoolkhcrm.github.io/Paradise-flutter/share/";

function publicUrl(token: string): string {
  return `${SHARE_PAGE_URL}#token=${token}`;
}

/// SHA-256 hex of a share token (F-37): only the hash is
/// stored; the plaintext exists once, in the create response
/// (and the creating device's local cache).
export async function tokenHash(token: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(token),
  );
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

/// [plainToken] is present only in the create response. List
/// rows carry no token/url (hash at rest); the client merges
/// its locally cached token for links it created.
function linkJson(row: JsonObject, plainToken?: string): JsonObject {
  return {
    id: row.id,
    property_id: row.property_id,
    token: plainToken ?? null,
    url: plainToken ? publicUrl(plainToken) : null,
    enabled: row.enabled,
    expires_at: row.expires_at,
    allow_location: row.allow_location,
    photo_paths: row.photo_paths,
    created_at: row.created_at,
  };
}

/**
 * The share-links handler, exported for unit tests with a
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
    return jsonResponse(405, { ok: false, errors: ["only POST is allowed"] });
  }

  if (!hasValidAuthorization(req)) {
    return jsonResponse(401, {
      ok: false,
      errors: ["missing Authorization Bearer token"],
    });
  }

  if (supabase === null) {
    return jsonResponse(500, {
      ok: false,
      errors: ["server is not configured"],
    });
  }

  // Device authentication (D-033): the proof is computed over the
  // exact raw body bytes, so the body is read as text first.
  // The read is size-capped (R-341) before anything hashes it.
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, {
      ok: false,
      errors: ["request body is too large"],
    });
  }
  const deviceCheck = await verifyDeviceAuth(
    req,
    supabase,
    rawBody,
    SHARE_LINKS_PATH,
  );
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      ok: false,
      errors: [deviceCheck.error ?? "device authentication failed"],
      code: deviceCheck.code ?? "auth",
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
  const action = body.action;
  if (typeof action !== "string") {
    return jsonResponse(400, { ok: false, errors: ["action must be text"] });
  }

  if (action === "create") {
    const propertyId = body.property_id;
    if (typeof propertyId !== "string" || !UUID_RE.test(propertyId)) {
      return jsonResponse(400, {
        ok: false,
        errors: ["property_id must be a uuid"],
      });
    }
    // Default expiry (R-357): a link created without an expiry
    // choice expires after 7 days — never-expiring is only the
    // explicit null the owner picks in the UI, never a default.
    const expiresAt = body.expires_at === undefined
      ? new Date(Date.now() + DEFAULT_EXPIRY_DAYS * 24 * 60 * 60 * 1000)
        .toISOString()
      : body.expires_at;
    if (
      expiresAt !== null &&
      (typeof expiresAt !== "string" || Number.isNaN(Date.parse(expiresAt)) ||
        Date.parse(expiresAt) <= Date.now() ||
        Date.parse(expiresAt) >
          Date.now() + MAX_EXPIRY_DAYS * 24 * 60 * 60 * 1000)
    ) {
      return jsonResponse(400, {
        ok: false,
        errors: [
          "expires_at must be null or a future ISO timestamp within one year",
        ],
      });
    }
    if (typeof body.allow_location !== "boolean") {
      return jsonResponse(400, {
        ok: false,
        errors: ["allow_location must be a boolean"],
      });
    }
    const photoPaths = body.photo_paths;
    if (
      !Array.isArray(photoPaths) ||
      photoPaths.length > MAX_PHOTO_PATHS ||
      photoPaths.some((p) => {
        if (typeof p !== "string") return true;
        const parsed = parsePropertyPhotoRef(p);
        return parsed === null ||
          parsed.propertyId !== String(propertyId).toLowerCase();
      })
    ) {
      return jsonResponse(400, {
        ok: false,
        errors: [
          "photo_paths must be storage references inside this property's folder",
        ],
      });
    }
    const { data: property, error: propertyError } = await supabase
      .from("properties")
      .select("id, photo_urls")
      .eq("id", propertyId)
      .maybeSingle();
    if (propertyError) {
      logServerError("share-links: failed to check property", propertyError);
      return jsonResponse(500, {
        ok: false,
        errors: ["failed to check property"],
      });
    }
    if (!property) {
      return jsonResponse(404, { ok: false, errors: ["unknown property_id"] });
    }
    // F-27: a link may only carry photos the property still
    // lists — never an orphaned or removed object.
    const listed = Array.isArray(property.photo_urls)
      ? property.photo_urls as string[]
      : [];
    if ((photoPaths as string[]).some((ref) => !listed.includes(ref))) {
      return jsonResponse(400, {
        ok: false,
        errors: ["photo_paths must be photos of this property"],
      });
    }
    const plainToken = randomToken();
    let { data, error } = await supabase
      .from("share_links")
      .insert({
        property_id: propertyId,
        token: null,
        token_hash: await tokenHash(plainToken),
        enabled: true,
        expires_at: expiresAt,
        allow_location: body.allow_location,
        photo_paths: photoPaths,
      })
      .select()
      .single();
    if (error && (error.code === "42703" || error.code === "PGRST204")) {
      // Pre-migration server: plaintext column only.
      ({ data, error } = await supabase
        .from("share_links")
        .insert({
          property_id: propertyId,
          token: plainToken,
          enabled: true,
          expires_at: expiresAt,
          allow_location: body.allow_location,
          photo_paths: photoPaths,
        })
        .select()
        .single());
    }
    if (error || !data) {
      if (error) logServerError("share-links: failed to create link", error);
      return jsonResponse(500, {
        ok: false,
        errors: ["failed to create link"],
      });
    }
    return jsonResponse(200, { ok: true, link: linkJson(data, plainToken) });
  }

  if (action === "list") {
    const propertyId = body.property_id;
    if (typeof propertyId !== "string" || !UUID_RE.test(propertyId)) {
      return jsonResponse(400, {
        ok: false,
        errors: ["property_id must be a uuid"],
      });
    }
    // Bounded list (audit Low, batch 11): limit/offset are
    // validated and clamped; the default page is the newest
    // 100, never the whole table.
    const rawLimit = body.limit;
    const rawOffset = body.offset;
    const limit = typeof rawLimit === "number" && Number.isFinite(rawLimit)
      ? Math.min(Math.max(Math.trunc(rawLimit), 1), MAX_LIST_LIMIT)
      : 100;
    const offset = typeof rawOffset === "number" && Number.isFinite(rawOffset)
      ? Math.min(Math.max(Math.trunc(rawOffset), 0), 100000)
      : 0;
    const { data, error } = await supabase
      .from("share_links")
      .select("*")
      .eq("property_id", propertyId)
      .order("created_at", { ascending: false })
      .range(offset, offset + limit - 1);
    if (error) {
      logServerError("share-links: failed to list links", error);
      return jsonResponse(500, {
        ok: false,
        errors: ["failed to list links"],
      });
    }
    return jsonResponse(200, {
      ok: true,
      links: (data ?? []).map((row: JsonObject) => linkJson(row)),
    });
  }

  if (action === "revoke") {
    // Revoke by link id (the list no longer carries tokens) or
    // by the plaintext token (older clients / cached links).
    const id = body.id;
    const token = body.token;
    let query = supabase.from("share_links")
      .update({ enabled: false, updated_at: new Date().toISOString() });
    if (typeof id === "string" && UUID_RE.test(id)) {
      query = query.eq("id", id);
    } else if (
      typeof token === "string" && token.length > 0 && token.length <= 128
    ) {
      query = query.eq("token_hash", await tokenHash(token));
    } else {
      return jsonResponse(400, {
        ok: false,
        errors: ["revoke needs a link id or token"],
      });
    }
    let { data, error } = await query.select("id");
    if (
      (!data || data.length === 0) && !error &&
      typeof token === "string" && token.length > 0
    ) {
      // Legacy plaintext row (created before the hash migration
      // or by an old function in the deploy window).
      ({ data, error } = await supabase.from("share_links")
        .update({ enabled: false, updated_at: new Date().toISOString() })
        .eq("token", token)
        .select("id"));
    }
    if (error) {
      logServerError("share-links: failed to revoke link", error);
      return jsonResponse(500, {
        ok: false,
        errors: ["failed to revoke link"],
      });
    }
    if (!data || data.length === 0) {
      return jsonResponse(404, { ok: false, errors: ["unknown token"] });
    }
    return jsonResponse(200, { ok: true });
  }

  return jsonResponse(400, {
    ok: false,
    errors: ["action must be 'create', 'list' or 'revoke'"],
  });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
