// Unit tests for pin-register (R-341, R-369): first
// registration of a new device needs the owner code word
// (generic 401 for wrong/missing/malformed, attempt quotas,
// unseeded gate fails closed, code word alone can never take
// over an existing row), rotation needs the old-key proof
// (v2 and legacy forms), replayed nonces and locked sources
// are rejected, and the body size limit applies. The
// Supabase client is faked; the gate row seeded here holds a
// hash of a throwaway test code word, never a real one.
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

const TEST_CODE_WORD = "test-code-word-not-real";

/** Seeds registration_gate with a PBKDF2 hash of the test code
 *  word (minimum accepted iterations, to keep the suite fast). */
async function seedGate(db: FakeDb): Promise<void> {
  const salt = new Uint8Array(16).fill(7);
  const material = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(TEST_CODE_WORD),
    "PBKDF2",
    false,
    ["deriveBits"],
  );
  const derived = new Uint8Array(
    await crypto.subtle.deriveBits(
      { name: "PBKDF2", hash: "SHA-256", salt, iterations: 100000 },
      material,
      256,
    ),
  );
  const b64 = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes));
  db.seed("registration_gate", [{
    id: 1,
    kdf: "PBKDF2-HMAC-SHA256",
    iterations: 100000,
    salt_b64: b64(salt),
    hash_b64: b64(derived),
    dklen: 32,
  }]);
}

function registerBodyWithCode(codeWord: unknown): string {
  return JSON.stringify({
    syncKeyHex: NEW_KEY_HEX,
    deviceId: DEVICE_ID,
    codeWord,
  });
}

Deno.test("first registration with the correct code word succeeds", async () => {
  const db = new FakeDb(false);
  await seedGate(db);
  const response = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode(TEST_CODE_WORD),
      AUTH_HEADERS,
    ),
    db,
  );
  assertEquals(response.status, 200, "correct code word registers (R-369)");
  const json = await responseJson(response);
  assertEquals(json.registered, true, "registered flag is set");
  const rows = db.rows("device_auth");
  assertEquals(rows.length, 1, "one device row created");
  assertEquals(rows[0].sync_key, NEW_KEY_HEX, "the sent key is stored");
});

Deno.test("first registration without a code word is a generic 401", async () => {
  const db = new FakeDb(false);
  await seedGate(db);
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, registerBody(), AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 401, "codeless registration is refused");
  const json = await responseJson(response);
  assertEquals(
    json.errors,
    ["device authentication failed"],
    "the error is the generic one, no oracle",
  );
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
  assertEquals(
    db.rpcCalls.filter((c) => c.name === "check_and_record_rate").length,
    0,
    "a codeless request consumes no attempt quota",
  );
});

Deno.test("a wrong code word is the same generic 401 and registers nothing", async () => {
  const db = new FakeDb(false);
  await seedGate(db);
  const response = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode("wrong-code-word"),
      AUTH_HEADERS,
    ),
    db,
  );
  assertEquals(response.status, 401, "wrong code word is refused");
  const json = await responseJson(response);
  assertEquals(
    json.errors,
    ["device authentication failed"],
    "identical generic error as the missing-code case",
  );
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("a malformed code word is the same generic 401", async () => {
  const db = new FakeDb(false);
  await seedGate(db);
  for (const bad of ["", 42, null, "x".repeat(300)]) {
    const response = await handleRequest(
      postRequest(
        PIN_REGISTER_PATH,
        registerBodyWithCode(bad),
        AUTH_HEADERS,
      ),
      db,
    );
    assertEquals(response.status, 401, `malformed code ${typeof bad} is 401`);
  }
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("an unseeded gate fails closed for new registrations", async () => {
  const db = new FakeDb(false);
  const response = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode(TEST_CODE_WORD),
      AUTH_HEADERS,
    ),
    db,
  );
  assertEquals(response.status, 401, "no gate row, no registration");
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("code-word attempts are quota-limited per source", async () => {
  const db = new FakeDb(false);
  await seedGate(db);
  // Ten wrong attempts from one source are admitted to the
  // derivation; the eleventh is refused by quota — and even the
  // CORRECT code word then gets the same generic 401 until the
  // window passes (the quota is on attempts, not failures).
  for (let i = 0; i < 10; i++) {
    const r = await handleRequest(
      postRequest(
        PIN_REGISTER_PATH,
        registerBodyWithCode("wrong-" + i),
        AUTH_HEADERS,
      ),
      db,
    );
    assertEquals(r.status, 401, `wrong attempt ${i} is 401`);
  }
  const correct = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode(TEST_CODE_WORD),
      AUTH_HEADERS,
    ),
    db,
  );
  assertEquals(correct.status, 401, "quota exhausted: generic 401");
  assertEquals(db.rows("device_auth").length, 0, "nothing registered");
});

Deno.test("correct code word + exact registered key re-confirms only", async () => {
  const db = new FakeDb();
  await seedGate(db);
  const body = JSON.stringify({
    syncKeyHex: KEY_HEX,
    deviceId: DEVICE_ID,
    codeWord: TEST_CODE_WORD,
  });
  const response = await handleRequest(
    postRequest(PIN_REGISTER_PATH, body, AUTH_HEADERS),
    db,
  );
  assertEquals(response.status, 200, "same registration re-confirmed");
  assertEquals(
    db.rows("device_auth")[0].sync_key,
    KEY_HEX,
    "the key is unchanged",
  );
});

Deno.test("the code word alone can never take over an existing row", async () => {
  const db = new FakeDb();
  await seedGate(db);
  const response = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode(TEST_CODE_WORD),
      AUTH_HEADERS,
    ),
    db,
  );
  assertEquals(
    response.status,
    401,
    "correct code + different key is still refused without proof",
  );
  assertEquals(
    db.rows("device_auth")[0].sync_key,
    KEY_HEX,
    "the old key is untouched",
  );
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
  await seedGate(db);
  const response = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode(TEST_CODE_WORD),
      AUTH_HEADERS,
    ),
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
  await seedGate(db);
  const response = await handleRequest(
    postRequest(
      PIN_REGISTER_PATH,
      registerBodyWithCode(TEST_CODE_WORD),
      AUTH_HEADERS,
    ),
    db,
  );
  assertEquals(response.status, 409, "wipe guard refuses registration");
  assertEquals(db.rows("device_auth").length, 0, "no device row created");
});
