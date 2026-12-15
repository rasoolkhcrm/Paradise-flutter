// Unit tests for wipe-data (R-341): proof + wipe-confirm
// gating, the full wipe, resume after a storage failure with
// a generic client error, and the body size limit. The
// Supabase client is faked in-memory; nothing touches the
// live project.
import {
  assertEquals,
  assertNotIncludes,
  assertTrue,
  DEVICE_ID,
  FakeDb,
  postRequest,
  proofHeaders,
  responseJson,
  withWipeConfirm,
} from "../_shared/test_helpers.ts";
import { SYNC_PULL_PATH, WIPE_DATA_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const { handleRequest } = await import("./index.ts");

const BODY = "{}";

function seededDb(): FakeDb {
  const db = new FakeDb();
  db.seed("transactions", [{ id: "tx-1" }, { id: "tx-2" }]);
  db.seed("properties", [{ id: "prop-1" }]);
  db.storageObjects.add("prop-1/photo.jpg");
  db.storageObjects.add("prop-1/other.png");
  return db;
}

function wipeRequest(headers: Record<string, string>): Request {
  return postRequest(WIPE_DATA_PATH, BODY, headers);
}

Deno.test("wipe with a valid proof and confirmation deletes everything", async () => {
  const db = seededDb();
  const headers = await withWipeConfirm(
    await proofHeaders(WIPE_DATA_PATH, BODY),
  );
  const response = await handleRequest(wipeRequest(headers), db);
  assertEquals(response.status, 200, "wipe succeeds");
  const json = await responseJson(response);
  assertEquals(json.wipe_state, "completed", "wipe reports completed");
  const deleted = json.deleted as Record<string, number>;
  assertEquals(deleted.transactions, 2, "transaction count is honest");
  assertEquals(deleted.property_photos, 2, "photo count is honest");
  assertEquals(db.rows("transactions").length, 0, "transactions are gone");
  assertEquals(db.rows("device_auth").length, 0, "device row is gone last");
  assertEquals(db.storageObjects.size, 0, "storage bucket is empty");
  const operations = db.rows("wipe_operations");
  assertEquals(operations.length, 1, "one wipe operation recorded");
  assertEquals(operations[0].state, "completed", "operation completed");
});

Deno.test("wipe without X-Wipe-Confirm is rejected and deletes nothing", async () => {
  const db = seededDb();
  const headers = await proofHeaders(WIPE_DATA_PATH, BODY);
  const response = await handleRequest(wipeRequest(headers), db);
  assertEquals(response.status, 401, "missing confirmation is 401");
  assertEquals(db.rows("transactions").length, 2, "nothing was deleted");
  assertEquals(
    db.rpcCalls.some((call) => call.name === "wipe_all_tables"),
    false,
    "the wipe RPC never ran",
  );
});

Deno.test("wipe with a wrong X-Wipe-Confirm is rejected and deletes nothing", async () => {
  const db = seededDb();
  const headers = {
    ...(await proofHeaders(WIPE_DATA_PATH, BODY)),
    "X-Wipe-Confirm": "00".repeat(32),
  };
  const response = await handleRequest(wipeRequest(headers), db);
  assertEquals(response.status, 401, "wrong confirmation is 401");
  const json = await responseJson(response);
  assertEquals(
    (json.errors as string[])[0],
    "device authentication failed",
    "error names the confirmation",
  );
  assertEquals(db.rows("transactions").length, 2, "nothing was deleted");
});

Deno.test("a sync-pull proof does not authorize a wipe", async () => {
  const db = seededDb();
  const headers = await withWipeConfirm(
    await proofHeaders(SYNC_PULL_PATH, BODY),
  );
  const response = await handleRequest(wipeRequest(headers), db);
  assertEquals(response.status, 401, "wrong-endpoint proof is 401");
  assertEquals(db.rows("transactions").length, 2, "nothing was deleted");
});

Deno.test("a wipe proof for a different device key is rejected", async () => {
  const db = seededDb();
  const headers = await withWipeConfirm(
    await proofHeaders(WIPE_DATA_PATH, BODY, { keyHex: "33".repeat(32) }),
  );
  const response = await handleRequest(wipeRequest(headers), db);
  assertEquals(response.status, 401, "wrong-key proof is 401");
  assertEquals(db.rows("transactions").length, 2, "nothing was deleted");
});

Deno.test("a storage failure fails generically and resume completes the wipe", async () => {
  const db = seededDb();
  db.failNext({
    storage: "remove",
    message: "storage backend exploded: bucket property-photos shard 7",
  });
  const headers = await withWipeConfirm(
    await proofHeaders(WIPE_DATA_PATH, BODY),
  );
  const failed = await handleRequest(wipeRequest(headers), db);
  assertEquals(failed.status, 500, "storage failure is 500");
  const failedJson = await responseJson(failed);
  assertEquals(failedJson.wipe_state, "failed", "wipe reports failed");
  assertNotIncludes(
    JSON.stringify(failedJson),
    "shard 7",
    "raw storage error text never reaches the client",
  );
  const deleted = failedJson.deleted as Record<string, number>;
  assertEquals(deleted.transactions, 2, "database counts survive the failure");
  assertEquals(db.rows("device_auth").length, 0, "database step already ran");
  assertTrue(db.storageObjects.size > 0, "photos remain for the resume");

  // Resume with the returned operation id + token (the device
  // row is gone, so the token is the authentication).
  const resumeBody = JSON.stringify({
    resume: true,
    operation_id: failedJson.operation_id,
    resume_token: failedJson.resume_token,
  });
  const resumed = await handleRequest(
    postRequest(WIPE_DATA_PATH, resumeBody, {
      Authorization:
        "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwicm9sZSI6ImFub24iLCJleHAiOjQxMDI0NDQ4MDB9.fakesignature",
    }),
    db,
  );
  assertEquals(resumed.status, 200, "resume succeeds");
  const resumedJson = await responseJson(resumed);
  assertEquals(resumedJson.wipe_state, "completed", "resume completes");
  assertEquals(db.storageObjects.size, 0, "storage is empty after resume");
});

Deno.test("resume with a wrong token is rejected", async () => {
  const db = seededDb();
  db.seed("wipe_operations", [{
    id: "op-1",
    device_id: DEVICE_ID,
    state: "database_done",
    deleted: {},
    storage_remaining: [],
    storage_deleted: 0,
    storage_done: false,
    resume_token_hash: "0".repeat(64),
  }]);
  const body = JSON.stringify({
    resume: true,
    operation_id: "op-1",
    resume_token: "f".repeat(64),
  });
  const response = await handleRequest(
    postRequest(WIPE_DATA_PATH, body, {
      Authorization:
        "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwicm9sZSI6ImFub24iLCJleHAiOjQxMDI0NDQ4MDB9.fakesignature",
    }),
    db,
  );
  assertEquals(response.status, 401, "wrong resume token is 401");
});

Deno.test("an oversize wipe body is rejected with 413 before any proof work", async () => {
  const db = seededDb();
  const body = JSON.stringify({ padding: "x".repeat(20 * 1024) });
  const headers = await withWipeConfirm(
    await proofHeaders(WIPE_DATA_PATH, body),
  );
  const response = await handleRequest(
    postRequest(WIPE_DATA_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 413, "oversize body is 413");
  assertEquals(db.rows("transactions").length, 2, "nothing was deleted");
});

Deno.test("completed resume still requires the token (audit L8)", async () => {
  const db = seededDb();
  db.seed("wipe_operations", [{
    id: "op-done",
    device_id: DEVICE_ID,
    state: "completed",
    deleted: { transactions: 42 },
    storage_remaining: [],
    storage_deleted: 0,
    storage_done: true,
    resume_token_hash: "0".repeat(64),
  }]);
  const body = JSON.stringify({
    resume: true,
    operation_id: "op-done",
    resume_token: "wrong-token",
  });
  const response = await handleRequest(
    postRequest(WIPE_DATA_PATH, body, {
      Authorization:
        "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwicm9sZSI6ImFub24iLCJleHAiOjQxMDI0NDQ4MDB9.fakesignature",
    }),
    db,
  );
  assertEquals(response.status, 401, "operation_id alone reveals nothing");
  const json = await responseJson(response);
  assertNotIncludes(
    JSON.stringify(json),
    "42",
    "deleted counts are not leaked without the token",
  );
});

// --- F-24: phase resume, token lifecycle, residual verify ---

async function failedWipe(db: FakeDb): Promise<Record<string, unknown>> {
  db.failNext({ storage: "remove", message: "storage down" });
  const headers = await withWipeConfirm(
    await proofHeaders(WIPE_DATA_PATH, BODY),
  );
  const failed = await handleRequest(wipeRequest(headers), db);
  assertEquals(failed.status, 500, "storage failure is partial");
  return await responseJson(failed);
}

function resumeRequest(
  operationId: unknown,
  token: unknown,
): Request {
  return postRequest(
    WIPE_DATA_PATH,
    JSON.stringify({
      resume: true,
      operation_id: operationId,
      resume_token: token,
    }),
    {
      Authorization:
        "Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJhdWQiOiJhdXRoZW50aWNhdGVkIiwicm9sZSI6ImFub24iLCJleHAiOjQxMDI0NDQ4MDB9.fakesignature",
    },
  );
}

Deno.test("resume after a post-DB failure preserves data created since and original counts (F-24)", async () => {
  const db = seededDb();
  const failedJson = await failedWipe(db);
  const op = db.rows("wipe_operations")[0];
  assertEquals(op.phase, "storage", "phase survives the failure");
  assertEquals(op.state, "failed", "state flips to failed");
  // The owner re-registers and creates new data before resuming.
  const future = new Date(Date.now() + 60_000).toISOString();
  db.seed("transactions", [{
    id: "tx-new",
    server_updated_at: future,
    created_at: future,
  }]);
  db.seed("device_auth", [{
    id: "new-device",
    sync_key: "22".repeat(32),
    created_at: future,
    updated_at: future,
  }]);
  const resumed = await handleRequest(
    resumeRequest(failedJson.operation_id, failedJson.resume_token),
    db,
  );
  assertEquals(resumed.status, 200, "resume completes");
  const json = await responseJson(resumed);
  const deleted = json.deleted as Record<string, number>;
  assertEquals(deleted.transactions, 2, "original DB counts preserved");
  assertEquals(
    db.rows("transactions").map((r) => r.id),
    ["tx-new"],
    "post-failure data is not re-wiped",
  );
  assertEquals(db.rows("device_auth").length, 1, "new device survives");
  assertEquals(
    db.rpcCalls.filter((c) => c.name === "wipe_all_tables").length,
    1,
    "database wipe ran exactly once",
  );
});

Deno.test("residual rows stamped during the wipe window are deleted at verify (F-24)", async () => {
  const db = seededDb();
  const failedJson = await failedWipe(db);
  // A write that landed during the wipe window (stamp before
  // the failure released the guard) is residue, not new data.
  const past = new Date(Date.now() - 60_000).toISOString();
  db.seed("transactions", [{
    id: "tx-residue",
    server_updated_at: past,
    created_at: past,
  }]);
  const resumed = await handleRequest(
    resumeRequest(failedJson.operation_id, failedJson.resume_token),
    db,
  );
  assertEquals(resumed.status, 200, "resume completes");
  assertEquals(db.rows("transactions").length, 0, "residue deleted");
  const json = await responseJson(resumed);
  const deleted = json.deleted as Record<string, number>;
  assertEquals(deleted.transactions, 3, "residue added to the counts");
});

Deno.test("resume token rotates on claim and the old token is single-use (F-24)", async () => {
  const db = seededDb();
  const failedJson = await failedWipe(db);
  db.failNext({ storage: "remove", message: "storage down again" });
  const again = await handleRequest(
    resumeRequest(failedJson.operation_id, failedJson.resume_token),
    db,
  );
  assertEquals(again.status, 500, "second storage failure is partial");
  const againJson = await responseJson(again);
  assertTrue(
    againJson.resume_token !== failedJson.resume_token,
    "token rotated on claim",
  );
  const replay = await handleRequest(
    resumeRequest(failedJson.operation_id, failedJson.resume_token),
    db,
  );
  assertEquals(replay.status, 401, "old token cannot resume again");
  const resumed = await handleRequest(
    resumeRequest(againJson.operation_id, againJson.resume_token),
    db,
  );
  assertEquals(resumed.status, 200, "rotated token resumes");
});

Deno.test("concurrent resumes with one token: exactly one claims (F-24 CAS)", async () => {
  const db = seededDb();
  const failedJson = await failedWipe(db);
  const [a, b] = await Promise.all([
    handleRequest(
      resumeRequest(failedJson.operation_id, failedJson.resume_token),
      db,
    ),
    handleRequest(
      resumeRequest(failedJson.operation_id, failedJson.resume_token),
      db,
    ),
  ]);
  const statuses = [a.status, b.status].sort();
  assertTrue(
    statuses[0] === 200 && (statuses[1] === 401 || statuses[1] === 409),
    `one resume wins, the other is refused (got ${statuses})`,
  );
});

Deno.test("expired resume token is refused (F-24)", async () => {
  const db = seededDb();
  const token = "ab".repeat(32);
  const { sha256Hex } = await import("../_shared/test_helpers.ts");
  db.seed("wipe_operations", [{
    id: "op-expired",
    device_id: DEVICE_ID,
    state: "failed",
    phase: "storage",
    deleted: { transactions: 1 },
    storage_remaining: [],
    storage_deleted: 0,
    storage_done: false,
    resume_token_hash: await sha256Hex(token),
    resume_expires_at: new Date(Date.now() - 1000).toISOString(),
  }]);
  const response = await handleRequest(
    resumeRequest("op-expired", token),
    db,
  );
  assertEquals(response.status, 401, "expired token is 401");
});

Deno.test("wrong resume tokens are rate-limited (F-24)", async () => {
  const db = seededDb();
  const failedJson = await failedWipe(db);
  for (let i = 0; i < 5; i++) {
    const wrong = await handleRequest(
      resumeRequest(failedJson.operation_id, "ff".repeat(32)),
      db,
    );
    assertEquals(wrong.status, 401, "wrong token is 401");
  }
  const locked = await handleRequest(
    resumeRequest(failedJson.operation_id, failedJson.resume_token),
    db,
  );
  assertEquals(locked.status, 429, "resume locks after 5 failures");
});

Deno.test("completed wipe scrubs device id/error and wipes bookkeeping (F-24)", async () => {
  const db = seededDb();
  db.seed("device_nonces", [{
    device_id: DEVICE_ID,
    nonce: "n1",
    endpoint: "/wipe-data",
    used_at: new Date().toISOString(),
  }]);
  db.seed("proof_failures", [{
    source_key: "203.0.113.7",
    failures: 3,
    locked_until: null,
    updated_at: new Date().toISOString(),
  }]);
  const headers = await withWipeConfirm(
    await proofHeaders(WIPE_DATA_PATH, BODY),
  );
  const response = await handleRequest(wipeRequest(headers), db);
  assertEquals(response.status, 200, "wipe completes");
  assertEquals(db.rows("device_nonces").length, 0, "nonces wiped");
  assertEquals(db.rows("proof_failures").length, 0, "proof failures wiped");
  const op = db.rows("wipe_operations")[0];
  assertEquals(op.device_id, "", "device id scrubbed at completion");
  assertEquals(op.error, null, "error detail scrubbed at completion");
  assertEquals(op.phase, "done", "phase done");
  assertTrue(
    typeof op.resume_expires_at === "string" &&
      Date.parse(op.resume_expires_at as string) <=
        Date.now() + 61 * 60 * 1000,
    "tombstone expires within the hour",
  );
});

Deno.test("bookkeeping prune expires old operations and nonces (F-24)", async () => {
  const db = seededDb();
  const old = new Date(Date.now() - 2 * 60 * 60 * 1000).toISOString();
  db.seed("wipe_operations", [{
    id: "op-old",
    device_id: DEVICE_ID,
    state: "completed",
    deleted: { transactions: 9 },
    resume_token_hash: "0".repeat(64),
    resume_expires_at: old,
    created_at: old,
    updated_at: old,
  }]);
  db.seed("device_nonces", [{
    device_id: DEVICE_ID,
    nonce: "old",
    endpoint: "/sync-pull",
    used_at: old,
  }]);
  // Any wipe-data request prunes first; a rejected one is fine.
  const headers = await proofHeaders(WIPE_DATA_PATH, BODY);
  await handleRequest(wipeRequest(headers), db);
  assertEquals(db.rows("wipe_operations").length, 0, "old operation pruned");
  assertEquals(
    db.rows("device_nonces").some((r) => r.nonce === "old"),
    false,
    "old nonce pruned",
  );
});
