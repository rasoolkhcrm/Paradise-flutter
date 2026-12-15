// wipe-data Edge Function (Paradise-Flutter, F-01/F-05).
//
// The owner's "wipe all data" feature: deletes EVERY user-data row
// from every table in the public schema of the Paradise-Flutter
// Supabase project, plus every object in the private Storage bucket
// `property-photos`. This is irreversible. There is no undo, no
// trash, no recovery: once the function returns 200 with
// wipe_state "completed", the server holds no user data at all,
// and the owner's device must be re-registered (the device_auth
// row is deleted too, last) — which now happens by itself: open
// first registration, D-106.
//
// Security rules (same pattern as sync-ingest, D-012 / D-033):
// - The Supabase gateway verifies the anon-key JWT first
//   (verify_jwt: true). The JWT alone is not enough.
// - Device authentication (D-033, v2 protocol): the caller must
//   also prove it knows the device sync key with the
//   X-Sync-Device / X-Sync-Timestamp / X-Sync-Nonce / X-Sync-Proof
//   headers, bound to this endpoint. Without a valid proof the
//   function answers 401 and deletes nothing. See
//   supabase/functions/_shared/device_auth.ts (imported, not
//   inlined — the Management API multipart deploy stores both
//   files, so the relative import resolves; F-13).
// - Wipe confirmation (F-01): the caller must ALSO send the
//   X-Wipe-Confirm header, a second HMAC over
//   `wipe-confirm\n<timestamp>\n<nonce>` with the same timestamp
//   and nonce as the device proof. A sync-pull proof is not a
//   wipe confirmation.
// - The service_role key comes ONLY from the Deno environment
//   (SUPABASE_SERVICE_ROLE_KEY). Supabase injects this variable
//   into Edge Functions automatically; it must NOT be set as a
//   custom project secret — the Management API rejects any secret
//   name starting with `SUPABASE_`. It is never hard-coded, never
//   logged and never returned.
// - RLS is enabled on every table with deliberately NO permissive
//   policies, so the anon key cannot read or write any of these
//   tables directly. The service_role key bypasses RLS.
// - The device_auth row is deleted LAST, inside the same
//   transaction as every other table: deleting it first would
//   destroy the very key the proof is checked against.
//
// Behaviour (F-05: a resumable workflow, not one shot):
// - Accepts POST {} (an empty JSON object) with an
//   `Authorization: Bearer <anon key>` header, or POST
//   { resume: true, operation_id, resume_token } to resume an
//   interrupted wipe. A resume is authenticated by the one-time
//   resume token returned when the wipe started (only its
//   SHA-256 is stored server-side), because the device_auth row
//   is already gone by then and no device proof can verify.
// - The relational deletes run in ONE SQL transaction
//   (wipe_all_tables RPC): either every table is empty or the
//   operation stays in the database phase and can be retried.
//   The operation row (wipe_operations) records the deleted
//   counts, the state (pending, database_done, completed,
//   failed) and — separately — the PHASE (database, storage,
//   done), so a resume after a post-database failure never
//   re-runs the database wipe over newer data (F-24). While
//   the operation is in progress it is also the wipe guard:
//   ingest/photo/registration writes are refused (409 + a
//   database trigger), and the final verify deletes residual
//   rows/objects stamped inside the wipe window.
// - Storage deletes run in batches of 100 (the Storage API limit
//   per call); the remaining paths are stored after every batch,
//   so a resume continues from the last completed batch instead
//   of starting over. Listing paginates past 1000 objects per
//   folder (P-05), and after the last batch the bucket is listed
//   once more: the wipe reports "completed" only when the bucket
//   is really empty, and fails (resumable) when objects remain.
// - Returns 200 { deleted, operation_id, resume_token,
//   wipe_state: "completed" } on success, or 500 with the same
//   fields (wipe_state "failed", deleted counts so far, and the
//   operation_id + resume_token needed to resume) when a step
//   fails. An empty table or an empty bucket counts as 0 deleted:
//   that is success, not an error.
// - A missing/invalid JWT, device proof or wipe confirmation
//   returns 401 { errors: [...] } and deletes nothing. A resume
//   with a wrong/expired operation id or token returns 401,
//   a rate-limited resume 429, a concurrent resume 409. The
//   resume token is single-use (rotated on claim), expires in
//   7 days and is compared in constant time. A malformed body
//   returns 400. Bookkeeping (nonces, proof failures, finished
//   operations) is pruned on every request and wiped with the
//   data, so nothing is retained indefinitely (F-24).
// - If the connection drops during a wipe before the response
//   arrives, the client has no operation id or token: the owner's
//   device re-registers itself (open first registration, D-106)
//   and wipes again — the second wipe finds empty tables and deletes
//   whatever storage is left.

import {
  deviceAuthClient,
  sha256Hex,
  verifyDeviceAuth,
  verifyWipeConfirm,
  WIPE_DATA_PATH,
} from "../_shared/device_auth.ts";
import {
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";

const BUCKET = "property-photos";

/** Resume-token lifetime (F-24): long enough for the owner to
 *  come back and resume, short enough that a leaked token and
 *  the operation row (device id, counts, error detail) expire.
 *  After expiry the owner re-registers and wipes fresh. */
const RESUME_TOKEN_TTL_MS = 7 * 24 * 60 * 60 * 1000;
/** Completed tombstone lifetime: just long enough for an
 *  idempotent completed-resume retry, then pruned. */
const COMPLETED_TOMBSTONE_TTL_MS = 60 * 60 * 1000;
/** Resume failures allowed per window before a lock (F-24). */
const RESUME_MAX_FAILURES = 5;
const RESUME_FAILURE_WINDOW_MS = 60 * 60 * 1000;
const RESUME_LOCK_MS = 5 * 60 * 1000;

function isoAfter(ms: number): string {
  return new Date(Date.now() + ms).toISOString();
}

/** Constant-time equality for token hashes (F-24): the compare
 *  must not leak how much of a guessed hash matched. */
function constantTimeEqual(a: string, b: string): boolean {
  const len = Math.max(a.length, b.length);
  let diff = a.length ^ b.length;
  for (let i = 0; i < len; i++) {
    diff |= (a.charCodeAt(i % Math.max(a.length, 1)) || 0) ^
      (b.charCodeAt(i % Math.max(b.length, 1)) || 0);
  }
  return diff === 0;
}

/** The phase a (possibly legacy) operation still owes. Legacy
 *  rows have no phase column value: database_done/completed, or
 *  a failed row that recorded counts, finished the database
 *  phase — resume must never re-run it (F-24). */
function operationPhase(
  // deno-lint-ignore no-explicit-any
  operation: any,
): "database" | "storage" | "done" {
  const phase = operation.phase as string | null | undefined;
  if (phase === "database" || phase === "storage" || phase === "done") {
    return phase;
  }
  if (operation.state === "completed") return "done";
  if (operation.state === "database_done") return "storage";
  const deleted = operation.deleted;
  if (
    operation.state === "failed" && deleted !== null &&
    typeof deleted === "object" && Object.keys(deleted).length > 0
  ) {
    return "storage";
  }
  return "database";
}

/** Request body cap (R-341): a wipe request is {} or a resume
 *  { operation_id, resume_token }; 16 KiB is generous. */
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

/// A fresh 256-bit resume token (64 hex chars). Only its SHA-256
/// is stored in wipe_operations; the token itself is returned to
/// the caller once, like a password.
function newResumeToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Lists every object path in the bucket, recursing into folders
/// (photos live under `property-photos/<property uuid>/<file>`).
/// Paginates with offset (P-05): a folder with more than 1000
/// objects lists them all, page by page, instead of silently
/// dropping everything past the first page. Returns the paths,
/// or an error message when listing fails.
interface BucketObject {
  path: string;
  createdAt: string | null;
}

async function listBucketObjects(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<{ objects: BucketObject[]; error: string | null }> {
  const objects: BucketObject[] = [];
  const folders: string[] = [""];
  while (folders.length > 0) {
    const folder = folders.pop() as string;
    for (let offset = 0;; offset += 1000) {
      const { data, error } = await supabase.storage
        .from(BUCKET)
        .list(folder, {
          limit: 1000,
          offset,
          sortBy: { column: "name", order: "asc" },
        });
      if (error) {
        return {
          objects: [],
          error: `failed to list ${BUCKET}/${folder}: ${error.message}`,
        };
      }
      for (const item of data ?? []) {
        const path = folder === "" ? item.name : `${folder}/${item.name}`;
        // A listed item with no id is a folder; a file has an id.
        if (item.id === null) {
          folders.push(path);
        } else {
          objects.push({
            path,
            createdAt: typeof item.created_at === "string"
              ? item.created_at
              : null,
          });
        }
      }
      // A short page is the last page of this folder.
      if ((data?.length ?? 0) < 1000) break;
    }
  }
  return { objects, error: null };
}

/**
 * The wipe-data handler, exported for unit tests with a mocked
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

  // Bookkeeping pruning (F-24): expired nonces, proof-failure
  // rows and finished wipe operations never accumulate.
  // Best-effort and tolerant of a pre-migration server.
  try {
    await supabase.rpc("wipe_prune_bookkeeping");
  } catch {
    // Pruning must never block a wipe.
  }

  // The body is read as text first: the device proof is computed
  // over the exact raw body bytes. The read is size-capped
  // (R-341) before anything hashes or parses it.
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, { errors: ["request body is too large"] });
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

  const isResume = body.resume === true;
  const operationId = typeof body.operation_id === "string"
    ? body.operation_id
    : null;
  const resumeToken = typeof body.resume_token === "string"
    ? body.resume_token
    : null;

  // deno-lint-ignore no-explicit-any
  let operation: any = null;
  let deviceId: string;
  let resumeTokenPlain: string;

  if (isResume) {
    // Resume: the device_auth row is already gone, so the
    // one-time resume token is the authentication. The token
    // itself is never stored; only its SHA-256 is compared
    // (constant-time, F-24), it expires, it is rotated on every
    // claim (single-use), wrong tokens are rate-limited, and
    // the claim is a compare-and-swap so concurrent resumes
    // cannot both run.
    if (operationId === null || resumeToken === null) {
      return jsonResponse(401, {
        errors: ["resume needs operation_id and resume_token"],
      });
    }
    const { data, error } = await supabase
      .from("wipe_operations")
      .select("*")
      .eq("id", operationId)
      .maybeSingle();
    if (error || data === null) {
      return jsonResponse(401, { errors: ["unknown wipe operation"] });
    }
    // Expiry (F-24): an expired token resumes nothing. The
    // owner re-registers and wipes fresh; the row is pruned.
    const expiresAt = typeof data.resume_expires_at === "string"
      ? Date.parse(data.resume_expires_at)
      : NaN;
    if (!Number.isNaN(expiresAt) && expiresAt <= Date.now()) {
      return jsonResponse(401, { errors: ["resume token expired"] });
    }
    // Rate limit (F-24): too many wrong tokens locks resume
    // for this operation briefly.
    const lockedUntil = typeof data.resume_locked_until === "string"
      ? Date.parse(data.resume_locked_until)
      : NaN;
    if (!Number.isNaN(lockedUntil) && lockedUntil > Date.now()) {
      return jsonResponse(429, {
        errors: ["too many failed resume attempts; retry later"],
      });
    }
    // The resume token is verified BEFORE the completed branch
    // (audit L8): knowing an operation_id alone must never
    // reveal the deleted-row counts, completed or not.
    const tokenHash = await sha256Hex(resumeToken);
    const storedHash = typeof data.resume_token_hash === "string"
      ? data.resume_token_hash
      : "";
    if (!constantTimeEqual(storedHash, tokenHash)) {
      // Record the failure in its rolling window; the fifth
      // locks resume for RESUME_LOCK_MS.
      const windowStart = typeof data.resume_window_start === "string"
        ? Date.parse(data.resume_window_start)
        : NaN;
      const inWindow = !Number.isNaN(windowStart) &&
        Date.now() - windowStart < RESUME_FAILURE_WINDOW_MS;
      const failures = (inWindow ? (data.resume_failures ?? 0) : 0) + 1;
      await supabase.from("wipe_operations").update({
        resume_failures: failures,
        resume_window_start: inWindow
          ? data.resume_window_start
          : new Date().toISOString(),
        resume_locked_until: failures >= RESUME_MAX_FAILURES
          ? isoAfter(RESUME_LOCK_MS)
          : null,
        updated_at: new Date().toISOString(),
      }).eq("id", data.id);
      return jsonResponse(401, { errors: ["invalid resume token"] });
    }
    if (data.state === "completed") {
      // Idempotent completed resume inside the tombstone
      // window; the row (counts only, device id scrubbed) is
      // pruned when the window ends.
      return jsonResponse(200, {
        deleted: data.deleted ?? {},
        operation_id: data.id,
        wipe_state: "completed",
        errors: [],
      });
    }
    // Claim + rotate (single-use, CAS): only the resume whose
    // update still matches the presented token hash and state
    // proceeds; a concurrent resume with the same token loses
    // and gets 409. The rotated token is what a later partial
    // response returns — the presented one is dead from here.
    resumeTokenPlain = newResumeToken();
    const { data: claimed, error: claimError } = await supabase
      .from("wipe_operations")
      .update({
        resume_token_hash: await sha256Hex(resumeTokenPlain),
        resume_failures: 0,
        resume_window_start: null,
        resume_locked_until: null,
        resume_expires_at: isoAfter(RESUME_TOKEN_TTL_MS),
        updated_at: new Date().toISOString(),
      })
      .eq("id", data.id)
      .eq("resume_token_hash", storedHash)
      .eq("state", data.state)
      .select("id");
    if (claimError || !Array.isArray(claimed) || claimed.length === 0) {
      return jsonResponse(409, {
        errors: ["wipe resume already in progress"],
      });
    }
    operation = { ...data, phase: operationPhase(data) };
    deviceId = data.device_id as string;
  } else {
    // Fresh wipe: the device proof AND the wipe confirmation
    // must both verify, before anything is deleted.
    const deviceCheck = await verifyDeviceAuth(
      req,
      supabase,
      rawBody,
      WIPE_DATA_PATH,
    );
    if (!deviceCheck.ok) {
      return jsonResponse(401, {
        errors: [deviceCheck.error ?? "device authentication failed"],
      });
    }
    deviceId = deviceCheck.deviceId as string;
    const confirmError = await verifyWipeConfirm(
      supabase,
      deviceId,
      req.headers.get("X-Sync-Timestamp"),
      req.headers.get("X-Sync-Nonce"),
      req.headers.get("X-Wipe-Confirm"),
    );
    if (confirmError !== null) {
      return jsonResponse(401, { errors: [confirmError] });
    }
    resumeTokenPlain = newResumeToken();
    const { data, error } = await supabase
      .from("wipe_operations")
      .insert({
        device_id: deviceId,
        state: "pending",
        phase: "database",
        resume_token_hash: await sha256Hex(resumeTokenPlain),
        resume_expires_at: isoAfter(RESUME_TOKEN_TTL_MS),
      })
      .select("id")
      .single();
    if (error || data === null) {
      return jsonResponse(500, {
        errors: ["failed to start the wipe operation"],
      });
    }
    operation = {
      ...data,
      state: "pending",
      phase: "database",
      deleted: {},
    };
  }

  const opId = operation.id as string;
  // A failed step: the detail (raw database/storage error text)
  // goes to the server log and the wipe_operations row only;
  // the client gets a generic message (R-341), plus the
  // operation id and resume token it needs to resume. A
  // [publicMessage] is used only for facts that are safe and
  // useful to show, never for raw error text.
  // deno-lint-ignore no-explicit-any
  const fail = async (detail: string, deleted: any, publicMessage?: string) => {
    logServerError("wipe-data", detail);
    // F-24: the PHASE survives the failure (only the state
    // flips), so resume continues where this attempt stopped
    // instead of re-running the database wipe. last_failed_at
    // is the residual-verify cutoff: data created after this
    // moment is legitimate post-failure data, not residue.
    await supabase.from("wipe_operations").update({
      state: "failed",
      phase: operationPhase(operation),
      error: detail,
      deleted,
      last_failed_at: new Date().toISOString(),
      updated_at: new Date().toISOString(),
    }).eq("id", opId);
    return jsonResponse(500, {
      deleted,
      operation_id: opId,
      resume_token: resumeTokenPlain,
      wipe_state: "failed",
      errors: [
        publicMessage ??
          "the wipe did not complete; resume it with the operation id and token",
      ],
    });
  };

  // Step 1 (phase "database"): the relational deletes, in ONE
  // transaction (wipe_all_tables RPC), device_auth last. Runs
  // ONLY when the operation still owes the database phase: a
  // resume after any later failure must not delete data created
  // or re-registered since (F-24), and the original counts are
  // preserved. The operation row inserted before this step is
  // also the wipe guard: concurrent writes are refused (409 /
  // trigger) from here until completion or failure.
  // deno-lint-ignore no-explicit-any
  let deleted: any = operation.deleted ?? {};
  if (operationPhase(operation) === "database") {
    const { data, error } = await supabase.rpc("wipe_all_tables");
    if (error) {
      return await fail(
        `failed to delete tables: ${error.message}`,
        deleted,
      );
    }
    deleted = data ?? {};
    const { error: updateError } = await supabase
      .from("wipe_operations")
      .update({
        state: "database_done",
        phase: "storage",
        deleted,
        db_done_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      })
      .eq("id", opId);
    if (updateError) {
      // The tables ARE deleted; record the phase locally so
      // fail() persists it and resume never re-runs this step.
      operation = { ...operation, phase: "storage", deleted };
      return await fail(
        `failed to record the wipe progress: ${updateError.message}`,
        deleted,
      );
    }
    operation = {
      ...operation,
      state: "database_done",
      phase: "storage",
      deleted,
    };
  }

  // Step 2 (phase "storage"): the Storage bucket, in batches
  // of 100, resuming from the stored remaining paths when this
  // is a resume. Only paths listed before/at the storage phase
  // are deleted here; objects created after a failure (a
  // legitimate new photo) are judged by the final verify's
  // cutoff, never by this list.
  let remaining: string[] = Array.isArray(operation.storage_remaining)
    ? (operation.storage_remaining as string[])
    : [];
  let storageDeleted = (operation.storage_deleted as number) ?? 0;
  if (!operation.storage_done && remaining.length === 0) {
    // First storage pass (or a resume whose remaining list was
    // never stored): list the bucket now, keeping only objects
    // that are not legitimate post-failure creations.
    const listed = await listBucketObjects(supabase);
    if (listed.error !== null) {
      return await fail(listed.error, deleted);
    }
    const cutoff = residualCutoff(operation);
    remaining = listed.objects
      .filter((object) => isResidual(object.createdAt, cutoff))
      .map((object) => object.path);
    const { error: updateError } = await supabase
      .from("wipe_operations")
      .update({
        state: "database_done",
        phase: "storage",
        storage_total: remaining.length,
        storage_remaining: remaining,
        updated_at: new Date().toISOString(),
      })
      .eq("id", opId);
    if (updateError) {
      return await fail(
        `failed to record the wipe progress: ${updateError.message}`,
        deleted,
      );
    }
  }
  while (remaining.length > 0) {
    const batch = remaining.slice(0, 100);
    const { data, error } = await supabase.storage
      .from(BUCKET)
      .remove(batch);
    if (error) {
      return await fail(
        `failed to delete objects from ${BUCKET}: ${error.message}`,
        deleted,
      );
    }
    storageDeleted += data?.length ?? 0;
    remaining = remaining.slice(batch.length);
    const { error: updateError } = await supabase
      .from("wipe_operations")
      .update({
        storage_deleted: storageDeleted,
        storage_remaining: remaining,
        updated_at: new Date().toISOString(),
      })
      .eq("id", opId);
    if (updateError) {
      return await fail(
        `failed to record the wipe progress: ${updateError.message}`,
        deleted,
      );
    }
  }

  // Final verification (P-05 + F-24): tables AND storage.
  // Residual rows/objects stamped at or before the cutoff
  // (writes that landed during the wipe window despite the
  // guard) are deleted and added to the counts; anything
  // stamped after the cutoff is legitimate data created after
  // a failed wipe released the guard and is preserved. The
  // wipe reports "completed" only when no residual remains.
  const cutoff = residualCutoff(operation);
  const residual = await supabase.rpc("wipe_delete_residuals", {
    p_cutoff: cutoff,
  });
  if (residual.error) {
    return await fail(
      `failed to verify tables after wipe: ${residual.error.message}`,
      deleted,
    );
  }
  if (isRecord(residual.data)) {
    for (const [table, count] of Object.entries(residual.data)) {
      if (typeof count === "number" && count > 0) {
        deleted = {
          ...(deleted as JsonObject),
          [table]: ((deleted as JsonObject)[table] as number ?? 0) + count,
        };
      }
    }
  }
  const verify = await listBucketObjects(supabase);
  if (verify.error !== null) {
    return await fail(verify.error, deleted);
  }
  const residualObjects = verify.objects.filter((object) =>
    isResidual(object.createdAt, cutoff)
  );
  if (residualObjects.length > 0) {
    const paths = residualObjects.map((object) => object.path);
    const { error: updateError } = await supabase
      .from("wipe_operations")
      .update({
        storage_remaining: paths,
        storage_done: false,
        updated_at: new Date().toISOString(),
      })
      .eq("id", opId);
    if (updateError) {
      return await fail(
        `failed to record the wipe progress: ${updateError.message}`,
        deleted,
      );
    }
    const remainingMessage =
      `storage still holds ${paths.length} object(s) after delete; wipe not completed`;
    return await fail(remainingMessage, deleted, remainingMessage);
  }

  deleted = {
    ...(deleted as JsonObject),
    property_photos: storageDeleted,
  };
  // Completion scrubs the operation row (F-24): device id and
  // raw error detail go now; only the counts remain, in a
  // tombstone that expires within the hour and is then pruned,
  // so "the server holds no user data" is honest.
  const { error: doneError } = await supabase
    .from("wipe_operations")
    .update({
      state: "completed",
      phase: "done",
      device_id: "",
      error: null,
      deleted,
      storage_done: true,
      storage_remaining: [],
      resume_expires_at: isoAfter(COMPLETED_TOMBSTONE_TTL_MS),
      updated_at: new Date().toISOString(),
    })
    .eq("id", opId);
  if (doneError) {
    return await fail(
      `failed to record the wipe completion: ${doneError.message}`,
      deleted,
    );
  }
  return jsonResponse(200, {
    deleted,
    operation_id: opId,
    resume_token: resumeTokenPlain,
    wipe_state: "completed",
    errors: [],
  });
}

/**
 * The residual-verify cutoff (F-24): rows/objects stamped at
 * or before it are wipe residue; after it, legitimate. With no
 * recorded failure the guard was up for the whole wipe, so
 * everything present is residue (cutoff = now). After a
 * failure, the guard was down from last_failed_at, so data
 * created after that moment is the owner's new data.
 */
function residualCutoff(
  // deno-lint-ignore no-explicit-any
  operation: any,
): string {
  const failedAt = operation.last_failed_at;
  return typeof failedAt === "string" && failedAt.length > 0
    ? failedAt
    : new Date().toISOString();
}

/** True when a storage object is wipe residue under [cutoff].
 *  An object with no readable creation time counts as residue
 *  only on a first pass (cutoff = now, guard always up); on a
 *  resume it may be a legitimate new photo, so it is kept. */
function isResidual(createdAt: string | null, cutoff: string): boolean {
  if (createdAt === null) {
    return Date.parse(cutoff) >= Date.now() - 60_000;
  }
  return Date.parse(createdAt) <= Date.parse(cutoff);
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
