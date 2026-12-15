// Unit tests for sync-ingest (R-341): sms_hash validation
// (the real doc-/doc-manual- forms accepted, filter-injection
// shapes rejected), the entries cap, honest applied/skipped
// counts on partial failure, intra-batch deduplication, and
// idempotent retries. The Supabase client is faked in-memory.
import {
  assertEquals,
  assertNotIncludes,
  assertTrue,
  FakeDb,
  pathlessHeaders,
  postRequest,
  proofHeaders,
  responseJson,
  type Row,
} from "../_shared/test_helpers.ts";
import { SYNC_INGEST_PATH } from "../_shared/device_auth.ts";

Deno.env.set("PARADISE_EDGE_TEST_MODE", "1");
const {
  clampFutureTimestamp,
  handleRequest,
  isMissingRpcError,
  isValidSmsHash,
  MAX_ENTRIES,
  mergeBankAccountRow,
} = await import(
  "./index.ts"
);

function uuid(n: number): string {
  return `00000000-0000-4000-8000-${n.toString().padStart(12, "0")}`;
}

const ACCOUNT_ID = uuid(1);
const PROPERTY_ID = uuid(2);

function bankAccountEntry(): Row {
  return {
    entity: "bank_account",
    entity_id: ACCOUNT_ID,
    payload: {
      id: ACCOUNT_ID,
      bank_name: "Tejarat",
      account_number_last4: "1234",
      balance_rial: 1000,
      holder_name: "",
    },
  };
}

function transactionEntry(
  id: string,
  smsHash: string | null,
): Row {
  return {
    entity: "transaction",
    entity_id: id,
    payload: {
      id,
      bank_account_id: ACCOUNT_ID,
      amount_rial: 5000,
      balance_rial: null,
      direction: "in",
      sms_hash: smsHash,
      occurred_at: null,
    },
  };
}

function propertyEntry(title: string): Row {
  return {
    entity: "property",
    entity_id: PROPERTY_ID,
    payload: {
      id: PROPERTY_ID,
      code: "P-1",
      type: "apartment",
      purpose: "sale",
      title,
      province: "",
      city: "",
      address: "",
      area_sqm: null,
      rooms: null,
      floor: null,
      total_floors: null,
      units_per_floor: null,
      year_built: null,
      deed_status: "",
      land_kind: "",
      apartment_scope: "",
      price_per_metre_rial: null,
      total_price_rial: null,
      rent_deposit_rial: null,
      monthly_rent_rial: null,
      latitude: null,
      longitude: null,
      owner_name: "",
      owner_phone: "",
      description: "",
      status: "available",
      photo_urls: [],
      created_at: "2026-12-13T00:00:00.000Z",
      updated_at: "2026-12-13T00:00:00.000Z",
    },
  };
}

async function ingest(
  db: FakeDb,
  entries: Row[],
): Promise<{ status: number; json: Record<string, unknown> }> {
  const body = JSON.stringify({ entries });
  const headers = await pathlessHeaders(body);
  const response = await handleRequest(
    postRequest(SYNC_INGEST_PATH, body, headers),
    db,
  );
  return { status: response.status, json: await responseJson(response) };
}

Deno.test("isValidSmsHash accepts the real doc- and doc-manual- forms", () => {
  // SMS transaction: doc-<sha256 hex> (ledger_store.dart).
  assertTrue(
    isValidSmsHash(`doc-${"a1b2c3d4".repeat(8)}`),
    "doc-<64 hex> is accepted",
  );
  // Manual transaction: doc-manual-<16 hex>.
  assertTrue(
    isValidSmsHash("doc-manual-0123456789abcdef"),
    "doc-manual-<16 hex> is accepted",
  );
  // Older restored document ids still carry the doc- prefix.
  assertTrue(isValidSmsHash("doc-legacy_1"), "legacy doc- id is accepted");
});

Deno.test("isValidSmsHash rejects filter-injection shapes", () => {
  for (
    const bad of [
      "doc-abc,sms_hash.in.(doc-x)",
      "doc-abc)",
      "doc-abc(",
      'doc-abc"',
      "doc-abc'",
      "doc-abc def",
      "doc-abc/def",
      "doc-",
      "",
      "a1b2c3d4".repeat(8), // bare hex: not a real sms_hash
      "sms_hash.eq.doc-abc",
      null,
      42,
    ]
  ) {
    assertEquals(
      isValidSmsHash(bad),
      false,
      `${JSON.stringify(bad)} is rejected`,
    );
  }
});

Deno.test("ingest accepts doc- and doc-manual- transactions", async () => {
  const db = new FakeDb();
  const { status, json } = await ingest(db, [
    bankAccountEntry(),
    transactionEntry(uuid(10), `doc-${"ab".repeat(32)}`),
    transactionEntry(uuid(11), "doc-manual-0123456789abcdef"),
  ]);
  assertEquals(status, 200, "batch succeeds");
  assertEquals(json.applied, 3, "all three entries applied");
  assertEquals(json.skipped, 0, "nothing skipped");
  assertEquals(db.rows("transactions").length, 2, "both transactions stored");
});

Deno.test("ingest rejects an injection-shaped sms_hash and writes nothing", async () => {
  const db = new FakeDb();
  const { status } = await ingest(db, [
    bankAccountEntry(),
    transactionEntry(uuid(10), "doc-abc,sms_hash.in.(doc-x)"),
  ]);
  assertEquals(status, 400, "injection-shaped sms_hash is 400");
  assertEquals(db.rows("bank_accounts").length, 0, "nothing was written");
  assertEquals(db.rows("transactions").length, 0, "nothing was written");
});

Deno.test("ingest caps the entries count with an honest error", async () => {
  const db = new FakeDb();
  const entries = Array.from(
    { length: MAX_ENTRIES + 1 },
    (_, i) => transactionEntry(uuid(100 + i), `doc-${i}`),
  );
  const { status, json } = await ingest(db, entries);
  assertEquals(status, 400, "over-cap batch is 400");
  assertTrue(
    (json.errors as string[])[0].includes(`${MAX_ENTRIES}`),
    "error names the cap",
  );
  assertEquals(db.rows("transactions").length, 0, "nothing was written");
});

Deno.test("a retried transaction is skipped by id and by sms_hash, never duplicated", async () => {
  const db = new FakeDb();
  const hash = `doc-${"cd".repeat(32)}`;
  await ingest(db, [bankAccountEntry(), transactionEntry(uuid(10), hash)]);
  // Same entry retried (same id, same hash).
  const retry = await ingest(db, [transactionEntry(uuid(10), hash)]);
  assertEquals(retry.json.applied, 0, "retry applies nothing");
  assertEquals(retry.json.skipped, 1, "retry counts as skipped");
  // Same SMS under a new id (same hash).
  const rehashed = await ingest(db, [transactionEntry(uuid(11), hash)]);
  assertEquals(rehashed.json.skipped, 1, "same hash under a new id skips");
  // Same id under a different hash.
  const reided = await ingest(db, [
    transactionEntry(uuid(10), "doc-manual-0123456789abcdef"),
  ]);
  assertEquals(reided.json.skipped, 1, "same id under a new hash skips");
  assertEquals(db.rows("transactions").length, 1, "still one transaction");
});

Deno.test("duplicate entries inside one batch deduplicate honestly", async () => {
  const db = new FakeDb();
  const hash = `doc-${"ef".repeat(32)}`;
  const { status, json } = await ingest(db, [
    bankAccountEntry(),
    propertyEntry("first"),
    propertyEntry("second"),
    transactionEntry(uuid(10), hash),
    transactionEntry(uuid(11), hash),
  ]);
  assertEquals(status, 200, "batch succeeds");
  assertEquals(json.applied, 3, "account + property + one transaction");
  assertEquals(json.skipped, 2, "both duplicates counted skipped");
  assertEquals(
    (json.applied as number) + (json.skipped as number),
    5,
    "applied + skipped covers the batch",
  );
  assertEquals(
    db.rows("properties")[0].title,
    "second",
    "the later duplicate wins the upsert",
  );
});

Deno.test("fallback: a mid-batch failure reports the real applied/skipped counts", async () => {
  // Pre-migration server (no sync_ingest_apply RPC): the
  // sequential fallback keeps R-341 honest partial counts.
  const db = new FakeDb();
  db.ingestRpcMode = "missing";
  const existingHash = `doc-${"12".repeat(32)}`;
  await ingest(db, [
    bankAccountEntry(),
    transactionEntry(uuid(10), existingHash),
  ]);
  // Next batch: a property (applies), the existing transaction
  // (skips), a fresh transaction whose insert fails.
  db.failNext({
    table: "transactions",
    op: "upsert",
    message: "insert failed: relation transactions_pkey detail",
  });
  const { status, json } = await ingest(db, [
    propertyEntry("kept"),
    transactionEntry(uuid(10), existingHash),
    transactionEntry(uuid(11), "doc-manual-0123456789abcdef"),
  ]);
  assertEquals(status, 500, "insert failure is 500");
  assertEquals(json.applied, 1, "the property really applied");
  assertEquals(json.skipped, 1, "the existing transaction really skipped");
  assertNotIncludes(
    JSON.stringify(json),
    "transactions_pkey",
    "raw database error text never reaches the client",
  );
  assertEquals(db.rows("properties").length, 1, "partial write is real");

  // The client retries the same batch: everything confirms.
  const retry = await ingest(db, [
    propertyEntry("kept"),
    transactionEntry(uuid(10), existingHash),
    transactionEntry(uuid(11), "doc-manual-0123456789abcdef"),
  ]);
  assertEquals(retry.status, 200, "retry succeeds");
  assertEquals(
    (retry.json.applied as number) + (retry.json.skipped as number),
    3,
    "retry confirms the whole batch",
  );
  assertEquals(db.rows("transactions").length, 2, "no duplication on retry");
});

Deno.test("fallback: a bank-account upsert failure still reports earlier applied rows", async () => {
  const db = new FakeDb();
  db.ingestRpcMode = "missing";
  db.failNext({
    table: "bank_accounts",
    op: "upsert",
    message: "upsert failed: bank_accounts_balance_check",
  });
  const { status, json } = await ingest(db, [
    propertyEntry("kept"),
    bankAccountEntry(),
  ]);
  assertEquals(status, 500, "upsert failure is 500");
  assertEquals(json.applied, 1, "the property applied before the failure");
  assertNotIncludes(
    JSON.stringify(json),
    "balance_check",
    "raw database error text never reaches the client",
  );
});

Deno.test("ingest rejects a wrong-key proof and writes nothing", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({ entries: [bankAccountEntry()] });
  const headers = await proofHeaders(SYNC_INGEST_PATH, body, {
    keyHex: "33".repeat(32),
  });
  const response = await handleRequest(
    postRequest(SYNC_INGEST_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 401, "wrong-key proof is 401");
  assertEquals(db.rows("bank_accounts").length, 0, "nothing was written");
});

Deno.test("an oversize ingest body is rejected with 413", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({
    entries: [],
    padding: "x".repeat(1024 * 1024),
  });
  const headers = await pathlessHeaders(body);
  const response = await handleRequest(
    postRequest(SYNC_INGEST_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 413, "oversize body is 413");
  const json = await responseJson(response);
  assertEquals(json.applied, 0, "nothing applied");
});

// R-352 parity: reason metadata updates an existing transaction
// last-write-wins; older clients without metadata never clobber.
function metadataTransactionEntry(
  id: string,
  smsHash: string,
  reason: string,
  clock: string,
): Row {
  const entry = transactionEntry(id, smsHash);
  Object.assign(entry.payload as Row, {
    reason,
    reason_kind: "debtPaid",
    reason_person_name: "Ali",
    related_transaction_id: "",
    property_id: "",
    deal_id: "",
    due_id: "",
    is_own_transfer: false,
    rejected: false,
    source: "sms",
    description: "",
    metadata_updated_at: clock,
  });
  return entry;
}

Deno.test("reason metadata updates an existing transaction (R-352)", async () => {
  const db = new FakeDb();
  const hash = `doc-${"cd".repeat(32)}`;
  await ingest(db, [bankAccountEntry(), transactionEntry(uuid(10), hash)]);
  const update = await ingest(db, [
    metadataTransactionEntry(
      uuid(10),
      hash,
      "debt paid",
      "2026-12-14T10:00:00.000Z",
    ),
  ]);
  assertEquals(update.json.applied, 1, "metadata update applied");
  const row = db.rows("transactions")[0];
  assertEquals(row.reason, "debt paid", "reason stored");
  assertEquals(row.reason_person_name, "Ali", "person stored");
  assertEquals(row.amount_rial, 5000, "money columns untouched");

  // An older clock never overwrites.
  const stale = await ingest(db, [
    metadataTransactionEntry(
      uuid(10),
      hash,
      "stale",
      "2026-12-14T09:00:00.000Z",
    ),
  ]);
  assertEquals(stale.json.skipped, 1, "stale metadata skipped");
  assertEquals(
    db.rows("transactions")[0].reason,
    "debt paid",
    "newer reason kept",
  );

  // An older client payload without metadata never clobbers.
  const legacy = await ingest(db, [transactionEntry(uuid(10), hash)]);
  assertEquals(legacy.json.skipped, 1, "legacy re-send skipped");
  assertEquals(
    db.rows("transactions")[0].reason,
    "debt paid",
    "metadata survives legacy payload",
  );
});

Deno.test("reminder entries upsert and obligation direction promotes (R-352)", async () => {
  const db = new FakeDb();
  const reminder = {
    entity: "reminder",
    entity_id: uuid(20),
    payload: {
      id: uuid(20),
      title: "Call",
      due_date: "2026-12-20T00:00:00.000Z",
      done: false,
      created_at: "2026-12-14T00:00:00.000Z",
      updated_at: "2026-12-14T00:00:00.000Z",
    },
  };
  const obligation = {
    entity: "obligation",
    entity_id: uuid(21),
    payload: {
      id: uuid(21),
      kind: "debt",
      title: "Receivable",
      amount_rial: 1000,
      paid_rial: 0,
      due_date: "2026-12-20T00:00:00.000Z",
      person_name: "Reza",
      deal_id: null,
      status: "pending",
      // Interim marker form an older build sends.
      notes: "[paradise:receivable]\nnote",
      created_at: "2026-12-14T00:00:00.000Z",
      updated_at: "2026-12-14T00:00:00.000Z",
    },
  };
  const result = await ingest(db, [reminder, obligation]);
  assertEquals(result.status, 200, "batch accepted");
  assertEquals(db.rows("reminders").length, 1, "reminder stored");
  const row = db.rows("obligations")[0];
  assertEquals(row.direction, "receivable", "marker promoted to column");
  assertEquals(row.notes, "note", "marker stripped from notes");
});

// R-353: full bank identifiers.
const FULL_CARD = "6219861034567890";
const FULL_ACCOUNT = "0000012345";
const FULL_SHEBA = "IR123456789012345678901234";

function fullBankAccountEntry(overrides: Row = {}): Row {
  return {
    entity: "bank_account",
    entity_id: ACCOUNT_ID,
    payload: {
      id: ACCOUNT_ID,
      bank_name: "Tejarat",
      account_number_last4: "7890",
      balance_rial: 5000,
      holder_name: "",
      expiry: "1407/01",
      low_balance_threshold_rial: 1000,
      card_number: FULL_CARD,
      account_number: FULL_ACCOUNT,
      sheba: FULL_SHEBA,
      identifiers_updated_at: "2026-12-14T10:00:00.000Z",
      ...overrides,
    },
  };
}

Deno.test("full bank identifiers are stored (R-353)", async () => {
  const db = new FakeDb();
  const { status, json } = await ingest(db, [fullBankAccountEntry()]);
  assertEquals(status, 200, "batch accepted");
  assertEquals(json.applied, 1, "account applied");
  const row = db.rows("bank_accounts")[0];
  assertEquals(row.card_number, FULL_CARD, "full card stored");
  assertEquals(row.account_number, FULL_ACCOUNT, "full account stored");
  assertEquals(row.sheba, FULL_SHEBA, "full Sheba stored");
  assertEquals(row.account_number_last4, "7890", "last4 kept for old clients");
});

Deno.test("an older client never clobbers full identifiers (R-353)", async () => {
  const db = new FakeDb();
  await ingest(db, [fullBankAccountEntry()]);
  // The previous app version: no identifier, expiry or threshold
  // fields at all. It keeps syncing and preserves everything.
  const legacy = bankAccountEntry();
  (legacy.payload as Row).balance_rial = 9000;
  const { status } = await ingest(db, [legacy]);
  assertEquals(status, 200, "legacy payload accepted");
  let row = db.rows("bank_accounts")[0];
  assertEquals(row.balance_rial, 9000, "balance still updates");
  assertEquals(row.card_number, FULL_CARD, "full card preserved");
  assertEquals(row.account_number, FULL_ACCOUNT, "full account preserved");
  assertEquals(row.sheba, FULL_SHEBA, "full Sheba preserved");
  assertEquals(row.expiry, "1407/01", "expiry preserved");
  assertEquals(row.low_balance_threshold_rial, 1000, "threshold preserved");
  // A device that does not know the numbers yet sends empty
  // identifiers with a newer clock: still no clobber.
  await ingest(db, [
    fullBankAccountEntry({
      card_number: "",
      account_number: "",
      sheba: "",
      identifiers_updated_at: "2026-12-14T12:00:00.000Z",
    }),
  ]);
  row = db.rows("bank_accounts")[0];
  assertEquals(row.card_number, FULL_CARD, "empty card does not clobber");
  assertEquals(row.sheba, FULL_SHEBA, "empty Sheba does not clobber");
});

Deno.test("invalid identifier formats are rejected and write nothing (R-353)", async () => {
  for (
    const overrides of [
      { card_number: "7890" }, // a tail is not a full card number
      { card_number: "6219-8610-3456-7890" }, // separators not canonical
      { account_number: "1234a" },
      { sheba: "IR1234" },
      { sheba: "ir123456789012345678901234" },
      { identifiers_updated_at: "not-a-date" },
    ]
  ) {
    const db = new FakeDb();
    const { status, json } = await ingest(db, [
      fullBankAccountEntry(overrides),
    ]);
    assertEquals(status, 400, "invalid identifier rejected");
    assertEquals(db.rows("bank_accounts").length, 0, "nothing written");
    const errors = (json.errors as string[]).join(" ");
    assertNotIncludes(errors, FULL_CARD, "error never echoes the number");
  }
});

Deno.test("identifier merge: newer correction wins, stale does not (R-353)", () => {
  const stored = {
    id: ACCOUNT_ID,
    card_number: FULL_CARD,
    account_number: FULL_ACCOUNT,
    sheba: FULL_SHEBA,
    identifiers_updated_at: "2026-12-14T10:00:00.000Z",
    expiry: "1407/01",
    low_balance_threshold_rial: 1000,
    account_number_last4: "7890",
  };
  const corrected = mergeBankAccountRow(
    {
      id: ACCOUNT_ID,
      card_number: "6037991123456789",
      account_number: "",
      sheba: "",
      identifiers_updated_at: "2026-12-14T11:00:00.000Z",
    },
    stored,
  );
  assertEquals(corrected.card_number, "6037991123456789", "correction lands");
  assertEquals(corrected.account_number, FULL_ACCOUNT, "empty keeps stored");
  assertEquals(corrected.account_number_last4, "6789", "last4 re-derived");
  const stale = mergeBankAccountRow(
    {
      id: ACCOUNT_ID,
      card_number: "6037991123456789",
      account_number: "",
      sheba: "",
      identifiers_updated_at: "2026-12-14T09:00:00.000Z",
    },
    stored,
  );
  assertEquals(stale.card_number, FULL_CARD, "stale value does not resurrect");
});

Deno.test("empty holder/expiry and null threshold never wipe stored values (audit F-02)", async () => {
  const db = new FakeDb();
  await ingest(db, [
    fullBankAccountEntry({ holder_name: "Holder Name" }),
  ]);
  let row = db.rows("bank_accounts")[0];
  assertEquals(row.holder_name, "Holder Name", "holder stored");
  assertEquals(row.expiry, "1407/01", "expiry stored");
  assertEquals(row.low_balance_threshold_rial, 1000, "threshold stored");
  // A v1.9.12 client whose SMS balance refresh wiped the three
  // fields locally uploads exactly this shape; the stored values
  // must survive it.
  await ingest(db, [
    fullBankAccountEntry({
      holder_name: "",
      expiry: "",
      low_balance_threshold_rial: null,
      balance_rial: 7000,
    }),
  ]);
  row = db.rows("bank_accounts")[0];
  assertEquals(row.balance_rial, 7000, "balance still updates");
  assertEquals(row.holder_name, "Holder Name", "empty holder kept stored");
  assertEquals(row.expiry, "1407/01", "empty expiry kept stored");
  assertEquals(
    row.low_balance_threshold_rial,
    1000,
    "null threshold kept stored",
  );
  // A non-empty incoming value always lands (a real edit).
  await ingest(db, [
    fullBankAccountEntry({
      holder_name: "New Holder",
      expiry: "1408/02",
      low_balance_threshold_rial: 2000,
    }),
  ]);
  row = db.rows("bank_accounts")[0];
  assertEquals(row.holder_name, "New Holder", "holder edit lands");
  assertEquals(row.expiry, "1408/02", "expiry edit lands");
  assertEquals(row.low_balance_threshold_rial, 2000, "threshold edit lands");
  // A brand-new row with empty values stays empty (nothing stored
  // to preserve, no invented defaults).
  const fresh = mergeBankAccountRow(
    {
      id: ACCOUNT_ID,
      holder_name: "",
      expiry: "",
      low_balance_threshold_rial: null,
    },
    undefined,
  );
  assertEquals(fresh.holder_name, "", "new row holder stays empty");
  assertEquals(fresh.expiry, "", "new row expiry stays empty");
  assertEquals(
    fresh.low_balance_threshold_rial,
    null,
    "new row threshold stays null",
  );
});

Deno.test("atomic apply: a mid-batch failure applies NOTHING (R-357)", async () => {
  const db = new FakeDb();
  await ingest(db, [bankAccountEntry()]);
  db.failNext({
    rpc: "sync_ingest_apply",
    message: "apply failed: transactions_pkey detail",
  });
  const { status, json } = await ingest(db, [
    propertyEntry("must not land"),
    transactionEntry(uuid(20), "doc-manual-0123456789abcdef"),
  ]);
  assertEquals(status, 500, "atomic failure is 500");
  assertEquals(json.applied, 0, "all-or-nothing: nothing applied");
  assertEquals(db.rows("properties").length, 0, "property rolled back");
  assertEquals(db.rows("transactions").length, 0, "transaction rolled back");
  assertNotIncludes(
    JSON.stringify(json),
    "transactions_pkey",
    "raw database error text never reaches the client",
  );
  // The client retries the whole batch: it lands exactly once.
  const retry = await ingest(db, [
    propertyEntry("must not land"),
    transactionEntry(uuid(20), "doc-manual-0123456789abcdef"),
  ]);
  assertEquals(retry.status, 200, "retry succeeds");
  assertEquals(retry.json.applied, 2, "both entries applied on retry");
  assertEquals(db.rows("properties").length, 1, "property landed once");
  assertEquals(db.rows("transactions").length, 1, "transaction landed once");
});

Deno.test("atomic apply stamps server_updated_at and returns server_time (R-357)", async () => {
  const db = new FakeDb();
  const before = Date.now();
  const { status, json } = await ingest(db, [
    bankAccountEntry(),
    propertyEntry("stamped"),
    transactionEntry(uuid(21), "doc-manual-0123456789abcde0"),
  ]);
  assertEquals(status, 200, "batch applies");
  assertEquals(json.applied, 3, "all three applied");
  const serverTime = Date.parse(json.server_time as string);
  assertTrue(
    serverTime >= before && serverTime <= Date.now(),
    "server_time is the server clock",
  );
  for (const table of ["bank_accounts", "properties", "transactions"]) {
    const row = db.rows(table)[0];
    assertEquals(
      row.server_updated_at,
      json.server_time,
      `${table} row carries the server stamp`,
    );
  }
});

Deno.test("a future updated_at is clamped to server time (R-357)", async () => {
  const db = new FakeDb();
  const entry = propertyEntry("skewed");
  (entry.payload as Row).updated_at = "2999-01-01T00:00:00.000Z";
  const { status, json } = await ingest(db, [entry]);
  assertEquals(status, 200, "skewed entry still applies");
  const row = db.rows("properties")[0];
  assertEquals(
    row.updated_at,
    json.server_time,
    "future conflict timestamp clamped to server time",
  );
});

Deno.test("clampFutureTimestamp only clamps beyond the skew window", () => {
  const now = Date.parse("2026-12-15T00:00:00.000Z");
  assertEquals(
    clampFutureTimestamp("2026-12-14T00:00:00.000Z", now),
    "2026-12-14T00:00:00.000Z",
    "past timestamps pass through",
  );
  assertEquals(
    clampFutureTimestamp("2026-12-15T00:04:00.000Z", now),
    "2026-12-15T00:04:00.000Z",
    "inside the 300s window passes through",
  );
  assertEquals(
    clampFutureTimestamp("2026-12-16T00:00:00.000Z", now),
    "2026-12-15T00:00:00.000Z",
    "a day ahead clamps to server time",
  );
});

Deno.test("isMissingRpcError recognises only the missing-RPC shapes", () => {
  assertTrue(isMissingRpcError({ code: "PGRST202" }), "PostgREST missing");
  assertTrue(isMissingRpcError({ code: "42883" }), "Postgres missing");
  assertTrue(
    !isMissingRpcError({ code: "23505", message: "duplicate key" }),
    "a real failure is not a missing RPC",
  );
  assertTrue(!isMissingRpcError(null), "null is not a missing RPC");
});

Deno.test("path-bound proof is accepted by sync-ingest (R-357 transition)", async () => {
  const db = new FakeDb();
  const body = JSON.stringify({ entries: [bankAccountEntry()] });
  const headers = await proofHeaders(SYNC_INGEST_PATH, body);
  const response = await handleRequest(
    postRequest(SYNC_INGEST_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 200, "new client form applies");
  assertEquals(db.rows("bank_accounts").length, 1, "row landed");
});
