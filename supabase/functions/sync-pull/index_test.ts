// Unit tests for sync-pull (R-341): paging over more than
// one page of NULL occurred_at transactions (against BOTH the
// old RPC behaviour that locked page 2 and the new migration's
// '-infinity' cursor), finished tables sent once, malformed
// cursors, generic errors, and the body size limit. The
// client loop below mirrors fetchAllPages in
// lib/sync/sync_pull.dart: cursors are sent only for tables
// that reported has_more.
import {
  assertEquals,
  assertNotIncludes,
  assertTrue,
  FakeDb,
  postRequest,
  proofHeaders,
  responseJson,
  type Row,
} from "../_shared/test_helpers.ts";
import { SYNC_PULL_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const { handleRequest } = await import("./index.ts");

const TABLES = [
  "bank_accounts",
  "transactions",
  "properties",
  "deals",
  "obligations",
  "personal_assets",
  "journal_entries",
  "phase5_trash",
];

function uuid(n: number): string {
  return `00000000-0000-4000-8000-${n.toString().padStart(12, "0")}`;
}

async function pullPage(
  db: FakeDb,
  cursors: Record<string, Row | null>,
): Promise<{ status: number; json: Record<string, unknown> }> {
  const body = JSON.stringify({ cursors });
  const headers = await proofHeaders(SYNC_PULL_PATH, body);
  const response = await handleRequest(
    postRequest(SYNC_PULL_PATH, body, headers),
    db,
  );
  return { status: response.status, json: await responseJson(response) };
}

/** The Dart client's paging loop, faithfully: start with empty
 *  cursors, then send next_cursor only for has_more tables. */
async function pullAll(
  db: FakeDb,
): Promise<Map<string, Row[]>> {
  const merged = new Map<string, Row[]>(
    TABLES.map((table) => [table, []]),
  );
  let cursors: Record<string, Row | null> = {};
  for (let page = 0; page < 20; page++) {
    const { status, json } = await pullPage(db, cursors);
    assertEquals(status, 200, `page ${page + 1} succeeds`);
    let anyHasMore = false;
    const next: Record<string, Row | null> = {};
    for (const table of TABLES) {
      const pageObject = json[table] as Row;
      assertTrue(pageObject !== undefined, `${table} present on every page`);
      merged.get(table)?.push(...(pageObject.rows as Row[]));
      if (pageObject.has_more === true) {
        anyHasMore = true;
        next[table] = pageObject.next_cursor as Row | null;
      }
    }
    if (!anyHasMore) return merged;
    cursors = next;
  }
  throw new Error("pull did not finish in 20 pages");
}

function seedNullTransactions(db: FakeDb, count: number): void {
  const rows: Row[] = [];
  for (let i = 0; i < count; i++) {
    rows.push({
      id: uuid(1000 + i),
      sms_hash: `doc-${i}`,
      occurred_at: null,
    });
  }
  // A few dated rows after the NULL block.
  for (let i = 0; i < 10; i++) {
    rows.push({
      id: uuid(5000 + i),
      sms_hash: `doc-dated-${i}`,
      occurred_at: `2026-12-${10 + i}T00:00:00.000Z`,
    });
  }
  db.seed("transactions", rows);
  db.seed("properties", [{ id: uuid(1), updated_at: "2026-12-01T00:00:00Z" }]);
  db.seed("bank_accounts", [{ id: uuid(2) }]);
}

for (const mode of ["old", "new"] as const) {
  Deno.test(`pull pages over 1200 NULL occurred_at transactions (${mode} RPC)`, async () => {
    const db = new FakeDb();
    db.pullRpcMode = mode;
    if (mode === "old") {
      // Pre-migration server: no sync_pull_pages snapshot RPC,
      // per-table sync_pull_page with the old ordering.
      db.pullPagesMode = "missing";
    }
    seedNullTransactions(db, 1200);
    const merged = await pullAll(db);
    const transactions = merged.get("transactions") as Row[];
    assertEquals(transactions.length, 1210, "every transaction arrives");
    assertEquals(
      new Set(transactions.map((row) => row.id)).size,
      1210,
      "no transaction is repeated",
    );
    if (mode === "new") {
      // One snapshot RPC per page; finished tables are not in
      // the continuation cursors, so they are read once.
      const snapshotCalls = db.rpcCalls.filter((call) =>
        call.name === "sync_pull_pages"
      );
      assertEquals(snapshotCalls.length, 3, "one snapshot call per page");
      const continuation = snapshotCalls[1].args.p_cursors as Row;
      assertEquals(
        Object.keys(continuation),
        ["transactions"],
        "only the unfinished table is re-read",
      );
    } else {
      const callsFor = (table: string) =>
        db.rpcCalls.filter((call) =>
          call.name === "sync_pull_page" && call.args.p_table === table
        ).length;
      assertEquals(callsFor("transactions"), 3, "transactions take 3 pages");
      for (const table of TABLES) {
        if (table === "transactions") continue;
        assertEquals(callsFor(table), 1, `${table} is read exactly once`);
      }
    }
    assertEquals(
      (merged.get("properties") as Row[]).length,
      1,
      "the property arrives once, not once per page",
    );
  });
}

Deno.test("a null cursor value is translated to -infinity before the RPC", async () => {
  const db = new FakeDb();
  db.pullRpcMode = "old"; // emits { value: null, id } cursors
  db.pullPagesMode = "missing"; // pre-migration per-table path
  seedNullTransactions(db, 600);
  const first = await pullPage(db, {});
  const firstPage = first.json.transactions as Row;
  assertEquals(firstPage.has_more, true, "first page has more");
  const cursor = firstPage.next_cursor as Row;
  assertEquals(cursor.value, null, "old RPC minted a null cursor value");
  const second = await pullPage(db, { transactions: cursor });
  assertEquals(second.status, 200, "page 2 no longer locks with a 500");
  const rpcArgs = db.rpcCalls
    .filter((call) => call.args.p_table === "transactions")
    .at(-1)?.args;
  assertEquals(
    rpcArgs?.p_cursor_value,
    "-infinity",
    "the handler translated null to -infinity",
  );
  const secondPage = second.json.transactions as Row;
  assertEquals(
    (secondPage.rows as Row[]).length,
    110,
    "page 2 carries the remaining rows",
  );
  // Finished tables answer an empty last page without a re-read.
  const properties = second.json.properties as Row;
  assertEquals(properties.rows, [], "finished table sends no rows again");
  assertEquals(properties.has_more, false, "finished table stays finished");
});

Deno.test("bank_accounts pages by its id-only cursor", async () => {
  const db = new FakeDb();
  db.seed(
    "bank_accounts",
    Array.from({ length: 501 }, (_, i) => ({ id: uuid(100 + i) })),
  );
  const merged = await pullAll(db);
  assertEquals(
    (merged.get("bank_accounts") as Row[]).length,
    501,
    "every account arrives across two pages",
  );
});

Deno.test("a malformed cursor is a 400, not a 500", async () => {
  const db = new FakeDb();
  const badId = await pullPage(db, {
    transactions: { value: "2026-12-01T00:00:00Z", id: "not-a-uuid" },
  });
  assertEquals(badId.status, 400, "bad cursor id is 400");
  const badValue = await pullPage(db, {
    transactions: { value: "not-a-date", id: uuid(1) },
  });
  assertEquals(badValue.status, 400, "bad cursor value is 400");
  const unknownTable = await pullPage(db, {
    secrets: { value: null, id: uuid(1) },
  });
  assertEquals(unknownTable.status, 400, "unknown cursor table is 400");
});

Deno.test("an RPC failure is a generic 500 with no database text", async () => {
  const db = new FakeDb();
  db.failNext({
    rpc: "sync_pull_pages",
    message: "permission denied for table transactions (42501)",
  });
  const { status, json } = await pullPage(db, {});
  assertEquals(status, 500, "RPC failure is 500");
  assertNotIncludes(
    JSON.stringify(json),
    "42501",
    "raw database error text never reaches the client",
  );
});

Deno.test("pull rejects a wrong-key proof", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({ cursors: {} });
  const headers = await proofHeaders(SYNC_PULL_PATH, body, {
    keyHex: "33".repeat(32),
  });
  const response = await handleRequest(
    postRequest(SYNC_PULL_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 401, "wrong-key proof is 401");
});

Deno.test("an oversize pull body is rejected with 413", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({ padding: "x".repeat(70 * 1024) });
  const headers = await proofHeaders(SYNC_PULL_PATH, body);
  const response = await handleRequest(
    postRequest(SYNC_PULL_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 413, "oversize body is 413");
});

// --- Audit batch 4: F-26 pagination --------------------------

Deno.test("malformed cursor shapes are 400, never coerced (F-26)", async () => {
  const db = new FakeDb();
  const cases: Array<[string, Record<string, unknown>]> = [
    ["cursor is a string", { transactions: "abc" }],
    ["cursor value is a number", { transactions: { value: 42, id: uuid(1) } }],
    ["cursor id is a number", { transactions: { value: null, id: 42 } }],
    ["value without id", {
      transactions: { value: "2026-12-01T00:00:00.000Z", id: null },
    }],
    ["extra cursor key", {
      transactions: { value: null, id: uuid(1), limit: 5 },
    }],
    ["bank_accounts with a value", {
      bank_accounts: { value: "2026-12-01T00:00:00.000Z", id: uuid(1) },
    }],
    ["non-ISO cursor value", {
      transactions: { value: "Dec 1 2026", id: uuid(1) },
    }],
  ];
  for (const [name, cursors] of cases) {
    const { status } = await pullPage(
      db,
      cursors as Record<string, Row | null>,
    );
    assertEquals(status, 400, `${name} is 400`);
  }
  // cursors itself not an object.
  const body = JSON.stringify({ cursors: [1, 2] });
  const headers = await proofHeaders(SYNC_PULL_PATH, body);
  const response = await handleRequest(
    postRequest(SYNC_PULL_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 400, "array cursors is 400");
});

Deno.test("pull orders by server stamp, not mutable client updated_at (F-26)", async () => {
  const db = new FakeDb();
  // Client clocks run backwards against server order: ordering
  // by updated_at would page in the opposite sequence and a
  // mid-pull stale overwrite could move a row behind the
  // cursor. Server-stamp order is stable.
  db.seed("properties", [
    {
      id: uuid(1),
      updated_at: "2026-12-14T12:00:00.000Z",
      server_updated_at: "2026-12-14T10:00:00.000Z",
    },
    {
      id: uuid(2),
      updated_at: "2026-12-14T11:00:00.000Z",
      server_updated_at: "2026-12-14T11:00:00.000Z",
    },
    {
      id: uuid(3),
      updated_at: "2026-12-14T10:00:00.000Z",
      server_updated_at: "2026-12-14T12:00:00.000Z",
    },
  ]);
  const { status, json } = await pullPage(db, {});
  assertEquals(status, 200, "pull succeeds");
  const rows = (json.properties as Row).rows as Row[];
  assertEquals(
    rows.map((row) => row.id),
    [uuid(1), uuid(2), uuid(3)],
    "rows arrive in server-stamp order",
  );
});

Deno.test("an oversize page is trimmed with has_more and a cursor (F-26)", async () => {
  const db = new FakeDb();
  // 500 rows of ~4 KiB each: ~2 MiB serialized, over the
  // 1 MiB per-table budget.
  db.seed(
    "properties",
    Array.from({ length: 500 }, (_, i) => ({
      id: uuid(1000 + i),
      title: "x".repeat(4096),
      updated_at: "2026-12-14T10:00:00.000Z",
      server_updated_at: `2026-12-14T10:${String(i % 60).padStart(2, "0")}:${
        String(Math.floor(i / 60)).padStart(2, "0")
      }.000Z`,
    })),
  );
  const { status, json } = await pullPage(db, {});
  assertEquals(status, 200, "pull succeeds");
  const page = json.properties as Row;
  const rows = page.rows as Row[];
  assertTrue(rows.length < 500, "page was trimmed");
  assertTrue(rows.length > 0, "page is not empty");
  assertEquals(page.has_more, true, "trimmed page reports has_more");
  const cursor = page.next_cursor as Row;
  assertEquals(
    cursor.id,
    rows[rows.length - 1].id,
    "cursor minted from the last kept row",
  );
  assertTrue(
    JSON.stringify(rows).length <= 1024 * 1024 + 8192,
    "trimmed page fits the byte budget",
  );
  // The continuation delivers the rest exactly once.
  const merged = await pullAll(db);
  const properties = merged.get("properties") as Row[];
  assertEquals(properties.length, 500, "every property arrives");
  assertEquals(
    new Set(properties.map((row) => row.id)).size,
    500,
    "no property repeated across trimmed pages",
  );
});

Deno.test("missing snapshot RPC falls back per-table and says so (F-23/F-26)", async () => {
  const db = new FakeDb();
  db.pullPagesMode = "missing";
  db.seed("properties", [{ id: uuid(1), updated_at: "2026-12-01T00:00:00Z" }]);
  const { status, json } = await pullPage(db, {});
  assertEquals(status, 200, "fallback pull succeeds");
  assertEquals(json.fallback_used, true, "fallback is signalled");
  assertEquals(
    ((json.properties as Row).rows as Row[]).length,
    1,
    "rows still arrive",
  );
});
