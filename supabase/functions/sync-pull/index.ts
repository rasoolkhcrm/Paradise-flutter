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
//   phase5_trash, reminders (R-352). (The former 'people' key is gone: the table was
//   dropped, migration 20261211000001 — R-260 removed the People
//   section.)
//
// Two paging rules keep the pull honest and cheap (R-341):
// - NULL order values: a transaction with no occurred_at sorts
//   first (the RPC coalesces it to '-infinity'), so its page
//   cursor carries value null. That cursor is translated back
//   to '-infinity' here before the RPC call — sending the null
//   through made the RPC reject page 2 with a 500, locking the
//   pull forever once more than one page of NULL-occurred_at
//   transactions existed. The companion migration also makes
//   the RPC emit '-infinity' itself; either side alone fixes
//   the lock, both together keep old and new clients working.
// - Finished tables are sent once: the client loops pages and
//   sends cursors ONLY for tables that reported has_more (see
//   fetchAllPages in lib/sync/sync_pull.dart), so on a
//   continuation request (a non-empty cursors object) a table
//   absent from cursors is finished and is answered with an
//   empty last page WITHOUT re-reading it. Before this, the
//   seven finished tables were re-downloaded in full on every
//   page. The first page (no cursors, or an empty object, which
//   is what the client sends first) still returns every table.
//
// Snapshot-consistency policy: each table's page is a snapshot at
// the moment that page was read, and pages of one table are read
// in order, so a row created between two pages appears in a later
// page (or the next pull) and is never lost. The app merges with
// last-write-wins by updated_at and never overwrites a record
// that has a pending outbox entry (see lib/sync/sync_pull.dart);
// transactions are deduplicated by sms_hash.

import {
  deviceAuthClient,
  SYNC_PULL_PATH,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";

const TABLES = [
  "bank_accounts",
  "transactions",
  "properties",
  "deals",
  "obligations",
  "personal_assets",
  "journal_entries",
  "phase5_trash",
  "reminders",
] as const;

/** Rows per table per page. 5000 rows take 10 pages; the client
 *  caps the whole pull at 200 pages. */
const PAGE_SIZE = 500;

/** Request body cap (R-341): a pull request is just the eight
 *  table cursors, a few hundred bytes; 64 KiB is generous. */
const MAX_BODY_BYTES = 64 * 1024;

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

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

/**
 * The sync-pull handler, exported for unit tests with a mocked
 * Supabase client (R-341). [supabase] is the service_role
 * client, or null when the server is not configured.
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

  // Device authentication (D-033, v2 protocol): the proof is
  // computed over the exact raw body bytes, so the body is read
  // as text first and the proof is verified BEFORE it is parsed.
  // The read is size-capped (R-341) before anything hashes it.
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, { errors: ["request body is too large"] });
  }
  const deviceCheck = await verifyDeviceAuth(
    req,
    supabase,
    rawBody,
    SYNC_PULL_PATH,
  );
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

  // A continuation request carries cursors for the unfinished
  // tables only (see the header): a table absent from a
  // non-empty cursors object is finished and must not be
  // re-read or re-sent. An empty/absent cursors object is the
  // first page and returns every table, exactly as before.
  for (const key of Object.keys(cursors)) {
    if (!(TABLES as readonly string[]).includes(key)) {
      return jsonResponse(400, { errors: [`unknown cursor table '${key}'`] });
    }
  }
  const isContinuation = Object.keys(cursors).length > 0;
  const snapshot: JsonObject = {};
  for (const table of TABLES) {
    if (isContinuation && !(table in cursors)) {
      snapshot[table] = { rows: [], has_more: false, next_cursor: null };
      continue;
    }
    const cursor = isRecord(cursors[table]) ? cursors[table] : null;
    let cursorValue = typeof cursor?.value === "string" ? cursor.value : null;
    const cursorId = typeof cursor?.id === "string" ? cursor.id : null;
    // NULL order value (a transaction with no occurred_at): the
    // RPC sorts it as '-infinity' and the page cursor comes
    // back with value null. Translate it back, or the RPC
    // rejects the half-null cursor and page 2 locks the pull
    // (R-341). bank_accounts carries an id-only cursor by
    // design and must keep its null value.
    if (
      cursorValue === null && cursorId !== null && table !== "bank_accounts"
    ) {
      cursorValue = "-infinity";
    }
    // A malformed cursor is the client's error (400), not a
    // server failure: validate the shape before the RPC, so a
    // bad uuid or timestamp never reaches Postgres as a 500.
    if (cursor !== null) {
      const valueOk = cursorValue === null ||
        cursorValue === "-infinity" ||
        !Number.isNaN(Date.parse(cursorValue));
      const idOk = cursorId === null || UUID_RE.test(cursorId);
      const pairOk = table === "bank_accounts"
        ? cursorValue === null
        : (cursorValue === null) === (cursorId === null);
      if (!valueOk || !idOk || !pairOk) {
        return jsonResponse(400, {
          errors: [`malformed cursor for ${table}`],
        });
      }
    }
    const { data, error } = await supabase.rpc("sync_pull_page", {
      p_table: table,
      p_cursor_value: cursorValue,
      p_cursor_id: cursorId,
      p_limit: PAGE_SIZE,
    });
    if (error) {
      logServerError(`sync-pull: failed to read ${table}`, error);
      return jsonResponse(500, {
        errors: [`failed to read ${table}`],
      });
    }
    snapshot[table] = data ?? { rows: [], has_more: false, next_cursor: null };
  }

  // Server reference time (R-357): the client anchors its clock
  // to this, so proof timestamps and conflict stamps use server
  // time even on a skewed device. Rows already carry the
  // server_updated_at stamp through the whole-row RPC.
  snapshot.server_time = new Date().toISOString();
  return jsonResponse(200, snapshot);
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
