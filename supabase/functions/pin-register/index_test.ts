// Unit tests for pin-register (R-341): open first
// registration stays open (D-106 — no bootstrap gate),
// rotation needs the old-key proof (v2 and legacy forms),
// replayed nonces and locked sources are rejected, and the
// body size limit applies. The Supabase client is faked.
import {
  assertEquals,
  AUTH_HEADERS,
  DEVICE_ID,
  FakeDb,
  freshNonce,
  hmacHex,
  KEY_HEX,
  NEW_KEY_HEX,
  nowSeconds,
  postRequest,
  responseJson,
  sha256Hex,
} from "../_shared/test_helpers.ts";
import { PIN_REGISTER_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const { handleRequest } = await import("./index.ts");

function registerBody(syncKeyHex = NEW_KEY_HEX): string {
  return JSON.stringify({ syncKeyHex, deviceId: DEVICE_ID });
}

async function v2RotationHeaders(
  body: string,
  nonce = freshNonce(),
): Promise<Record<string, string>> {
  const timestamp = `${nowSeconds()}`;
  const bodyHash = await sha256Hex(body);
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\nPOST\n${PIN_REGISTER_PATH}\n${timestamp}\n${nonce}\n${bodyHash}`,
  );
  return {
    ...AUTH_HEADERS,
    "X-Sync-Device": DEVICE_ID,
    "X-Sync-Timestamp": timestamp,
    "X-Sync-Nonce": nonce,
    "X-Sync-Proof": proof,
  };
}

Deno.test("first registration is open: device id + key, no code, no proof", async () => {
  const db = new FakeDb(false);
  const body = registerBody();
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 200, "open registration succeeds (D-106)");
  const json = await responseJson(response);
  assertEquals(json.registered, true, "registered flag is set");
  const rows = db.rows("device_auth");
  assertEquals(rows.length, 1, "one device row created");
  assertEquals(rows[0].sync_key, NEW_KEY_HEX, "the sent key is stored");
});

Deno.test("rotation without a proof is rejected and keeps the old key", async () => {
  const db = new FakeDb();
  const body = registerBody();
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 401, "proofless rotation is 401");
  assertEquals(
    db.rows("device_auth")[0].sync_key,
    KEY_HEX,
    "the old key is untouched",
  );
});

Deno.test("rotation with a v2 proof succeeds, then its nonce cannot replay", async () => {
  const db = new FakeDb();
  const body = registerBody();
  const headers = await v2RotationHeaders(body);
  const first = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, headers),
    db,
  );
  assertEquals(first.status, 200, "v2 rotation succeeds");
  assertEquals(
    db.rows("device_auth")[0].sync_key,
    NEW_KEY_HEX,
    "the new key is stored",
  );
  const replay = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, headers),
    db,
  );
  assertEquals(replay.status, 401, "replayed rotation nonce is 401");
});

Deno.test("rotation with a body-bound legacy proof succeeds", async () => {
  const db = new FakeDb();
  const body = registerBody();
  const timestamp = `${nowSeconds()}`;
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\n${timestamp}\n${await sha256Hex(body)}`,
  );
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, {
      ...AUTH_HEADERS,
      "X-Sync-Device": DEVICE_ID,
      "X-Sync-Timestamp": timestamp,
      "X-Sync-Proof": proof,
    }),
    db,
  );
  assertEquals(response.status, 200, "legacy rotation succeeds");
});

Deno.test("a captured legacy proof cannot rotate to a swapped body", async () => {
  const db = new FakeDb();
  const body = registerBody();
  const timestamp = `${nowSeconds()}`;
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\n${timestamp}\n${await sha256Hex(body)}`,
  );
  const swapped = registerBody("33".repeat(32));
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, swapped, {
      ...AUTH_HEADERS,
      "X-Sync-Device": DEVICE_ID,
      "X-Sync-Timestamp": timestamp,
      "X-Sync-Proof": proof,
    }),
    db,
  );
  assertEquals(response.status, 401, "swapped-body rotation is 401");
  assertEquals(
    db.rows("device_auth")[0].sync_key,
    KEY_HEX,
    "the old key is untouched",
  );
});

Deno.test("an invalid syncKeyHex is a 400 and registers nothing", async () => {
  const db = new FakeDb(false);
  const body = registerBody("not-hex");
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 400, "bad key shape is 400");
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("a locked source is rejected before the device row is touched", async () => {
  const db = new FakeDb(false);
  db.seed("proof_failures", [{
    source_key: "pair|unknown|" + DEVICE_ID,
    failures: 5,
    locked_until: new Date(Date.now() + 60_000).toISOString(),
  }]);
  const body = registerBody();
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 401, "locked source is 401");
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("an oversize pin-register body is rejected with 413", async () => {
  const db = new FakeDb(false);
  const body = JSON.stringify({
    syncKeyHex: NEW_KEY_HEX,
    deviceId: DEVICE_ID,
    padding: "x".repeat(20 * 1024),
  });
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 413, "oversize body is 413");
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("registration is refused with 409 during a wipe (F-24)", async () => {
  const db = new FakeDb(false);
  db.seed("wipe_operations", [{
    id: "op-wipe",
    device_id: DEVICE_ID,
    state: "database_done",
    updated_at: new Date().toISOString(),
  }]);
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, registerBody(), AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 409, "wipe guard refuses registration");
  assertEquals(db.rows("device_auth").length, 0, "no device row created");
});
