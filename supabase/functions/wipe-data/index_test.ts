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
    "wipe confirmation does not match",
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
      Authorization: "Bearer test-anon-key",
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
      Authorization: "Bearer test-anon-key",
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
      Authorization: "Bearer test-anon-key",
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
