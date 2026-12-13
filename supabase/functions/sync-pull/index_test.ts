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
    seedNullTransactions(db, 1200);
    const merged = await pullAll(db);
    const transactions = merged.get("transactions") as Row[];
    assertEquals(transactions.length, 1210, "every transaction arrives");
    assertEquals(
      new Set(transactions.map((row) => row.id)).size,
      1210,
      "no transaction is repeated",
    );
    // Finished tables are read once, not re-downloaded per page.
    const callsFor = (table: string) =>
      db.rpcCalls.filter((call) =>
        call.name === "sync_pull_page" && call.args.p_table === table
      ).length;
    assertEquals(callsFor("transactions"), 3, "transactions take 3 pages");
    for (const table of TABLES) {
      if (table === "transactions") continue;
      assertEquals(callsFor(table), 1, `${table} is read exactly once`);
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
    rpc: "sync_pull_page",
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
