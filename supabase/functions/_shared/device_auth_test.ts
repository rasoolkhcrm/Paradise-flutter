// Unit tests for supabase/functions/_shared/device_auth.ts
// (P-12): replay rejection, cross-endpoint rejection,
// out-of-window timestamps, and the body-bound legacy rotation
// proof (P-02). Run with `deno test supabase/functions` — no
// network or database needed: the Supabase client is faked
// in-memory. The only real network use is Deno fetching the
// supabase-js import of device_auth.ts on the first run.
import {
  clientSourceKey,
  SYNC_INGEST_PATH,
  SYNC_PULL_PATH,
  verifyDeviceAuth,
  verifyRotationProof,
  WIPE_DATA_PATH,
} from "./device_auth.ts";

// The path constants must stay exactly the paths the app signs
// (lib/supabase/device_auth.dart: "POST\n/functions/v1/<name>\n...")
// — D-107. The gateway strips the prefix, so if these ever drift
// from the app's signing shape, production breaks while these
// tests still pass; this assertion pins them together.
Deno.test("the endpoint path constants are the /functions/v1 paths the app signs", () => {
  assertEquals(
    SYNC_INGEST_PATH,
    "/functions/v1/sync-ingest",
    "sync-ingest constant",
  );
  assertEquals(SYNC_PULL_PATH, "/functions/v1/sync-pull", "sync-pull constant");
  assertEquals(WIPE_DATA_PATH, "/functions/v1/wipe-data", "wipe-data constant");
});

// --- tiny assertions (no external test dependency) -------------

function assertEquals(
  actual: unknown,
  expected: unknown,
  message: string,
): void {
  if (actual !== expected) {
    throw new Error(
      `assert failed: ${message} (expected ${JSON.stringify(expected)}, got ${
        JSON.stringify(actual)
      })`,
    );
  }
}

function assertIncludes(actual: string, part: string, message: string): void {
  if (!actual.includes(part)) {
    throw new Error(
      `assert failed: ${message} (expected ${
        JSON.stringify(actual)
      } to include ${JSON.stringify(part)})`,
    );
  }
}

// --- crypto helpers (WebCrypto, like the implementation) --------

function hexToBytes(hex: string): Uint8Array {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) {
    bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return bytes;
}

async function hmacHex(keyHex: string, message: string): Promise<string> {
  const keyBytes = hexToBytes(keyHex);
  const key = await crypto.subtle.importKey(
    "raw",
    // hexToBytes returns a fresh array with offset 0, so its
    // buffer is exactly the key bytes.
    keyBytes.buffer as ArrayBuffer,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(message),
  );
  return [...new Uint8Array(sig)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function sha256Hex(message: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(message),
  );
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

// --- fake Supabase client --------------------------------------

type Row = Record<string, unknown>;

class FakeQuery {
  #db: FakeDb;
  #table: string;
  #mode: "select" | "insert" | "update" | "delete" = "select";
  #filters: Array<(row: Row) => boolean> = [];
  #patch: Row | null = null;
  #insertRow: Row | null = null;

  constructor(db: FakeDb, table: string) {
    this.#db = db;
    this.#table = table;
  }

  select(_columns = "*"): this {
    this.#mode = "select";
    return this;
  }

  insert(row: Row): this {
    this.#mode = "insert";
    this.#insertRow = row;
    return this;
  }

  update(patch: Row): this {
    this.#mode = "update";
    this.#patch = patch;
    return this;
  }

  delete(): this {
    this.#mode = "delete";
    return this;
  }

  eq(column: string, value: unknown): this {
    this.#filters.push((row) => row[column] === value);
    return this;
  }

  lt(column: string, value: string): this {
    this.#filters.push((row) =>
      typeof row[column] === "string" &&
      (row[column] as string) < value
    );
    return this;
  }

  is(column: string, value: unknown): this {
    this.#filters.push((row) =>
      value === null
        ? row[column] === null || row[column] === undefined
        : row[column] === value
    );
    return this;
  }

  #rows(): Row[] {
    if (this.#table === "device_auth") {
      return [...this.#db.devices.values()];
    }
    if (this.#table === "device_nonces") return this.#db.nonces;
    if (this.#table === "proof_failures") {
      return [...this.#db.failures.values()];
    }
    return [];
  }

  #matches(row: Row): boolean {
    return this.#filters.every((f) => f(row));
  }

  maybeSingle(): Promise<{ data: Row | null; error: null }> {
    const found = this.#rows().find((row) => this.#matches(row));
    return Promise.resolve({ data: found ?? null, error: null });
  }

  #run(): { data: unknown; error: { code?: string; message: string } | null } {
    if (this.#mode === "insert") {
      const row = { ...(this.#insertRow as Row) };
      if (this.#table === "device_nonces") {
        const duplicate = this.#db.nonces.some((n) =>
          n.device_id === row.device_id && n.nonce === row.nonce
        );
        if (duplicate) {
          return {
            data: null,
            error: { code: "23505", message: "duplicate key" },
          };
        }
        this.#db.nonces.push(row);
      }
      return { data: [row], error: null };
    }
    if (this.#mode === "delete") {
      if (this.#table === "device_nonces") {
        this.#db.nonces = this.#db.nonces.filter((row) => !this.#matches(row));
      }
      if (this.#table === "proof_failures") {
        for (const [key, row] of this.#db.failures) {
          if (this.#matches(row)) this.#db.failures.delete(key);
        }
      }
      return { data: null, error: null };
    }
    if (this.#mode === "update") {
      for (const row of this.#rows()) {
        if (this.#matches(row)) Object.assign(row, this.#patch);
      }
      return { data: null, error: null };
    }
    return {
      data: this.#rows().filter((row) => this.#matches(row)),
      error: null,
    };
  }

  // Thenable, so `await query` works like a real Supabase call.
  then(
    onFulfilled?: (value: { data: unknown; error: unknown }) => unknown,
    onRejected?: (reason: unknown) => unknown,
  ): Promise<unknown> {
    return Promise.resolve(this.#run()).then(onFulfilled, onRejected);
  }
}

class FakeDb {
  devices = new Map<string, Row>();
  nonces: Row[] = [];
  failures = new Map<string, Row>();
  rpcCalls: Array<{ name: string; args: unknown }> = [];

  constructor(deviceId: string, keyHex: string) {
    this.devices.set(deviceId, {
      id: deviceId,
      sync_key: keyHex,
      locked_until: null,
    });
  }

  // deno-lint-ignore no-explicit-any
  from(table: string): any {
    return new FakeQuery(this, table);
  }

  // deno-lint-ignore no-explicit-any
  rpc(name: string, args: any): Promise<{ data: null; error: null }> {
    this.rpcCalls.push({ name, args });
    return Promise.resolve({ data: null, error: null });
  }
}

// --- shared fixtures -------------------------------------------

const DEVICE_ID = "11111111-1111-4111-8111-111111111111";
const KEY_HEX = "11".repeat(32);
const NEW_KEY_HEX = "22".repeat(32);
const BODY = JSON.stringify({ syncKeyHex: NEW_KEY_HEX });

function nowSeconds(): number {
  return Math.floor(Date.now() / 1000);
}

/// Path-bound v2 proof headers for one call.
async function v2Headers(
  path: string,
  rawBody: string,
  overrides: { timestamp?: string; nonce?: string } = {},
): Promise<Record<string, string>> {
  const timestamp = overrides.timestamp ?? `${nowSeconds()}`;
  const nonce = overrides.nonce ?? "a".repeat(32);
  const bodyHash = await sha256Hex(rawBody);
  const proof = await hmacHex(
    KEY_HEX,
    `POST\n${path}\n${timestamp}\n${nonce}\n${bodyHash}`,
  );
  return {
    "X-Sync-Device": DEVICE_ID,
    "X-Sync-Timestamp": timestamp,
    "X-Sync-Nonce": nonce,
    "X-Sync-Proof": proof,
  };
}

/// Pathless proof headers (sync-ingest form).
async function pathlessHeaders(
  rawBody: string,
  nonce = "c".repeat(32),
): Promise<Record<string, string>> {
  const timestamp = `${nowSeconds()}`;
  const bodyHash = await sha256Hex(rawBody);
  const proof = await hmacHex(
    KEY_HEX,
    `POST\n${timestamp}\n${nonce}\n${bodyHash}`,
  );
  return {
    "X-Sync-Device": DEVICE_ID,
    "X-Sync-Timestamp": timestamp,
    "X-Sync-Nonce": nonce,
    "X-Sync-Proof": proof,
  };
}

function requestFor(path: string, headers: Record<string, string>): Request {
  return new Request(`https://example.com${path}`, {
    method: "POST",
    headers,
    body: BODY,
  });
}

const tick = () => new Promise((resolve) => setTimeout(resolve, 10));

// --- verifyDeviceAuth ------------------------------------------

Deno.test("v2 proof verifies, then the same nonce is rejected as a replay", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const headers = await v2Headers(SYNC_PULL_PATH, BODY);
  const first = await verifyDeviceAuth(
    requestFor(SYNC_PULL_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    SYNC_PULL_PATH,
  );
  assertEquals(first.ok, true, "first use of the nonce verifies");
  const replay = await verifyDeviceAuth(
    requestFor(SYNC_PULL_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    SYNC_PULL_PATH,
  );
  assertEquals(replay.ok, false, "replayed nonce is rejected");
  assertIncludes(
    replay.error ?? "",
    "nonce has already been used",
    "replay error names the used nonce",
  );
});

Deno.test("a pathless sync-ingest proof replayed elsewhere is a cross-endpoint replay", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const headers = await pathlessHeaders(BODY);
  const atIngest = await verifyDeviceAuth(
    requestFor(SYNC_INGEST_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    SYNC_INGEST_PATH,
  );
  assertEquals(atIngest.ok, true, "pathless proof verifies at sync-ingest");
  const atPull = await verifyDeviceAuth(
    requestFor(SYNC_PULL_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    SYNC_PULL_PATH,
  );
  assertEquals(atPull.ok, false, "same proof at sync-pull is rejected");
  assertIncludes(
    atPull.error ?? "",
    "cross-endpoint replay",
    "error names the cross-endpoint replay",
  );
});

Deno.test("a path-bound sync-pull proof does not verify at wipe-data", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const headers = await v2Headers(SYNC_PULL_PATH, BODY);
  const result = await verifyDeviceAuth(
    requestFor(WIPE_DATA_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    WIPE_DATA_PATH,
  );
  assertEquals(result.ok, false, "sync-pull proof is rejected at wipe-data");
  assertEquals(
    result.error,
    "proof does not match",
    "wrong-endpoint proof fails the HMAC, not the nonce claim",
  );
});

Deno.test("a timestamp outside the 300-second window is rejected", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const headers = await v2Headers(SYNC_PULL_PATH, BODY, {
    timestamp: `${nowSeconds() - 301}`,
  });
  const result = await verifyDeviceAuth(
    requestFor(SYNC_PULL_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    SYNC_PULL_PATH,
  );
  assertEquals(result.ok, false, "stale proof is rejected");
  assertIncludes(
    result.error ?? "",
    "outside the allowed window",
    "error names the window",
  );
});

Deno.test("a successful proof prunes stale proof_failures rows", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  db.failures.set("1.2.3.4", {
    source_key: "1.2.3.4",
    failures: 5,
    locked_until: null,
    updated_at: new Date(Date.now() - 2 * 24 * 60 * 60 * 1000).toISOString(),
  });
  const headers = await v2Headers(SYNC_PULL_PATH, BODY);
  const result = await verifyDeviceAuth(
    requestFor(SYNC_PULL_PATH, headers),
    // deno-lint-ignore no-explicit-any
    db as any,
    BODY,
    SYNC_PULL_PATH,
  );
  assertEquals(result.ok, true, "proof verifies");
  // The prune is fire-and-forget: wait a tick, then check.
  await tick();
  assertEquals(db.failures.size, 0, "stale proof_failures row is pruned");
});

// --- verifyRotationProof (P-02) ---------------------------------

Deno.test("legacy rotation proof WITHOUT the body hash is rejected", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const timestamp = `${nowSeconds()}`;
  // The old, unbound form: HMAC over `pin-register\n<ts>` only.
  const proof = await hmacHex(KEY_HEX, `pin-register\n${timestamp}`);
  const result = await verifyRotationProof(
    // deno-lint-ignore no-explicit-any
    db as any,
    timestamp,
    proof,
    BODY,
    null,
    "POST",
    "/functions/v1/pin-register",
    "unknown",
    DEVICE_ID,
  );
  assertEquals(result.ok, false, "unbound legacy proof is rejected");
  assertEquals(
    result.error,
    "proof does not match",
    "unbound legacy proof fails the HMAC",
  );
});

Deno.test("legacy rotation proof WITH the body hash is accepted", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const timestamp = `${nowSeconds()}`;
  const bodyHash = await sha256Hex(BODY);
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\n${timestamp}\n${bodyHash}`,
  );
  const result = await verifyRotationProof(
    // deno-lint-ignore no-explicit-any
    db as any,
    timestamp,
    proof,
    BODY,
    null,
    "POST",
    "/functions/v1/pin-register",
    "unknown",
    DEVICE_ID,
  );
  assertEquals(result.ok, true, "body-bound legacy proof is accepted");
});

Deno.test("legacy rotation proof with a swapped body is rejected", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const timestamp = `${nowSeconds()}`;
  const bodyHash = await sha256Hex(BODY);
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\n${timestamp}\n${bodyHash}`,
  );
  // The attacker replays the captured proof with their own key.
  const swappedBody = JSON.stringify({ syncKeyHex: "33".repeat(32) });
  const result = await verifyRotationProof(
    // deno-lint-ignore no-explicit-any
    db as any,
    timestamp,
    proof,
    swappedBody,
    null,
    "POST",
    "/functions/v1/pin-register",
    "unknown",
    DEVICE_ID,
  );
  assertEquals(
    result.ok,
    false,
    "captured legacy proof cannot rotate to an attacker's key",
  );
});

Deno.test("v2 rotation proof verifies, then its nonce cannot be replayed", async () => {
  const db = new FakeDb(DEVICE_ID, KEY_HEX);
  const timestamp = `${nowSeconds()}`;
  const nonce = "b".repeat(32);
  const bodyHash = await sha256Hex(BODY);
  const proof = await hmacHex(
    KEY_HEX,
    `pin-register\nPOST\n/functions/v1/pin-register\n${timestamp}\n${nonce}\n${bodyHash}`,
  );
  const first = await verifyRotationProof(
    // deno-lint-ignore no-explicit-any
    db as any,
    timestamp,
    proof,
    BODY,
    nonce,
    "POST",
    "/functions/v1/pin-register",
    "unknown",
    DEVICE_ID,
  );
  assertEquals(first.ok, true, "v2 rotation proof verifies");
  const replay = await verifyRotationProof(
    // deno-lint-ignore no-explicit-any
    db as any,
    timestamp,
    proof,
    BODY,
    nonce,
    "POST",
    "/functions/v1/pin-register",
    "unknown",
    DEVICE_ID,
  );
  assertEquals(replay.ok, false, "replayed v2 rotation nonce is rejected");
  assertIncludes(
    replay.error ?? "",
    "nonce has already been used",
    "replay error names the used nonce",
  );
});

// --- clientSourceKey (P-07) -------------------------------------

Deno.test("clientSourceKey trusts cf-connecting-ip, then x-real-ip, then the last XFF entry", () => {
  const withCf = new Request("https://example.com/", {
    headers: {
      "cf-connecting-ip": "203.0.113.7",
      "x-real-ip": "198.51.100.9",
      "x-forwarded-for": "192.0.2.1, 198.51.100.9",
    },
  });
  assertEquals(
    clientSourceKey(withCf),
    "203.0.113.7",
    "cf-connecting-ip wins",
  );
  const withReal = new Request("https://example.com/", {
    headers: {
      "x-real-ip": "198.51.100.9",
      "x-forwarded-for": "192.0.2.1, 198.51.100.9",
    },
  });
  assertEquals(clientSourceKey(withReal), "198.51.100.9", "x-real-ip is next");
  const withXff = new Request("https://example.com/", {
    headers: { "x-forwarded-for": "192.0.2.1, 198.51.100.9" },
  });
  assertEquals(
    clientSourceKey(withXff),
    "198.51.100.9",
    "last XFF entry is used, not the spoofable first one",
  );
  const long = new Request("https://example.com/", {
    headers: { "x-forwarded-for": "x".repeat(100) },
  });
  assertEquals(
    clientSourceKey(long).length,
    64,
    "source key is capped at 64 chars",
  );
  const bare = new Request("https://example.com/");
  assertEquals(clientSourceKey(bare), "unknown", "no headers means unknown");
});
