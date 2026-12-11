// sync-pull Edge Function (Paradise-Flutter, D-029, F-01/F-06).
//
// The download half of sync: returns the server tables so a
// second device (Windows) can show the same data the phone
// uploaded — properties, deals, transactions and balances
// (R-017). The Flutter app calls this function with the anon key
// (verify_jwt true); the function reads the tables with the
// service_role key (D-012). Device authentication (D-033, v2
// protocol): the caller must also prove it knows the device sync
// key with the X-Sync-Device / X-Sync-Timestamp / X-Sync-Nonce /
// X-Sync-Proof headers, bound to this endpoint. RLS is enabled
// on every table with deliberately NO permissive policies, so the
// anon key cannot read them directly.
//
// Behaviour (F-06: cursor pagination, the old 5000-row silent
// truncation is gone):
// - Accepts POST {} for the first page, or POST
//   { cursors: { <table>: { value, id } } } to continue a table
//   from its last returned row.
// - Returns one key per table, each a page object:
//   { rows, has_more, next_cursor } where next_cursor is
//   { value, id } or null on the last page. Page size is 500 rows
//   per table; the client loops pages until has_more is false for
//   every table and merges the rows into one snapshot.
// - The cursor is a keyset (order value, id): rows are never
//   skipped or repeated, even when many rows share the same
//   timestamp, and a transaction with no occurred_at is never
//   dropped. Tables: bank_accounts, transactions, properties,
//   deals, obligations, personal_assets, journal_entries,
//   phase5_trash. (The former 'people' key is gone: the table was
//   dropped, migration 20261211000001 — R-260 removed the People
//   section.)
//
// Snapshot-consistency policy: each table's page is a snapshot at
// the moment that page was read, and pages of one table are read
// in order, so a row created between two pages appears in a later
// page (or the next pull) and is never lost. The app merges with
// last-write-wins by updated_at and never overwrites a record
// that has a pending outbox entry (see lib/sync/sync_pull.dart);
// transactions are deduplicated by sms_hash.

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { verifyDeviceAuth } from "../_shared/device_auth.ts";

const TABLES = [
  "bank_accounts",
  "transactions",
  "properties",
  "deals",
  "obligations",
  "personal_assets",
  "journal_entries",
  "phase5_trash",
] as const;

/** Rows per table per page. 5000 rows take 10 pages; the client
 *  caps the whole pull at 200 pages. */
const PAGE_SIZE = 500;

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
    return jsonResponse(401, { errors: ["missing Authorization Bearer token"] });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(500, { errors: ["server is not configured"] });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // Device authentication (D-033, v2 protocol): the proof is
  // computed over the exact raw body bytes, so the body is read
  // as text first and the proof is verified BEFORE it is parsed.
  const rawBody = await req.text();
  const deviceCheck = await verifyDeviceAuth(req, supabase, rawBody);
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      errors: [deviceCheck.error ?? "device authentication failed"],
    });
  }

  let body: unknown = {};
  try {
    body = rawBody.length === 0 ? {} : JSON.parse(rawBody);
  } catch {
    return jsonResponse(400, {
      errors: ["request body must be valid JSON"],
    });
  }
  if (!isRecord(body)) {
    return jsonResponse(400, {
      errors: ["request body must be a JSON object"],
    });
  }
  const cursors = isRecord(body.cursors) ? body.cursors : {};

  const snapshot: JsonObject = {};
  for (const table of TABLES) {
    const cursor = isRecord(cursors[table]) ? cursors[table] : null;
    const cursorValue = typeof cursor?.value === "string"
      ? cursor.value
      : null;
    const cursorId = typeof cursor?.id === "string" ? cursor.id : null;
    const { data, error } = await supabase.rpc("sync_pull_page", {
      p_table: table,
      p_cursor_value: cursorValue,
      p_cursor_id: cursorId,
      p_limit: PAGE_SIZE,
    });
    if (error) {
      return jsonResponse(500, {
        errors: [`failed to read ${table}: ${error.message}`],
      });
    }
    snapshot[table] = data ?? { rows: [], has_more: false, next_cursor: null };
  }

  return jsonResponse(200, snapshot);
});
