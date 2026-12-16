// Batch 9 (F-37/F-38/F-39): device list/revocation, revoked
// and expired keys, legacy-proof downgrade/replay closure,
// registration quota, share-token hashing, Authorization shape.
import {
  assertEquals,
  assertTrue,
  AUTH_HEADERS,
  DEVICE_ID,
  FakeDb,
  freshNonce,
  hmacHex,
  KEY_HEX,
  NEW_KEY_HEX,
  nowSeconds,
  postRequest,
  proofHeaders,
  responseJson,
  sha256Hex,
} from "../_shared/test_helpers.ts";
import {
  DEVICES_PATH,
  PIN_REGISTER_PATH,
  SHARE_LINKS_PATH,
  SYNC_PULL_PATH,
  verifyDeviceAuth,
  verifyRotationProof,
} from "../_shared/device_auth.ts";
import { hasValidAuthorization } from "../_shared/http.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const devices = await import("./index.ts");
const pinRegister = await import("../pin-register/index.ts");
const shareLinks = await import("../share-links/index.ts");
const publicShare = await import("../public-share/index.ts");

const OTHER_ID = "55555555-5555-4555-8555-555555555555";

Deno.test("devices list shows devices without keys; revoke kills the other", async () => {
  const db = new FakeDb();
  db.seed("device_auth", [
    {
      id: DEVICE_ID,
      sync_key: KEY_HEX,
      locked_until: null,
      label: "گوشی",
      platform: "android",
      created_at: "2026-12-01T00:00:00Z",
      revoked_at: null,
    },
    {
      id: OTHER_ID,
      sync_key: NEW_KEY_HEX,
      locked_until: null,
      label: "ویندوز",
      platform: "windows",
      created_at: "2026-12-02T00:00:00Z",
      revoked_at: null,
    },
  ]);
  const listBody = JSON.stringify({ action: "list" });
  const listRes = await devices.handleRequest(
    postRequest(
      DEVICES_PATH,
      listBody,
      await proofHeaders(DEVICES_PATH, listBody),
    ),
    db,
  );
  assertEquals(listRes.status, 200, "list succeeds");
  const listJson = await responseJson(listRes);
  const listed = listJson.devices as Array<Record<string, unknown>>;
  assertEquals(listed.length, 2, "both devices listed");
  assertTrue(!("sync_key" in listed[0]), "no key material in list");
  assertEquals(listed[0].current, true, "current device marked");

  const revokeBody = JSON.stringify({ action: "revoke", device_id: OTHER_ID });
  const revokeRes = await devices.handleRequest(
    postRequest(
      DEVICES_PATH,
      revokeBody,
      await proofHeaders(DEVICES_PATH, revokeBody),
    ),
    db,
  );
  assertEquals(revokeRes.status, 200, "revoke succeeds");
  const row = db.rows("device_auth").find((r) => r.id === OTHER_ID)!;
  assertTrue(row.revoked_at != null, "revoked_at stamped");

  // The revoked device's proof is now rejected everywhere.
  const pullBody = "{}";
  const headers = await proofHeaders(SYNC_PULL_PATH, pullBody, {
    deviceId: OTHER_ID,
    keyHex: NEW_KEY_HEX,
  });
  const check = await verifyDeviceAuth(
    postRequest(SYNC_PULL_PATH, pullBody, headers),
    db,
    pullBody,
    SYNC_PULL_PATH,
  );
  assertEquals(check.ok, false, "revoked key rejected");
  assertEquals(check.error, "device authentication failed", "uniform error");

  // Self-revoke is refused.
  const selfBody = JSON.stringify({ action: "revoke", device_id: DEVICE_ID });
  const selfRes = await devices.handleRequest(
    postRequest(
      DEVICES_PATH,
      selfBody,
      await proofHeaders(DEVICES_PATH, selfBody),
    ),
    db,
  );
  assertEquals(selfRes.status, 400, "self-revoke refused");
});

Deno.test("expired key is refused for calls but may rotate (offline renewal)", async () => {
  const db = new FakeDb();
  db.seed("device_auth", [{
    id: DEVICE_ID,
    sync_key: KEY_HEX,
    locked_until: null,
    revoked_at: null,
    key_expires_at: new Date(Date.now() - 1000).toISOString(),
  }]);
  const body = "{}";
  const check = await verifyDeviceAuth(
    postRequest(
      SYNC_PULL_PATH,
      body,
      await proofHeaders(SYNC_PULL_PATH, body),
    ),
    db,
    body,
    SYNC_PULL_PATH,
  );
  assertEquals(check.ok, false, "expired key refused for normal calls");

  const regBody = JSON.stringify({ syncKeyHex: NEW_KEY_HEX });
  const ts = `${nowSeconds()}`;
  const nonce = freshNonce();
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\nPOST\n${PIN_REGISTER_PATH}\n${ts}\n${nonce}\n${await sha256Hex(
      regBody,
    )}`,
  );
  const rotation = await verifyRotationProof(
    db,
    ts,
    proof,
    regBody,
    nonce,
    "POST",
    PIN_REGISTER_PATH,
    "unknown",
    DEVICE_ID,
  );
  assertEquals(rotation.ok, true, "expired key may prove a rotation");
});

Deno.test("nonce presented forces v2: legacy proof with a nonce is rejected", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({ syncKeyHex: NEW_KEY_HEX });
  const ts = `${nowSeconds()}`;
  const legacyProof = await hmacHex(
    KEY_HEX,
    `pin-register\n${ts}\n${await sha256Hex(body)}`,
  );
  const result = await verifyRotationProof(
    db,
    ts,
    legacyProof,
    body,
    freshNonce(),
    "POST",
    PIN_REGISTER_PATH,
    "unknown",
    DEVICE_ID,
  );
  assertEquals(result.ok, false, "no downgrade when a nonce is presented");
});

Deno.test("legacy rotation proof is single-use (replay window closed)", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({ syncKeyHex: NEW_KEY_HEX });
  const ts = `${nowSeconds()}`;
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\n${ts}\n${await sha256Hex(body)}`,
  );
  const first = await verifyRotationProof(
    db,
    ts,
    proof,
    body,
    null,
    "POST",
    PIN_REGISTER_PATH,
    "unknown",
    DEVICE_ID,
  );
  assertEquals(first.ok, true, "first legacy rotation accepted");
  const replay = await verifyRotationProof(
    db,
    ts,
    proof,
    body,
    null,
    "POST",
    PIN_REGISTER_PATH,
    "unknown",
    DEVICE_ID,
  );
  assertEquals(replay.ok, false, "identical legacy proof cannot replay");
});

Deno.test("registration quota stops device minting from one source", async () => {
  const db = new FakeDb(false);
  // R-369: even with the correct code word, the successful-
  // registration quota still applies. Seed the gate with a hash
  // of a throwaway test code word.
  const salt = new Uint8Array(16).fill(7);
  const material = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode("test-code-word-not-real"),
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
  // Pre-fill the source bucket at the hourly limit.
  db.seed(
    "rate_events",
    Array.from({ length: 10 }, () => ({
      kind: "register",
      rate_key: "unknown",
      created_at: new Date().toISOString(),
    })),
  );
  const body = JSON.stringify({
    syncKeyHex: NEW_KEY_HEX,
    deviceId: OTHER_ID,
    codeWord: "test-code-word-not-real",
  });
  const res = await pinRegister.handleRequest(
    postRequest(PIN_REGISTER_PATH, body, {
      ...AUTH_HEADERS,
      "X-Sync-Device": OTHER_ID,
    }),
    db,
  );
  assertEquals(res.status, 429, "quota exceeded");
  assertEquals(db.rows("device_auth").length, 0, "no device minted");
});

Deno.test("share token is hashed at rest and still opens + revokes by id", async () => {
  const db = new FakeDb();
  const propertyId = "22222222-2222-4222-8222-222222222222";
  db.seed("properties", [{ id: propertyId, photo_urls: [] }]);
  const createBody = JSON.stringify({
    action: "create",
    property_id: propertyId,
    expires_at: null,
    allow_location: false,
    photo_paths: [],
  });
  const createRes = await shareLinks.handleRequest(
    postRequest(
      SHARE_LINKS_PATH,
      createBody,
      await proofHeaders(SHARE_LINKS_PATH, createBody),
    ),
    db,
  );
  assertEquals(createRes.status, 200, "create succeeds");
  const created = (await responseJson(createRes)).link as Record<
    string,
    unknown
  >;
  const plain = created.token as string;
  assertTrue(plain.length === 32, "plaintext returned once");
  const stored = db.rows("share_links")[0];
  assertEquals(stored.token, null, "plaintext not stored");
  assertEquals(
    stored.token_hash,
    await sha256Hex(plain),
    "only the hash is stored",
  );

  const openRes = await publicShare.handleRequest(
    new Request(`https://example.com/public-share?token=${plain}`),
    db,
  );
  assertEquals(openRes.status, 200, "hashed link still opens");

  const listBody = JSON.stringify({
    action: "list",
    property_id: propertyId,
  });
  const listRes = await shareLinks.handleRequest(
    postRequest(
      SHARE_LINKS_PATH,
      listBody,
      await proofHeaders(SHARE_LINKS_PATH, listBody),
    ),
    db,
  );
  const listed = (await responseJson(listRes)).links as Array<
    Record<string, unknown>
  >;
  assertEquals(listed[0].token, null, "list carries no token");

  const revokeBody = JSON.stringify({ action: "revoke", id: stored.id });
  const revokeRes = await shareLinks.handleRequest(
    postRequest(
      SHARE_LINKS_PATH,
      revokeBody,
      await proofHeaders(SHARE_LINKS_PATH, revokeBody),
    ),
    db,
  );
  assertEquals(revokeRes.status, 200, "revoke by id succeeds");
  const reopenRes = await publicShare.handleRequest(
    new Request(`https://example.com/public-share?token=${plain}`),
    db,
  );
  assertEquals(reopenRes.status, 404, "revoked link no longer opens");
});

Deno.test("Authorization shape: anon JWT ok, junk and service_role refused", () => {
  const jwt = (role: string, exp = 4102444800) => {
    const enc = (o: unknown) =>
      btoa(JSON.stringify(o)).replace(/=/g, "").replace(/\+/g, "-")
        .replace(/\//g, "_");
    return `${enc({ alg: "HS256", typ: "JWT" })}.${
      enc({ aud: "authenticated", role, exp })
    }.fakesignature`;
  };
  const req = (auth?: string) =>
    new Request("https://example.com/", {
      headers: auth ? { Authorization: auth } : {},
    });
  assertTrue(hasValidAuthorization(req(`Bearer ${jwt("anon")}`)), "anon JWT");
  assertTrue(
    !hasValidAuthorization(req(`Bearer ${jwt("service_role")}`)),
    "service_role refused",
  );
  assertTrue(
    !hasValidAuthorization(req(`Bearer ${jwt("anon", 1000)}`)),
    "expired refused",
  );
  assertTrue(!hasValidAuthorization(req("Bearer short")), "junk refused");
  assertTrue(!hasValidAuthorization(req()), "missing refused");
  assertTrue(
    hasValidAuthorization(req("Bearer sb_publishable_abcdefghijklmnop")),
    "publishable key accepted",
  );
});
