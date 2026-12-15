// Wipe guard (audit F-24): while a wipe operation is in
// progress, write endpoints (sync-ingest, photo-upload,
// pin-register) refuse with 409 instead of landing rows/objects
// after wipe_all_tables that would survive a "completed" wipe.
// The database trigger from migration 20261215000005 is the
// transactional second layer for a write that authenticated
// before the wipe started; this check is the clean, retryable
// answer for everything else.
//
// A guard whose operation row has not been touched for 30
// minutes is stale (the wipe function crashed mid-flight) and
// stops blocking; the wipe's final residual verify still
// catches writes from that window. Before the migration is
// applied the wipe_operations table/columns may be missing:
// that reads as "no wipe in progress" so deploying a function
// first degrades to the old behaviour instead of breaking sync
// (deploy order is still migration first — see the migration
// header).

/** How long an untouched in-progress wipe blocks writes. */
export const WIPE_GUARD_STALE_MS = 30 * 60 * 1000;

/**
 * True when a wipe is in progress right now. Never throws: a
 * missing table (pre-migration) means no guard; any other read
 * failure fails CLOSED for writes, because landing data during
 * an unverifiable wipe window is the resurrection this guard
 * exists to prevent — the client retries and succeeds once the
 * read works again.
 */
export async function isWipeInProgress(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  nowMs: number = Date.now(),
): Promise<boolean> {
  try {
    const { data, error } = await supabase
      .from("wipe_operations")
      .select("id, state, updated_at")
      .in("state", ["pending", "database_done"]);
    if (error) {
      // 42P01 undefined_table / PGRST205 table not in schema
      // cache: pre-migration server, no guard yet.
      if (error.code === "42P01" || error.code === "PGRST205") {
        return false;
      }
      return true;
    }
    for (const row of data ?? []) {
      const updated = typeof row.updated_at === "string"
        ? Date.parse(row.updated_at)
        : NaN;
      // A row with no readable timestamp is treated as fresh:
      // blocking briefly beats resurrecting wiped data.
      if (Number.isNaN(updated) || nowMs - updated < WIPE_GUARD_STALE_MS) {
        return true;
      }
    }
    return false;
  } catch {
    return true;
  }
}

/** The shared 409 body for a write refused by the guard. */
export function wipeInProgressBody(): { errors: string[] } {
  return {
    errors: ["a data wipe is in progress; retry after it completes"],
  };
}
