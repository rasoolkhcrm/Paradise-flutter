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
//   operation stays "pending" and can be retried. The operation
//   row (wipe_operations) records the deleted counts and the
//   state: pending, database_done, completed, failed.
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
//   with a wrong operation id or token returns 401. A malformed
//   body returns 400.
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
async function listBucketObjects(
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<{ paths: string[]; error: string | null }> {
  const paths: string[] = [];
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
          paths: [],
          error: `failed to list ${BUCKET}/${folder}: ${error.message}`,
        };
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
      // A short page is the last page of this folder.
      if ((data?.length ?? 0) < 1000) break;
    }
  }
  return { paths, error: null };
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
    // itself is never stored; only its SHA-256 is compared.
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
    // The resume token is verified BEFORE the completed branch
    // (audit L8): knowing an operation_id alone must never
    // reveal the deleted-row counts, completed or not.
    const tokenHash = await sha256Hex(resumeToken);
    if (data.resume_token_hash !== tokenHash) {
      return jsonResponse(401, { errors: ["invalid resume token"] });
    }
    if (data.state === "completed") {
      return jsonResponse(200, {
        deleted: data.deleted ?? {},
        operation_id: data.id,
        wipe_state: "completed",
        errors: [],
      });
    }
    operation = data;
    deviceId = data.device_id as string;
    resumeTokenPlain = resumeToken;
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
        resume_token_hash: await sha256Hex(resumeTokenPlain),
      })
      .select("id")
      .single();
    if (error || data === null) {
      return jsonResponse(500, {
        errors: ["failed to start the wipe operation"],
      });
    }
    operation = { ...data, state: "pending", deleted: {} };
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
    await supabase.from("wipe_operations").update({
      state: "failed",
      error: detail,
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

  // Step 1: the relational deletes, in ONE transaction
  // (wipe_all_tables RPC), device_auth last. Skipped only when a
  // resumed operation already finished this step (state
  // database_done): a failure during step 1 leaves the state at
  // pending/failed, and the transaction rolled back, so the step
  // must run again on resume.
  // deno-lint-ignore no-explicit-any
  let deleted: any = operation.deleted ?? {};
  if (
    operation.state !== "database_done" &&
    operation.state !== "completed"
  ) {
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
        deleted,
        updated_at: new Date().toISOString(),
      })
      .eq("id", opId);
    if (updateError) {
      return await fail(
        `failed to record the wipe progress: ${updateError.message}`,
        deleted,
      );
    }
    operation = { ...operation, state: "database_done", deleted };
  }

  // Step 2: the Storage bucket, in batches of 100, resuming
  // from the stored remaining paths when this is a resume.
  let remaining: string[] = Array.isArray(operation.storage_remaining)
    ? (operation.storage_remaining as string[])
    : [];
  let storageDeleted = (operation.storage_deleted as number) ?? 0;
  if (
    !operation.storage_done && remaining.length === 0 &&
    operation.state === "database_done"
  ) {
    // First storage pass (or a resume whose remaining list was
    // never stored): list the bucket now.
    const listed = await listBucketObjects(supabase);
    if (listed.error !== null) {
      return await fail(listed.error, deleted);
    }
    remaining = listed.paths;
    const { error: updateError } = await supabase
      .from("wipe_operations")
      .update({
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

  // Final verification (P-05): list the bucket once more and
  // only report "completed" when it is really empty. If objects
  // remain (a delete silently skipped one, or a file appeared
  // mid-wipe), the wipe FAILS instead of claiming success: the
  // remaining paths are stored, so a resume retries exactly
  // those files instead of starting over.
  const verify = await listBucketObjects(supabase);
  if (verify.error !== null) {
    return await fail(verify.error, deleted);
  }
  if (verify.paths.length > 0) {
    const { error: updateError } = await supabase
      .from("wipe_operations")
      .update({
        storage_remaining: verify.paths,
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
      `storage still holds ${verify.paths.length} object(s) after delete; wipe not completed`;
    return await fail(remainingMessage, deleted, remainingMessage);
  }

  deleted = {
    ...(deleted as JsonObject),
    property_photos: storageDeleted,
  };
  const { error: doneError } = await supabase
    .from("wipe_operations")
    .update({
      state: "completed",
      deleted,
      storage_done: true,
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

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
