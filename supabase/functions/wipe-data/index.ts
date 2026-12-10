// wipe-data Edge Function (Paradise-Flutter).
//
// The owner's "wipe all data" feature: deletes EVERY user-data row
// from every table in the public schema of the Paradise-Flutter
// Supabase project, plus every object in the private Storage bucket
// `property-photos`. This is irreversible. There is no undo, no
// trash, no recovery: once the function returns 200, the server
// holds no user data at all, and the owner's device must be
// re-registered (the device_auth row is deleted too, last).
//
// Security rules (same pattern as sync-ingest, D-012 / D-033):
// - The Supabase gateway verifies the anon-key JWT first
//   (verify_jwt: true). The JWT alone is not enough.
// - Device authentication (D-033): the caller must also prove it
//   knows the device sync key (derived from the owner's PIN) with
//   the X-Sync-Timestamp / X-Sync-Proof headers, computed over the
//   exact raw request body. Without a valid proof the function
//   answers 401 and deletes nothing. See
//   supabase/functions/_shared/device_auth.ts.
// - The service_role key comes ONLY from the Deno environment
//   (SUPABASE_SERVICE_ROLE_KEY). Supabase injects this variable
//   into Edge Functions automatically; it must NOT be set as a
//   custom project secret — the Management API rejects any secret
//   name starting with `SUPABASE_`. It is never hard-coded, never
//   logged and never returned.
// - RLS is enabled on every table with deliberately NO permissive
//   policies, so the anon key cannot read or write any of these
//   tables directly. The service_role key bypasses RLS.
// - The device_auth row is deleted LAST, after the proof has
//   already been verified: deleting it first would destroy the
//   very key the proof is checked against.
//
// Behaviour:
// - Accepts POST {} (an empty JSON object) with an
//   `Authorization: Bearer <anon key>` header.
// - Deletes all rows from bank_accounts, transactions,
//   sync_outbox, properties, deals, obligations,
//   personal_assets, journal_entries, phase5_trash, share_links
//   and device_auth (the former 'people' table was dropped,
//   migration 20261211000001 — R-260), and removes every object in the
//   `property-photos` bucket. An empty table or an empty bucket
//   counts as 0 deleted: that is success, not an error.
// - Returns 200 { deleted: { bank_accounts, transactions,
//   sync_outbox, properties, deals, obligations,
//   personal_assets, journal_entries, phase5_trash, share_links,
//   device_auth, property_photos } } with the counts of rows and
//   objects actually deleted.
// - A missing/invalid JWT or a missing/invalid/expired/locked
//   device proof returns 401 { errors: [...] } and deletes
//   nothing. A malformed body returns 400. A 500 is returned only
//   on a real server failure (a delete that errors), naming the
//   table or step that failed and reporting how much was already
//   deleted, so a partial wipe is never reported as success.

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// Device authentication (D-033), INLINED from
// supabase/functions/_shared/device_auth.ts instead of imported:
// the Management API multipart deploy endpoint stores the uploaded
// files in one flat source directory (entrypoint `index.ts`), so a
// relative import of `../_shared/device_auth.ts` cannot resolve —
// verified 2026-12-10, the deploy failed to bundle with
// 'Module not found ".../_shared/device_auth.ts"'. The code below
// is a verbatim copy of the shared module's proof verification
// (constants, HMAC check, lockout) and must be kept in sync with
// it if D-033 ever changes. The behaviour is identical: the
// caller proves it knows the device sync key (derived from the
// owner's PIN) with the X-Sync-Timestamp / X-Sync-Proof headers
// (lowercase hex HMAC-SHA256 of `timestamp + "\n" + raw request
// body`); the timestamp must be within 300 seconds of the server
// clock; 5 failed proofs lock the device for 5 minutes; a
// successful proof resets the counter.

/** The single device-auth row id (single-manager app, D-018). */
const DEVICE_AUTH_ID = "primary";

/** Timestamp window in seconds: proofs older or newer are refused. */
const PROOF_WINDOW_SECONDS = 300;

/** Failed proofs before the device locks. */
const MAX_PROOF_FAILURES = 5;

/** Lock duration in minutes after too many failed proofs. */
const PROOF_LOCK_MINUTES = 5;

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
async function verifyDeviceProof(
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
async function verifyDeviceAuth(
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

const BUCKET = "property-photos";

/// Tables wiped, in deletion order: children before parents, so a
/// foreign key can never block a delete (transactions reference
/// bank_accounts, deals reference properties, obligations and
/// journal entries reference deals, share_links reference
/// properties). device_auth is deliberately last: the device proof
/// is verified against that row before anything is deleted.
const TABLES = [
  "transactions",
  "sync_outbox",
  "journal_entries",
  "obligations",
  "deals",
  "share_links",
  "properties",
  "personal_assets",
  "phase5_trash",
  "bank_accounts",
  "device_auth",
] as const;

type TableName = (typeof TABLES)[number];

/// Response keys, in the contract order: the financial tables
/// first, then the Phase 5 tables, then the auth row, then the
/// Storage bucket count.
type DeletedCounts = {
  bank_accounts: number;
  transactions: number;
  sync_outbox: number;
  properties: number;
  deals: number;
  obligations: number;
  personal_assets: number;
  journal_entries: number;
  phase5_trash: number;
  share_links: number;
  device_auth: number;
  property_photos: number;
};

function emptyDeleted(): DeletedCounts {
  return {
    bank_accounts: 0,
    transactions: 0,
    sync_outbox: 0,
    properties: 0,
    deals: 0,
    obligations: 0,
    personal_assets: 0,
    journal_entries: 0,
    phase5_trash: 0,
    share_links: 0,
    device_auth: 0,
    property_photos: 0,
  };
}

function jsonResponse(
  status: number,
  body: { deleted?: DeletedCounts; errors: string[] },
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/// Lists every object path in the bucket, recursing into folders
/// (photos live under `property-photos/<property uuid>/<file>`).
/// Returns the paths, or an error message when listing fails.
async function listBucketObjects(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<{ paths: string[]; error: string | null }> {
  const paths: string[] = [];
  const folders: string[] = [""];
  while (folders.length > 0) {
    const folder = folders.pop() as string;
    const { data, error } = await supabase.storage
      .from(BUCKET)
      .list(folder, { limit: 1000 });
    if (error) {
      return { paths: [], error: `failed to list ${BUCKET}/${folder}: ${error.message}` };
    }
    for (const item of data ?? []) {
      const path = folder === "" ? item.name : `${folder}/${item.name}`;
      // A listed item with no id is a folder; a file has an id.
      if (item.id === null) {
        folders.push(path);
      } else {
        paths.push(path);
      }
    }
  }
  return { paths, error: null };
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
  // exact raw body bytes, so the body is read as text first, and
  // the proof is verified BEFORE the body is parsed and before
  // anything is deleted. A failed proof deletes nothing.
  const rawBody = await req.text();
  const deviceCheck = await verifyDeviceAuth(req, supabase, rawBody);
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      errors: [deviceCheck.error ?? "device authentication failed"],
    });
  }

  let body: unknown;
  try {
    body = JSON.parse(rawBody);
  } catch {
    return jsonResponse(400, {
      errors: ["request body must be valid JSON"],
    });
  }
  if (
    typeof body !== "object" || body === null || Array.isArray(body)
  ) {
    return jsonResponse(400, {
      errors: ["request body must be a JSON object"],
    });
  }

  const deleted = emptyDeleted();

  // Storage first: if removing the photos fails, the tables are
  // still untouched, so the wipe can be retried cleanly.
  const listed = await listBucketObjects(supabase);
  if (listed.error !== null) {
    return jsonResponse(500, { deleted, errors: [listed.error] });
  }
  if (listed.paths.length > 0) {
    // Remove in batches of 100 (the Storage API limit per call).
    for (let i = 0; i < listed.paths.length; i += 100) {
      const batch = listed.paths.slice(i, i + 100);
      const { data, error } = await supabase.storage
        .from(BUCKET)
        .remove(batch);
      if (error) {
        return jsonResponse(500, {
          deleted,
          errors: [`failed to delete objects from ${BUCKET}: ${error.message}`],
        });
      }
      deleted.property_photos += data?.length ?? 0;
    }
  }

  // Then every table, device_auth last.
  for (const table of TABLES) {
    // Every table has an `id` primary key. The uuid tables never
    // hold the all-zero uuid; device_auth holds the single text id
    // 'primary', never the empty string. So "not equal to the
    // impossible id" deletes every row and nothing else.
    const impossibleId = table === "device_auth"
      ? ""
      : "00000000-0000-0000-0000-000000000000";
    const { data, error } = await supabase
      .from(table)
      .delete()
      .neq("id", impossibleId)
      .select("id");
    if (error) {
      return jsonResponse(500, {
        deleted,
        errors: [`failed to delete ${table}: ${error.message}`],
      });
    }
    deleted[table as TableName] = data?.length ?? 0;
  }

  return jsonResponse(200, { deleted, errors: [] });
});
