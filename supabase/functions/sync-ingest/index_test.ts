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

Deno.test("isMissingRpcError recognises only the exact missing-RPC shapes (F-23)", () => {
  assertTrue(
    isMissingRpcError({
      code: "PGRST202",
      message: "Could not find the function " +
        "public.sync_ingest_apply(p_plan) in the schema cache",
    }),
    "PostgREST missing sync_ingest_apply",
  );
  assertTrue(
    isMissingRpcError({
      code: "42883",
      message: "function public.sync_ingest_apply(jsonb) does not exist",
    }),
    "Postgres missing sync_ingest_apply",
  );
  // A 42883 raised INSIDE the RPC for another function, and
  // schema-cache drift for another object, must not downgrade
  // the batch to sequential writes.
  assertTrue(
    !isMissingRpcError({
      code: "42883",
      message: "function public.some_helper(text) does not exist",
    }),
    "42883 for another function is a real failure",
  );
  assertTrue(
    !isMissingRpcError({ code: "42883", message: "undefined function" }),
    "bare 42883 is not enough",
  );
  assertTrue(
    !isMissingRpcError({
      code: "PGRST202",
      message: "Could not find the table 'public.properties' " +
        "in the schema cache",
    }),
    "schema-cache drift for another object is a real failure",
  );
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

// --- Audit batch 4: F-10 LWW, F-22 TOCTOU/order, F-23
// fallback, F-25 validation -----------------------------------

function propertyAt(title: string, updatedAt: string): Row {
  const entry = propertyEntry(title);
  (entry.payload as Row).updated_at = updatedAt;
  return entry;
}

Deno.test("LWW: a stale upload never clobbers a newer row or re-stamps it (F-10)", async () => {
  const db = new FakeDb();
  await ingest(db, [propertyAt("newer", "2026-12-14T12:00:00.000Z")]);
  const stampBefore = db.rows("properties")[0].server_updated_at;
  const stale = await ingest(db, [
    propertyAt("stale", "2026-12-14T10:00:00.000Z"),
  ]);
  assertEquals(stale.status, 200, "stale batch is not an error");
  assertEquals(stale.json.applied, 0, "stale row not applied");
  assertEquals(stale.json.skipped, 1, "stale row counted skipped");
  const row = db.rows("properties")[0];
  assertEquals(row.title, "newer", "newer row kept");
  assertEquals(
    row.server_updated_at,
    stampBefore,
    "stale upload does not pose as newest",
  );
  // Reverse order: newer arriving after older applies.
  const newer = await ingest(db, [
    propertyAt("newest", "2026-12-14T13:00:00.000Z"),
  ]);
  assertEquals(newer.json.applied, 1, "newer row applies");
  assertEquals(db.rows("properties")[0].title, "newest", "newest kept");
  // Equal clock with changed content applies (same-ms edit);
  // an identical re-send is skipped and not re-stamped.
  const equal = await ingest(db, [
    propertyAt("equal-clock edit", "2026-12-14T13:00:00.000Z"),
  ]);
  assertEquals(equal.json.applied, 1, "equal-clock edit applies");
  const stampAfterEdit = db.rows("properties")[0].server_updated_at;
  const identical = await ingest(db, [
    propertyAt("equal-clock edit", "2026-12-14T13:00:00.000Z"),
  ]);
  assertEquals(identical.json.applied, 0, "identical re-send skipped");
  assertEquals(identical.json.skipped, 1, "identical counted skipped");
  assertEquals(
    db.rows("properties")[0].server_updated_at,
    stampAfterEdit,
    "identical re-send does not re-stamp",
  );
});

function journalEntry(dealId: string | null, createdAt: string): Row {
  return {
    entity: "journal_entry",
    entity_id: uuid(30),
    payload: {
      id: uuid(30),
      date: "2026-12-14T00:00:00.000Z",
      description: "entry",
      kind: "income",
      lines: [
        { account: "cash", debitRial: 1000, creditRial: 0 },
        { account: "sales", debitRial: 0, creditRial: 1000 },
      ],
      deal_id: dealId,
      created_at: createdAt,
    },
  };
}

function trashEntry(reason: string, deletedAt: string): Row {
  return {
    entity: "trash_record",
    entity_id: uuid(31),
    payload: {
      id: uuid(31),
      kind: "property",
      entity_id: "prop-1",
      data: { id: "prop-1", title: "gone" },
      deleted_at: deletedAt,
      reason,
    },
  };
}

Deno.test("LWW: journal and trash rows carry stamps and reject stale copies (F-10)", async () => {
  const db = new FakeDb();
  const first = await ingest(db, [
    journalEntry(null, "2026-12-14T10:00:00.000Z"),
    trashEntry("first", "2026-12-14T10:00:00.000Z"),
  ]);
  assertEquals(first.json.applied, 2, "journal + trash applied");
  assertTrue(
    typeof db.rows("journal_entries")[0].server_updated_at === "string",
    "journal row stamped",
  );
  assertTrue(
    typeof db.rows("phase5_trash")[0].server_updated_at === "string",
    "trash row stamped",
  );
  // Older copies never rewrite them.
  const stale = await ingest(db, [
    journalEntry(null, "2026-12-13T10:00:00.000Z"),
    trashEntry("stale", "2026-12-13T10:00:00.000Z"),
  ]);
  assertEquals(stale.json.applied, 0, "stale journal/trash skipped");
  assertEquals(stale.json.skipped, 2, "both counted skipped");
  assertEquals(db.rows("phase5_trash")[0].reason, "first", "trash kept");
  // Equal clock applies: journal deal-link clearing carries
  // the same created_at and must propagate.
  const cleared = await ingest(db, [
    journalEntry(null, "2026-12-14T10:00:00.000Z"),
  ]);
  assertEquals(cleared.json.skipped, 1, "identical journal skipped");
});

Deno.test("identifier merge: stale longer number cannot resurrect, newer shorter correction wins (F-10)", () => {
  const stored = {
    id: ACCOUNT_ID,
    bank_name: "Tejarat",
    balance_rial: 5000,
    card_number: "60379911", // deliberate shorter correction
    account_number: FULL_ACCOUNT,
    sheba: FULL_SHEBA,
    identifiers_updated_at: "2026-12-14T12:00:00.000Z",
    holder_name: "New Holder",
    expiry: "1407/01",
    low_balance_threshold_rial: 1000,
    account_number_last4: "9911",
  };
  const staleLonger = mergeBankAccountRow(
    {
      id: ACCOUNT_ID,
      bank_name: "Old Bank",
      balance_rial: 1,
      card_number: FULL_CARD, // longer, but older clock
      account_number: "",
      sheba: "",
      identifiers_updated_at: "2026-12-14T10:00:00.000Z",
      holder_name: "Old Holder",
      expiry: "1400/01",
      low_balance_threshold_rial: 5,
    },
    stored,
  );
  assertEquals(
    staleLonger.card_number,
    "60379911",
    "stale longer identifier does not resurrect",
  );
  assertEquals(staleLonger.holder_name, "New Holder", "stale holder kept out");
  assertEquals(staleLonger.bank_name, "Tejarat", "stale bank name kept out");
  assertEquals(
    staleLonger.low_balance_threshold_rial,
    1000,
    "stale threshold kept out",
  );
  const correction = mergeBankAccountRow(
    {
      id: ACCOUNT_ID,
      bank_name: "Tejarat",
      balance_rial: 5000,
      card_number: "50222910",
      account_number: "",
      sheba: "",
      identifiers_updated_at: "2026-12-14T13:00:00.000Z",
      holder_name: "",
      expiry: "",
      low_balance_threshold_rial: null,
    },
    stored,
  );
  assertEquals(
    correction.card_number,
    "50222910",
    "newer correction wins even when shorter",
  );
  assertEquals(correction.holder_name, "New Holder", "empty never clobbers");
});

Deno.test("bank balance follows balance_updated_at; clockless v1.9.12 balance still applies (F-10)", async () => {
  const db = new FakeDb();
  await ingest(db, [
    fullBankAccountEntry({
      balance_rial: 9000,
      balance_updated_at: "2026-12-14T12:00:00.000Z",
    }),
  ]);
  // A stale retry carrying an older balance-as-of clock.
  await ingest(db, [
    fullBankAccountEntry({
      balance_rial: 1000,
      balance_updated_at: "2026-12-14T10:00:00.000Z",
    }),
  ]);
  assertEquals(
    db.rows("bank_accounts")[0].balance_rial,
    9000,
    "older balance kept out",
  );
  // v1.9.12 payload: no balance clock at all — applies.
  const legacy = fullBankAccountEntry({ balance_rial: 9500 });
  delete (legacy.payload as Row).balance_updated_at;
  await ingest(db, [legacy]);
  assertEquals(
    db.rows("bank_accounts")[0].balance_rial,
    9500,
    "clockless balance applies (transition compat)",
  );
  assertEquals(
    db.rows("bank_accounts")[0].balance_updated_at,
    "2026-12-14T12:00:00.000Z",
    "stored balance clock never moves backwards",
  );
});

function deleteEntry(table: string, id: string): Row {
  return { entity: "delete", entity_id: id, payload: { table, id } };
}

Deno.test("in-batch order: last entry for a row wins (F-12/F-22)", async () => {
  const db = new FakeDb();
  await ingest(db, [propertyAt("original", "2026-12-14T10:00:00.000Z")]);
  // Delete then restore (upsert) in one batch: ends present.
  const restored = await ingest(db, [
    deleteEntry("properties", PROPERTY_ID),
    propertyAt("restored", "2026-12-14T11:00:00.000Z"),
  ]);
  assertEquals(restored.json.applied, 1, "only the last entry applies");
  assertEquals(restored.json.skipped, 1, "superseded delete skipped");
  assertEquals(db.rows("properties").length, 1, "restored row present");
  assertEquals(db.rows("properties")[0].title, "restored", "restore landed");
  // Upsert then delete: ends deleted.
  const deleted = await ingest(db, [
    propertyAt("about to go", "2026-12-14T12:00:00.000Z"),
    deleteEntry("properties", PROPERTY_ID),
  ]);
  assertEquals(deleted.json.applied, 1, "only the delete applies");
  assertEquals(deleted.json.skipped, 1, "superseded upsert skipped");
  assertEquals(db.rows("properties").length, 0, "row deleted");
});

Deno.test("concurrent write between pre-read and RPC loses to the in-transaction decision (F-22)", async () => {
  const db = new FakeDb();
  await ingest(db, [propertyAt("base", "2026-12-14T10:00:00.000Z")]);
  // While this batch is in flight, a newer edit lands. The
  // edge pre-filter saw only "base"; the RPC must still keep
  // the concurrent newer row over this older-clock upload.
  db.beforeIngestApply = (fake) => {
    const row = fake.tableRows("properties")[0];
    row.title = "concurrent newer";
    row.updated_at = "2026-12-14T13:00:00.000Z";
  };
  const result = await ingest(db, [
    propertyAt("older clock", "2026-12-14T12:00:00.000Z"),
  ]);
  assertEquals(result.json.applied, 0, "older clock skipped by RPC LWW");
  assertEquals(result.json.skipped, 1, "counted skipped");
  assertEquals(
    db.rows("properties")[0].title,
    "concurrent newer",
    "concurrent newer edit kept",
  );
});

Deno.test("metadata compare-and-swap: older clock applying second loses (F-22)", async () => {
  const db = new FakeDb();
  const hash = `doc-${"ab".repeat(32)}`;
  await ingest(db, [bankAccountEntry(), transactionEntry(uuid(10), hash)]);
  await ingest(db, [
    metadataTransactionEntry(
      uuid(10),
      hash,
      "base reason",
      "2026-12-14T10:00:00.000Z",
    ),
  ]);
  db.beforeIngestApply = (fake) => {
    const row = fake.tableRows("transactions")[0];
    row.reason = "concurrent newer";
    row.metadata_updated_at = "2026-12-14T13:00:00.000Z";
  };
  const result = await ingest(db, [
    metadataTransactionEntry(
      uuid(10),
      hash,
      "older clock",
      "2026-12-14T12:00:00.000Z",
    ),
  ]);
  assertEquals(result.json.applied, 0, "CAS loser not applied");
  assertEquals(result.json.skipped, 1, "CAS loser counted skipped");
  assertEquals(
    db.rows("transactions")[0].reason,
    "concurrent newer",
    "newer metadata kept",
  );
});

Deno.test("fallback reports fallback_used and keeps server stamps when columns exist (F-23)", async () => {
  const db = new FakeDb();
  db.ingestRpcMode = "missing";
  const { status, json } = await ingest(db, [propertyEntry("fallback")]);
  assertEquals(status, 200, "fallback applies");
  assertEquals(json.fallback_used, true, "fallback is signalled");
  assertTrue(
    typeof db.rows("properties")[0].server_updated_at === "string",
    "server stamp written, not stripped silently",
  );
});

Deno.test("fallback strips stamps only when the column is proven missing (F-23)", async () => {
  const db = new FakeDb();
  db.ingestRpcMode = "missing";
  db.missingStampColumns = true;
  const { status, json } = await ingest(db, [
    bankAccountEntry(),
    propertyEntry("pre-migration"),
  ]);
  assertEquals(status, 200, "pre-migration fallback still applies");
  assertEquals(json.fallback_used, true, "fallback is signalled");
  assertEquals(
    db.rows("properties")[0].server_updated_at,
    undefined,
    "stamp stripped only after 42703 proved it missing",
  );
});

Deno.test("a 42883 from inside the RPC is a failure, not a fallback (F-23)", async () => {
  const db = new FakeDb();
  db.failNext({
    rpc: "sync_ingest_apply",
    code: "42883",
    message: "function public.some_helper(text) does not exist",
  });
  const { status, json } = await ingest(db, [propertyEntry("must not land")]);
  assertEquals(status, 500, "inner 42883 is a real failure");
  assertEquals(json.applied, 0, "nothing applied");
  assertEquals(db.rows("properties").length, 0, "no sequential downgrade");
});

Deno.test("poison entries are a clean 400 and write nothing (F-25)", async () => {
  const cases: Array<[string, () => Row]> = [
    ["non-string notes", () => {
      const entry = {
        entity: "obligation",
        entity_id: uuid(40),
        payload: {
          id: uuid(40),
          kind: "debt",
          title: "x",
          amount_rial: 1000,
          paid_rial: 0,
          due_date: "2026-12-20T00:00:00.000Z",
          person_name: "",
          deal_id: null,
          status: "pending",
          notes: 42,
          created_at: "2026-12-14T00:00:00.000Z",
          updated_at: "2026-12-14T00:00:00.000Z",
        },
      };
      return entry;
    }],
    ["bigint-overflow amount", () => {
      const entry = transactionEntry(uuid(41), `doc-${"cd".repeat(32)}`);
      (entry.payload as Row).amount_rial = 1e30;
      return entry;
    }],
    ["sign/direction mismatch", () => {
      const entry = transactionEntry(uuid(42), `doc-${"ef".repeat(32)}`);
      (entry.payload as Row).direction = "out";
      return entry;
    }],
    ["latitude out of range", () => {
      const entry = propertyEntry("bad lat");
      (entry.payload as Row).latitude = 999;
      return entry;
    }],
    ["photo ref with scheme", () => {
      const entry = propertyEntry("bad photo");
      (entry.payload as Row).photo_urls = ["javascript:alert(1)"];
      return entry;
    }],
    ["oversize text", () => {
      const entry = propertyEntry("x".repeat(30_000));
      return entry;
    }],
    ["entity_id mismatch", () => {
      const entry = propertyEntry("mismatch");
      entry.entity_id = uuid(99);
      return entry;
    }],
    ["non-ISO date", () => {
      const entry = propertyEntry("bad date");
      (entry.payload as Row).updated_at = "Dec 15 2026";
      return entry;
    }],
    ["overflow day date", () => {
      const entry = propertyEntry("feb 30");
      (entry.payload as Row).updated_at = "2026-02-30T00:00:00.000Z";
      return entry;
    }],
  ];
  for (const [name, make] of cases) {
    const db = new FakeDb();
    const { status } = await ingest(db, [make()]);
    assertEquals(status, 400, `${name} is 400`);
    assertEquals(db.rows("properties").length, 0, `${name} wrote nothing`);
    assertEquals(db.rows("transactions").length, 0, `${name} wrote nothing`);
    assertEquals(db.rows("obligations").length, 0, `${name} wrote nothing`);
  }
  // Infinity via 1e999 in the raw JSON body.
  const db = new FakeDb();
  const body = JSON.stringify({ entries: [bankAccountEntry()] })
    .replace('"balance_rial":1000', '"balance_rial":1e999');
  const headers = await pathlessHeaders(body);
  const response = await handleRequest(
    postRequest(SYNC_INGEST_PATH, body, headers),
    db,
  );
  assertEquals(response.status, 400, "Infinity balance is 400");
  assertEquals(db.rows("bank_accounts").length, 0, "nothing written");
});

Deno.test("UUID case is normalised: upper/lower duplicates deduplicate (F-25)", async () => {
  const db = new FakeDb();
  const lower = propertyAt("lower", "2026-12-14T10:00:00.000Z");
  const upper = propertyAt("upper", "2026-12-14T11:00:00.000Z");
  upper.entity_id = PROPERTY_ID.toUpperCase();
  (upper.payload as Row).id = PROPERTY_ID.toUpperCase();
  const { status, json } = await ingest(db, [lower, upper]);
  assertEquals(status, 200, "mixed-case batch applies");
  assertEquals(
    (json.applied as number) + (json.skipped as number),
    2,
    "both entries accounted",
  );
  assertEquals(db.rows("properties").length, 1, "one row, not two");
  assertEquals(db.rows("properties")[0].id, PROPERTY_ID, "id lowercased");
  assertEquals(db.rows("properties")[0].title, "upper", "last entry wins");
});

Deno.test("details clock: deliberate clear propagates, clockless wipe does not (F-17)", async () => {
  const db = new FakeDb();
  await ingest(db, [
    fullBankAccountEntry({
      holder_name: "Holder",
      details_updated_at: "2026-12-14T10:00:00.000Z",
      account_clue: "1234567890",
      ledger_account_id: "ledger-1",
      last_sms_at: "2026-12-14T09:00:00.000Z",
    }),
  ]);
  assertEquals(
    db.rows("bank_accounts")[0].account_clue,
    "1234567890",
    "batch5",
  );
  // Deliberate clear with a newer details clock.
  await ingest(db, [
    fullBankAccountEntry({
      holder_name: "",
      expiry: "",
      low_balance_threshold_rial: null,
      card_number: "",
      identifiers_updated_at: "2026-12-14T12:00:00.000Z",
      details_updated_at: "2026-12-14T12:00:00.000Z",
      account_clue: "1234567890",
      ledger_account_id: "ledger-1",
    }),
  ]);
  const cleared = db.rows("bank_accounts")[0];
  assertEquals(cleared.holder_name, "", "holder clear propagated");
  assertEquals(cleared.expiry, "", "expiry clear propagated");
  assertEquals(
    cleared.low_balance_threshold_rial,
    null,
    "threshold clear propagated",
  );
  assertEquals(cleared.card_number, "", "card clear propagated");
  // A clockless v1.9.12 wipe-shaped upload cannot clear the
  // values a current client then sets.
  await ingest(db, [
    fullBankAccountEntry({
      holder_name: "Holder Again",
      details_updated_at: "2026-12-14T13:00:00.000Z",
      identifiers_updated_at: "2026-12-14T13:00:00.000Z",
    }),
  ]);
  const legacy = fullBankAccountEntry({
    holder_name: "",
    expiry: "",
    low_balance_threshold_rial: null,
    card_number: "",
    identifiers_updated_at: "2026-12-14T14:00:00.000Z",
  });
  await ingest(db, [legacy]);
  assertEquals(
    db.rows("bank_accounts")[0].holder_name,
    "Holder Again",
    "clockless empty never clobbers",
  );
});

Deno.test("negative balance and zero opening document sync (F-13/F-17)", async () => {
  const db = new FakeDb();
  const account = await ingest(db, [
    fullBankAccountEntry({ balance_rial: -5000 }),
  ]);
  assertEquals(account.status, 200, "negative balance accepted");
  assertEquals(db.rows("bank_accounts")[0].balance_rial, -5000, "batch5");
  const opening = transactionEntry(uuid(40), "doc-open-acc-1");
  (opening.payload as Row).kind = "opening";
  (opening.payload as Row).amount_rial = 0;
  (opening.payload as Row).direction = "in";
  const result = await ingest(db, [opening]);
  assertEquals(result.status, 200, "zero opening accepted");
  assertEquals(db.rows("transactions")[0].kind, "opening", "batch5");
  // A zero transaction is still poison.
  const zeroTx = transactionEntry(uuid(41), "doc-zero");
  (zeroTx.payload as Row).amount_rial = 0;
  const rejected = await ingest(db, [zeroTx]);
  assertEquals(rejected.status, 400, "zero transaction rejected");
});

Deno.test("journal updated_at clock: deal-link clear wins, stale loses (F-12)", async () => {
  const db = new FakeDb();
  const created = journalEntry(null, "2026-12-14T10:00:00.000Z");
  (created.payload as Row).deal_id = null;
  (created.payload as Row).updated_at = "2026-12-14T10:00:00.000Z";
  await ingest(db, [created]);
  const cleared = journalEntry(null, "2026-12-14T10:00:00.000Z");
  (cleared.payload as Row).description = "cleared";
  (cleared.payload as Row).updated_at = "2026-12-14T12:00:00.000Z";
  const applied = await ingest(db, [cleared]);
  assertEquals(applied.json.applied, 1, "newer journal edit applied");
  assertEquals(db.rows("journal_entries")[0].description, "cleared", "batch5");
  const stale = journalEntry(null, "2026-12-14T10:00:00.000Z");
  (stale.payload as Row).description = "stale";
  (stale.payload as Row).updated_at = "2026-12-14T11:00:00.000Z";
  const skipped = await ingest(db, [stale]);
  assertEquals(skipped.json.applied, 0, "stale journal edit skipped");
  assertEquals(db.rows("journal_entries")[0].description, "cleared", "batch5");
});

// Batch 6 (F-19/F-28): person identity + needs-reason stamp.
Deno.test("person id and reason stamp store; null stamp never erases", async () => {
  const db = new FakeDb();
  const hash = `doc-${"ef".repeat(32)}`;
  await ingest(db, [bankAccountEntry(), transactionEntry(uuid(30), hash)]);
  const stamped = metadataTransactionEntry(
    uuid(30),
    hash,
    "pending",
    "2026-12-15T10:00:00.000Z",
  );
  Object.assign(stamped.payload as Row, {
    reason_person_id: "person-abc",
    reason_requested: true,
  });
  const first = await ingest(db, [stamped]);
  assertEquals(first.status, 200, "stamped metadata accepted");
  let row = db.rows("transactions")[0];
  assertEquals(row.reason_person_id, "person-abc", "person id stored");
  assertEquals(row.reason_requested, true, "stamp stored");

  // A legacy/unknown null stamp with a newer clock must not
  // erase the stored stamp.
  const nullStamp = metadataTransactionEntry(
    uuid(30),
    hash,
    "edited",
    "2026-12-15T11:00:00.000Z",
  );
  Object.assign(nullStamp.payload as Row, {
    reason_person_id: "person-abc",
    reason_requested: null,
  });
  await ingest(db, [nullStamp]);
  row = db.rows("transactions")[0];
  assertEquals(row.reason, "edited", "newer metadata applied");
  assertEquals(row.reason_requested, true, "stamp survives null");

  // A non-boolean stamp is poison and rejected.
  const bad = metadataTransactionEntry(
    uuid(30),
    hash,
    "bad",
    "2026-12-15T12:00:00.000Z",
  );
  Object.assign(bad.payload as Row, { reason_requested: "yes" });
  const rejected = await ingest(db, [bad]);
  assertEquals(rejected.status, 400, "bad stamp rejected");
});

Deno.test("obligation person/property/source links validate (F-28)", async () => {
  const db = new FakeDb();
  const obligation = {
    entity: "obligation",
    entity_id: uuid(31),
    payload: {
      id: uuid(31),
      kind: "debt",
      title: "Next rent",
      amount_rial: 1000,
      paid_rial: 0,
      due_date: "2026-12-20T00:00:00.000Z",
      person_name: "Tenant",
      person_id: "person-abc",
      deal_id: null,
      property_id: null,
      source_transaction_id: `doc-${"ab".repeat(32)}`,
      status: "pending",
      notes: "",
      direction: "receivable",
      created_at: "2026-12-15T00:00:00.000Z",
      updated_at: "2026-12-15T00:00:00.000Z",
    },
  };
  const result = await ingest(db, [obligation]);
  assertEquals(result.status, 200, "linked obligation accepted");
  const row = db.rows("obligations")[0];
  assertEquals(row.person_id, "person-abc", "person id stored");
  assertEquals(
    row.source_transaction_id,
    `doc-${"ab".repeat(32)}`,
    "source transaction stored",
  );
});

Deno.test("ingest is refused with 409 during a wipe (F-24)", async () => {
  const db = new FakeDb();
  db.seed("wipe_operations", [{
    id: "op-wipe",
    device_id: "device",
    state: "database_done",
    updated_at: new Date().toISOString(),
  }]);
  const { status, json } = await ingest(db, [bankAccountEntry()]);
  assertEquals(status, 409, "wipe guard refuses the batch");
  assertEquals(json.applied, 0, "nothing applied");
  assertEquals(db.rows("bank_accounts").length, 0, "no row landed");
});

Deno.test("photo shrink deletes the orphaned object (F-27/F-30)", async () => {
  const db = new FakeDb();
  const ref = `property-photos/${PROPERTY_ID}/${uuid(77)}.jpg`;
  const objectPath = `${PROPERTY_ID}/${uuid(77)}.jpg`;
  db.seed("properties", [{
    id: PROPERTY_ID,
    photo_urls: [ref],
    updated_at: "2026-12-12T00:00:00.000Z",
  }]);
  db.storageObjects.add(objectPath);
  const entry = propertyEntry("shrunk");
  (entry.payload as Row).photo_urls = [];
  const { status } = await ingest(db, [entry]);
  assertEquals(status, 200, "ingest succeeds");
  assertTrue(!db.storageObjects.has(objectPath), "orphan object deleted");
});

Deno.test("property delete keeps objects for trash restore (F-27)", async () => {
  const db = new FakeDb();
  const ref = `property-photos/${PROPERTY_ID}/${uuid(78)}.jpg`;
  const objectPath = `${PROPERTY_ID}/${uuid(78)}.jpg`;
  db.seed("properties", [{
    id: PROPERTY_ID,
    photo_urls: [ref],
    updated_at: "2026-12-12T00:00:00.000Z",
  }]);
  db.storageObjects.add(objectPath);
  const { status } = await ingest(db, [{
    entity: "delete",
    entity_id: PROPERTY_ID,
    payload: { table: "properties", id: PROPERTY_ID },
  }]);
  assertEquals(status, 200, "delete succeeds");
  assertTrue(
    db.storageObjects.has(objectPath),
    "object kept while trash restore is possible",
  );
});

Deno.test("trash purge deletes the property objects (F-27)", async () => {
  const db = new FakeDb();
  const trashId = uuid(79);
  const ref = `property-photos/${PROPERTY_ID}/${uuid(80)}.jpg`;
  const objectPath = `${PROPERTY_ID}/${uuid(80)}.jpg`;
  db.seed("phase5_trash", [{
    id: trashId,
    kind: "property",
    entity_id: "prop-1",
    data: { photoUrls: [ref] },
    deleted_at: "2026-11-01T00:00:00.000Z",
    reason: "",
  }]);
  db.storageObjects.add(objectPath);
  const { status } = await ingest(db, [{
    entity: "delete",
    entity_id: trashId,
    payload: { table: "phase5_trash", id: trashId },
  }]);
  assertEquals(status, 200, "purge succeeds");
  assertTrue(!db.storageObjects.has(objectPath), "object deleted on purge");
});

Deno.test("trash data local photo paths are stripped server-side (F-30)", async () => {
  const db = new FakeDb();
  const trashId = uuid(81);
  const { status } = await ingest(db, [{
    entity: "trash_record",
    entity_id: trashId,
    payload: {
      id: trashId,
      kind: "property",
      entity_id: "prop-1",
      data: {
        photoPaths: ["/data/user/0/photos/a.jpg"],
        photoUrls: [`property-photos/${PROPERTY_ID}/${uuid(82)}.jpg`],
      },
      deleted_at: "2026-12-13T00:00:00.000Z",
      reason: "",
    },
  }]);
  assertEquals(status, 200, "trash ingest succeeds");
  const row = db.rows("phase5_trash")[0];
  const data = row.data as Row;
  assertEquals(data.photoPaths, undefined, "local paths stripped");
  assertTrue(Array.isArray(data.photoUrls), "storage refs kept");
});
