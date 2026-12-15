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
// Snapshot-consistency policy (audit F-26): one response reads
// every requested table's page inside ONE transaction through
// the sync_pull_pages RPC (migration 20261215000002), under
// SHARE table locks taken in the ingest write order, so a
// concurrent ingest lands wholly before or wholly after the
// page set — no cross-table tearing within a response. Pages
// of a multi-page pull are still separate snapshots: a row
// changed between pages repeats (the client deduplicates by
// id) or arrives on the next pull, never lost. Ordering is by
// the server stamp (server_updated_at, id), not the mutable
// client updated_at, so a row updated mid-pull moves to the
// end instead of moving backwards past the cursor and being
// missed. bank_accounts keeps its immutable id-only cursor.
// Before that migration lands, sync_pull_pages is missing and
// the function falls back to per-table sync_pull_page calls,
// saying so with fallback_used: true; the fallback triggers
// only on the exact missing-function shape (F-23).
//
// Malformed cursors are a 400, never silently coerced (F-26):
// cursors must be an object of known tables, each cursor an
// object with only value/id, value a strict ISO timestamp or
// '-infinity' or null, id a uuid or null, paired as the table
// requires. Response size is bounded: a table page whose
// serialized rows exceed the byte budget is trimmed (has_more
// set, next_cursor minted from the last kept row), so 500
// arbitrarily large rows cannot produce an unbounded response.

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

/** Request body cap (R-341): a pull request is just the nine
 *  table cursors, a few hundred bytes; 64 KiB is generous. */
const MAX_BODY_BYTES = 64 * 1024;

/** Response size bound (F-26): one table's page is trimmed to
 *  roughly this many serialized bytes (a single oversize row
 *  still ships whole — a row cannot be split), and the whole
 *  response to roughly MAX_RESPONSE_BYTES, by trimming later
 *  tables the same way. Trimmed tables report has_more with a
 *  next_cursor, so the client simply asks for the next page. */
const MAX_TABLE_PAGE_BYTES = 1024 * 1024;
const MAX_RESPONSE_BYTES = 4 * 1024 * 1024;

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ISO_TIMESTAMP_RE =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?(Z|[+-]\d{2}:?\d{2})$/;

/** The order-value column a trimmed page mints its cursor
 *  from, mirroring sync_pull_page: the server stamp, with the
 *  legacy clock as fallback for unstamped rows. */
const LEGACY_ORDER_COLUMNS: Record<string, string> = {
  transactions: "created_at",
  journal_entries: "created_at",
  phase5_trash: "deleted_at",
};

/**
 * True ONLY when sync_pull_pages itself is missing, in the
 * exact PostgREST/Postgres missing-function shapes (F-23,
 * mirroring sync-ingest's isMissingRpcError). A bare 42883
 * raised inside the RPC for another function is a real
 * failure, not a reason to downgrade to per-table reads.
 */
export function isMissingPullPagesError(error: unknown): boolean {
  if (!isRecord(error)) return false;
  const message = typeof error.message === "string" ? error.message : "";
  if (error.code === "PGRST202") {
    return message.includes("sync_pull_pages") &&
      message.includes("schema cache");
  }
  if (error.code === "42883") {
    return /function (public\.)?sync_pull_pages\(jsonb, integer\) does not exist/
      .test(message);
  }
  return false;
}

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
 * Validates one table cursor strictly (F-26): an object with
 * only value/id keys, value a strict ISO timestamp /
 * '-infinity' / null, id a uuid / null, paired as the table
 * requires. Returns the normalized cursor, or null when the
 * shape is malformed (the caller answers 400 — a malformed
 * cursor is never silently coerced to a first page).
 */
function parseCursor(
  table: string,
  raw: unknown,
): { value: string | null; id: string | null } | null {
  if (raw === null) return { value: null, id: null };
  if (!isRecord(raw)) return null;
  for (const key of Object.keys(raw)) {
    if (key !== "value" && key !== "id") return null;
  }
  const value = raw.value === undefined ? null : raw.value;
  const id = raw.id === undefined ? null : raw.id;
  if (
    value !== null &&
    !(typeof value === "string" &&
      (value === "-infinity" ||
        (ISO_TIMESTAMP_RE.test(value) &&
          !Number.isNaN(Date.parse(value)))))
  ) return null;
  if (id !== null && !(typeof id === "string" && UUID_RE.test(id))) {
    return null;
  }
  const cursorValue = value as string | null;
  const cursorId = (id as string | null)?.toLowerCase() ?? null;
  if (table === "bank_accounts") {
    // Id-only cursor by design; a value here is malformed.
    if (cursorValue !== null) return null;
    return { value: null, id: cursorId };
  }
  // A null value with an id is a cursor minted from a NULL
  // order value by an older RPC: it means '-infinity', the
  // value those rows sort by (R-341). A value without an id
  // (or the reverse pair broken the other way) is malformed.
  if (cursorValue !== null && cursorId === null) return null;
  return {
    value: cursorValue ?? (cursorId !== null ? "-infinity" : null),
    id: cursorId,
  };
}

/**
 * Trims one table page to the byte budget (F-26): rows are
 * dropped from the end, has_more is set, and next_cursor is
 * minted from the last kept row exactly as sync_pull_page
 * mints it, so the client continues seamlessly. A single row
 * larger than the budget ships whole (a row cannot split).
 * Returns the page and its serialized size.
 */
function trimPage(
  table: string,
  page: JsonObject,
  budgetBytes: number,
): { page: JsonObject; bytes: number } {
  const rows = Array.isArray(page.rows) ? page.rows as JsonObject[] : [];
  let bytes = JSON.stringify(rows).length;
  if (bytes <= budgetBytes || rows.length <= 1) {
    return { page: { ...page, rows }, bytes };
  }
  let keep = rows.length;
  while (keep > 1 && bytes > budgetBytes) {
    keep = Math.max(1, Math.floor(keep / 2));
    bytes = JSON.stringify(rows.slice(0, keep)).length;
  }
  // Grow back one row at a time while it still fits, so a
  // page is not halved further than the budget requires.
  while (
    keep < rows.length &&
    JSON.stringify(rows.slice(0, keep + 1)).length <= budgetBytes
  ) {
    keep += 1;
    bytes = JSON.stringify(rows.slice(0, keep)).length;
  }
  const kept = rows.slice(0, keep);
  const last = kept[kept.length - 1];
  const legacy = LEGACY_ORDER_COLUMNS[table] ?? "updated_at";
  const nextCursor = table === "bank_accounts"
    ? { value: null, id: last.id as string }
    : {
      value: (last.server_updated_at as string | undefined) ??
        (last[legacy] as string | undefined) ?? "-infinity",
      id: last.id as string,
    };
  return {
    page: { rows: kept, has_more: true, next_cursor: nextCursor },
    bytes,
  };
}

/**
 * The sync-pull handler, exported for unit tests with a mocked
 * Supabase client (R-341). [supabase] is the service_role
 * client, or null when the server is not configured.
 * Top-level guard (F-25): any unexpected throw becomes a
 * generic 500, never an uncaught crash.
 */
export async function handleRequest(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response> {
  try {
    return await handleRequestInner(req, supabase);
  } catch (error) {
    logServerError("sync-pull: unhandled error", error);
    return jsonResponse(500, { errors: ["internal error"] });
  }
}

async function handleRequestInner(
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
  // Strict cursor validation (F-26): a non-object cursors, an
  // unknown table, or a malformed cursor shape is a 400, never
  // silently coerced to a first page.
  if (body.cursors !== undefined && !isRecord(body.cursors)) {
    return jsonResponse(400, { errors: ["cursors must be an object"] });
  }
  const rawCursors = isRecord(body.cursors) ? body.cursors : {};
  for (const key of Object.keys(rawCursors)) {
    if (!(TABLES as readonly string[]).includes(key)) {
      return jsonResponse(400, { errors: [`unknown cursor table '${key}'`] });
    }
  }
  // A continuation request carries cursors for the unfinished
  // tables only: a table absent from a non-empty cursors
  // object is finished and must not be re-read or re-sent. An
  // empty/absent cursors object is the first page and returns
  // every table, exactly as before.
  const isContinuation = Object.keys(rawCursors).length > 0;
  const requested: Record<
    string,
    { value: string | null; id: string | null }
  > = {};
  for (const table of TABLES) {
    if (isContinuation && !(table in rawCursors)) continue;
    const cursor = parseCursor(table, rawCursors[table] ?? null);
    if (cursor === null) {
      return jsonResponse(400, {
        errors: [`malformed cursor for ${table}`],
      });
    }
    requested[table] = cursor;
  }

  // One cross-table snapshot (F-26): sync_pull_pages reads
  // every requested page in one transaction. Only the exact
  // missing-function shape falls back to per-table reads
  // (migration not applied yet), and the response says so.
  let pages: Record<string, JsonObject> = {};
  let fallbackUsed = false;
  const snapshotResult = await supabase.rpc("sync_pull_pages", {
    p_cursors: requested,
    p_limit: PAGE_SIZE,
  });
  if (!snapshotResult.error) {
    pages = isRecord(snapshotResult.data) ? snapshotResult.data : {};
  } else if (isMissingPullPagesError(snapshotResult.error)) {
    fallbackUsed = true;
    logServerError(
      "sync-pull: sync_pull_pages missing, per-table fallback",
      snapshotResult.error,
    );
    for (const table of Object.keys(requested)) {
      const cursor = requested[table];
      const { data, error } = await supabase.rpc("sync_pull_page", {
        p_table: table,
        p_cursor_value: cursor.value,
        p_cursor_id: cursor.id,
        p_limit: PAGE_SIZE,
      });
      if (error) {
        logServerError(`sync-pull: failed to read ${table}`, error);
        return jsonResponse(500, {
          errors: [`failed to read ${table}`],
        });
      }
      pages[table] = isRecord(data)
        ? data
        : { rows: [], has_more: false, next_cursor: null };
    }
  } else {
    logServerError("sync-pull: snapshot read failed", snapshotResult.error);
    return jsonResponse(500, { errors: ["failed to read snapshot"] });
  }

  // Bound the response size (F-26): trim each table page to
  // its budget, then trim later tables further if the whole
  // response still exceeds the total budget.
  const snapshot: JsonObject = {};
  let totalBytes = 0;
  for (const table of TABLES) {
    if (!(table in requested)) {
      snapshot[table] = { rows: [], has_more: false, next_cursor: null };
      continue;
    }
    const page = isRecord(pages[table])
      ? pages[table]
      : { rows: [], has_more: false, next_cursor: null };
    const remaining = MAX_RESPONSE_BYTES - totalBytes;
    const budget = Math.max(
      0,
      Math.min(MAX_TABLE_PAGE_BYTES, remaining),
    );
    const trimmed = trimPage(table, page, budget);
    snapshot[table] = trimmed.page;
    totalBytes += trimmed.bytes;
  }
  if (fallbackUsed) snapshot.fallback_used = true;

  // Server reference time (R-357): the client anchors its clock
  // to this, so proof timestamps and conflict stamps use server
  // time even on a skewed device. Rows already carry the
  // server_updated_at stamp through the whole-row RPC.
  snapshot.server_time = new Date().toISOString();
  return jsonResponse(200, snapshot);
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
