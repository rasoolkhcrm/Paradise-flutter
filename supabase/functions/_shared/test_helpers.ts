// Shared test helpers for the Edge Function unit tests
// (R-341): tiny assertions, proof-signing helpers, and an
// in-memory fake Supabase client. TEST ONLY — no function
// imports this file, nothing here touches the live project,
// and every key below is a fake test key.
//
// The fake implements just the supabase-js surface the
// functions use: from(table).select/insert/update/delete/
// upsert with eq/in/lt/is filters, maybeSingle/single,
// rpc() for the four RPCs (sync_pull_page simulates the real
// keyset paging, including the OLD half-null cursor rejection
// and the NEW '-infinity' cursor, so the NULL-occurred_at
// paging fix is tested against both server behaviours), and
// storage list/remove/upload/createSignedUrl. Errors can be
// injected per table/operation/RPC to test partial failures.

export type Row = Record<string, unknown>;

// --- tiny assertions (no external test dependency) -------------

export function assertEquals(
  actual: unknown,
  expected: unknown,
  message: string,
): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) {
    throw new Error(
      `assert failed: ${message} (expected ${e}, got ${a})`,
    );
  }
}

export function assertTrue(value: boolean, message: string): void {
  if (!value) throw new Error(`assert failed: ${message}`);
}

export function assertIncludes(
  actual: string,
  part: string,
  message: string,
): void {
  if (!actual.includes(part)) {
    throw new Error(
      `assert failed: ${message} (expected ${
        JSON.stringify(actual)
      } to include ${JSON.stringify(part)})`,
    );
  }
}

export function assertNotIncludes(
  actual: string,
  part: string,
  message: string,
): void {
  if (actual.includes(part)) {
    throw new Error(
      `assert failed: ${message} (expected ${
        JSON.stringify(actual)
      } NOT to include ${JSON.stringify(part)})`,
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

export async function hmacHex(
  keyHex: string,
  message: string,
): Promise<string> {
  const keyBytes = hexToBytes(keyHex);
  const key = await crypto.subtle.importKey(
    "raw",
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

export async function sha256Hex(message: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(message),
  );
  return [...new Uint8Array(digest)]
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

// --- shared fixtures -------------------------------------------

export const DEVICE_ID = "11111111-1111-4111-8111-111111111111";
export const KEY_HEX = "11".repeat(32);
export const NEW_KEY_HEX = "22".repeat(32);
export const AUTH_HEADERS = { Authorization: "Bearer test-anon-key" };

let nonceCounter = 0;

/** A fresh 32-hex nonce per call, so tests never replay. */
export function freshNonce(): string {
  nonceCounter += 1;
  return nonceCounter.toString(16).padStart(32, "0");
}

export function nowSeconds(): number {
  return Math.floor(Date.now() / 1000);
}

/** Path-bound v2 proof headers for one call (the app's form). */
export async function proofHeaders(
  path: string,
  rawBody: string,
  overrides: { timestamp?: string; nonce?: string; keyHex?: string } = {},
): Promise<Record<string, string>> {
  const timestamp = overrides.timestamp ?? `${nowSeconds()}`;
  const nonce = overrides.nonce ?? freshNonce();
  const bodyHash = await sha256Hex(rawBody);
  const proof = await hmacHex(
    overrides.keyHex ?? KEY_HEX,
    `POST\n${path}\n${timestamp}\n${nonce}\n${bodyHash}`,
  );
  return {
    ...AUTH_HEADERS,
    "X-Sync-Device": DEVICE_ID,
    "X-Sync-Timestamp": timestamp,
    "X-Sync-Nonce": nonce,
    "X-Sync-Proof": proof,
  };
}

/** Pathless proof headers (the sync-ingest form). */
export async function pathlessHeaders(
  rawBody: string,
): Promise<Record<string, string>> {
  const timestamp = `${nowSeconds()}`;
  const nonce = freshNonce();
  const bodyHash = await sha256Hex(rawBody);
  const proof = await hmacHex(
    KEY_HEX,
    `POST\n${timestamp}\n${nonce}\n${bodyHash}`,
  );
  return {
    ...AUTH_HEADERS,
    "X-Sync-Device": DEVICE_ID,
    "X-Sync-Timestamp": timestamp,
    "X-Sync-Nonce": nonce,
    "X-Sync-Proof": proof,
  };
}

/** Adds a correct X-Wipe-Confirm for the headers' ts/nonce. */
export async function withWipeConfirm(
  headers: Record<string, string>,
): Promise<Record<string, string>> {
  const confirm = await hmacHex(
    KEY_HEX,
    `wipe-confirm\n${headers["X-Sync-Timestamp"]}\n${headers["X-Sync-Nonce"]}`,
  );
  return { ...headers, "X-Wipe-Confirm": confirm };
}

export function postRequest(
  path: string,
  rawBody: string,
  headers: Record<string, string>,
): Request {
  return new Request(`https://example.com${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: rawBody,
  });
}

export async function responseJson(
  response: Response,
): Promise<Record<string, unknown>> {
  return await response.json() as Record<string, unknown>;
}

// --- fake Supabase client --------------------------------------

export interface FakeError {
  code?: string;
  message: string;
}

interface InjectedFailure {
  table?: string;
  op?: string;
  rpc?: string;
  storage?: string;
  message: string;
  code?: string;
}

const PULL_ORDER_COLUMNS: Record<string, string | null> = {
  bank_accounts: null,
  transactions: "occurred_at",
  properties: "updated_at",
  deals: "updated_at",
  obligations: "updated_at",
  personal_assets: "updated_at",
  journal_entries: "date",
  phase5_trash: "deleted_at",
  reminders: "updated_at",
};

class FakeQuery {
  #db: FakeDb;
  #table: string;
  #mode: "select" | "insert" | "update" | "delete" | "upsert" = "select";
  #filters: Array<(row: Row) => boolean> = [];
  #patch: Row | null = null;
  #rowsIn: Row[] = [];
  #upsertOptions: { onConflict?: string; ignoreDuplicates?: boolean } = {};
  #orderColumn: string | null = null;
  #orderAscending = true;

  constructor(db: FakeDb, table: string) {
    this.#db = db;
    this.#table = table;
  }

  select(_columns = "*"): this {
    if (this.#mode === "select") this.#mode = "select";
    return this;
  }

  insert(row: Row | Row[]): this {
    this.#mode = "insert";
    this.#rowsIn = Array.isArray(row) ? row : [row];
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

  upsert(
    rows: Row | Row[],
    options: { onConflict?: string; ignoreDuplicates?: boolean } = {},
  ): this {
    this.#mode = "upsert";
    this.#rowsIn = Array.isArray(rows) ? rows : [rows];
    this.#upsertOptions = options;
    return this;
  }

  eq(column: string, value: unknown): this {
    this.#filters.push((row) => row[column] === value);
    return this;
  }

  in(column: string, values: unknown[]): this {
    this.#filters.push((row) => values.includes(row[column]));
    return this;
  }

  lt(column: string, value: string): this {
    this.#filters.push((row) =>
      typeof row[column] === "string" && (row[column] as string) < value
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

  order(column: string, options: { ascending?: boolean } = {}): this {
    this.#orderColumn = column;
    this.#orderAscending = options.ascending !== false;
    return this;
  }

  #matches(row: Row): boolean {
    return this.#filters.every((f) => f(row));
  }

  #run(): { data: unknown; error: FakeError | null } {
    const failure = this.#db.takeFailure({
      table: this.#table,
      op: this.#mode,
    });
    if (failure !== null) return { data: null, error: failure };
    const table = this.#db.tableRows(this.#table);

    if (this.#mode === "insert") {
      const inserted: Row[] = [];
      for (const input of this.#rowsIn) {
        const row = { ...input };
        if (row.id === undefined && this.#table === "wipe_operations") {
          row.id = crypto.randomUUID();
        }
        const duplicate = table.some((existing) =>
          (row.id !== undefined && existing.id === row.id) ||
          (this.#table === "device_nonces" &&
            existing.device_id === row.device_id &&
            existing.nonce === row.nonce)
        );
        if (duplicate) {
          return {
            data: null,
            error: { code: "23505", message: "duplicate key value" },
          };
        }
        table.push(row);
        inserted.push({ ...row });
      }
      return { data: inserted, error: null };
    }

    if (this.#mode === "upsert") {
      const conflictColumn = this.#upsertOptions.onConflict ?? "id";
      const written: Row[] = [];
      for (const input of this.#rowsIn) {
        const row = { ...input };
        const conflictValue = row[conflictColumn];
        const index = conflictValue === null || conflictValue === undefined
          ? -1
          : table.findIndex((existing) =>
            existing[conflictColumn] === conflictValue
          );
        if (index >= 0) {
          if (this.#upsertOptions.ignoreDuplicates) {
            continue; // skipped, not returned
          }
          table[index] = { ...table[index], ...row };
          written.push({ ...table[index] });
        } else {
          // A primary-key clash on a different conflict target
          // is a real Postgres error, not a silent skip.
          if (
            conflictColumn !== "id" && row.id !== undefined &&
            table.some((existing) => existing.id === row.id)
          ) {
            return {
              data: null,
              error: { code: "23505", message: "duplicate key value" },
            };
          }
          table.push(row);
          written.push({ ...row });
        }
      }
      return { data: written, error: null };
    }

    if (this.#mode === "update") {
      const updated: Row[] = [];
      for (const row of table) {
        if (this.#matches(row)) {
          Object.assign(row, this.#patch);
          updated.push({ ...row });
        }
      }
      return { data: updated, error: null };
    }

    if (this.#mode === "delete") {
      const kept = table.filter((row) => !this.#matches(row));
      this.#db.replaceTable(this.#table, kept);
      return { data: null, error: null };
    }

    let rows = table.filter((row) => this.#matches(row));
    if (this.#orderColumn !== null) {
      const column = this.#orderColumn;
      const direction = this.#orderAscending ? 1 : -1;
      rows = [...rows].sort((a, b) =>
        String(a[column] ?? "") < String(b[column] ?? "")
          ? -direction
          : String(a[column] ?? "") > String(b[column] ?? "")
          ? direction
          : 0
      );
    }
    return { data: rows.map((row) => ({ ...row })), error: null };
  }

  maybeSingle(): Promise<{ data: Row | null; error: FakeError | null }> {
    const result = this.#run();
    if (result.error !== null) {
      return Promise.resolve({ data: null, error: result.error });
    }
    const rows = result.data as Row[];
    return Promise.resolve({ data: rows[0] ?? null, error: null });
  }

  single(): Promise<{ data: Row | null; error: FakeError | null }> {
    const result = this.#run();
    if (result.error !== null) {
      return Promise.resolve({ data: null, error: result.error });
    }
    const rows = result.data as Row[];
    if (rows.length === 0) {
      return Promise.resolve({
        data: null,
        error: { code: "PGRST116", message: "no rows" },
      });
    }
    return Promise.resolve({ data: rows[0], error: null });
  }

  // Thenable, so `await query` works like a real Supabase call.
  then(
    onFulfilled?: (value: { data: unknown; error: unknown }) => unknown,
    onRejected?: (reason: unknown) => unknown,
  ): Promise<unknown> {
    return Promise.resolve(this.#run()).then(onFulfilled, onRejected);
  }
}

class FakeStorageBucket {
  #db: FakeDb;

  constructor(db: FakeDb) {
    this.#db = db;
  }

  list(
    folder: string,
    options: { limit?: number; offset?: number } = {},
  ): Promise<{ data: Row[] | null; error: FakeError | null }> {
    const failure = this.#db.takeFailure({ storage: "list" });
    if (failure !== null) {
      return Promise.resolve({ data: null, error: failure });
    }
    const prefix = folder === "" ? "" : `${folder}/`;
    const items = new Map<string, Row>();
    for (const path of this.#db.storageObjects) {
      if (!path.startsWith(prefix)) continue;
      const rest = path.slice(prefix.length);
      const slash = rest.indexOf("/");
      if (slash >= 0) {
        const name = rest.slice(0, slash);
        if (!items.has(name)) items.set(name, { name, id: null });
      } else {
        items.set(rest, { name: rest, id: `id-${rest}` });
      }
    }
    const sorted = [...items.values()].sort((a, b) =>
      String(a.name) < String(b.name) ? -1 : 1
    );
    const offset = options.offset ?? 0;
    const limit = options.limit ?? 100;
    return Promise.resolve({
      data: sorted.slice(offset, offset + limit),
      error: null,
    });
  }

  remove(
    paths: string[],
  ): Promise<{ data: Row[] | null; error: FakeError | null }> {
    const failure = this.#db.takeFailure({ storage: "remove" });
    if (failure !== null) {
      return Promise.resolve({ data: null, error: failure });
    }
    const removed: Row[] = [];
    for (const path of paths) {
      if (this.#db.storageObjects.delete(path)) removed.push({ name: path });
    }
    return Promise.resolve({ data: removed, error: null });
  }

  upload(
    path: string,
    _bytes: Uint8Array,
    options: { contentType?: string; upsert?: boolean } = {},
  ): Promise<{ data: Row | null; error: FakeError | null }> {
    const failure = this.#db.takeFailure({ storage: "upload" });
    if (failure !== null) {
      return Promise.resolve({ data: null, error: failure });
    }
    this.#db.storageObjects.add(path);
    this.#db.storageUploads.push({
      path,
      contentType: options.contentType ?? "",
    });
    return Promise.resolve({ data: { path }, error: null });
  }

  createSignedUrl(
    path: string,
    _expiresIn: number,
  ): Promise<{ data: { signedUrl: string } | null; error: FakeError | null }> {
    const failure = this.#db.takeFailure({ storage: "createSignedUrl" });
    if (failure !== null) {
      return Promise.resolve({ data: null, error: failure });
    }
    if (!this.#db.storageObjects.has(path)) {
      return Promise.resolve({
        data: null,
        error: { message: "Object not found" },
      });
    }
    return Promise.resolve({
      data: { signedUrl: `https://example.test/sign/${path}` },
      error: null,
    });
  }
}

export class FakeDb {
  #tables = new Map<string, Row[]>();
  storageObjects = new Set<string>();
  storageUploads: Array<{ path: string; contentType: string }> = [];
  rpcCalls: Array<{ name: string; args: Row }> = [];
  #failures: InjectedFailure[] = [];
  /** sync_pull_page behaviour: "old" rejects a half-null cursor
   *  and emits null cursor values (pre-R-341 server); "new"
   *  accepts/emits '-infinity' (the new migration). */
  pullRpcMode: "old" | "new" = "new";
  /** sync_ingest_apply behaviour (R-357): "atomic" applies the
   *  whole plan or nothing; "missing" simulates the server
   *  before migration 20261215000001 (PGRST202), which makes
   *  sync-ingest fall back to sequential writes. */
  ingestRpcMode: "atomic" | "missing" = "atomic";

  constructor(withDevice = true) {
    if (withDevice) {
      this.seed("device_auth", [{
        id: DEVICE_ID,
        sync_key: KEY_HEX,
        locked_until: null,
        failed_attempts: 0,
      }]);
    }
  }

  seed(table: string, rows: Row[]): void {
    this.#tables.set(table, rows.map((row) => ({ ...row })));
  }

  rows(table: string): Row[] {
    return this.tableRows(table).map((row) => ({ ...row }));
  }

  tableRows(table: string): Row[] {
    let rows = this.#tables.get(table);
    if (rows === undefined) {
      rows = [];
      this.#tables.set(table, rows);
    }
    return rows;
  }

  replaceTable(table: string, rows: Row[]): void {
    this.#tables.set(table, rows);
  }

  /** Makes the next matching operation fail once. */
  failNext(failure: InjectedFailure): void {
    this.#failures.push(failure);
  }

  takeFailure(match: {
    table?: string;
    op?: string;
    rpc?: string;
    storage?: string;
  }): FakeError | null {
    const index = this.#failures.findIndex((failure) =>
      (failure.table === undefined || failure.table === match.table) &&
      (failure.op === undefined || failure.op === match.op) &&
      (failure.rpc === undefined || failure.rpc === match.rpc) &&
      (failure.storage === undefined || failure.storage === match.storage)
    );
    if (index < 0) return null;
    const [failure] = this.#failures.splice(index, 1);
    return { code: failure.code, message: failure.message };
  }

  // deno-lint-ignore no-explicit-any
  from(table: string): any {
    return new FakeQuery(this, table);
  }

  storage = {
    from: (_bucket: string) => new FakeStorageBucket(this),
  };

  rpc(
    name: string,
    args: Row = {},
  ): Promise<{ data: unknown; error: FakeError | null }> {
    this.rpcCalls.push({ name, args });
    const failure = this.takeFailure({ rpc: name });
    if (failure !== null) {
      return Promise.resolve({ data: null, error: failure });
    }

    if (name === "record_proof_failure" || name === "reset_proof_failures") {
      return Promise.resolve({ data: null, error: null });
    }

    if (name === "wipe_all_tables") {
      const counts: Record<string, number> = {};
      for (
        const table of [
          "transactions",
          "sync_outbox",
          "journal_entries",
          "obligations",
          "deals",
          "share_links",
          "properties",
          "personal_assets",
          "phase5_trash",
          "reminders",
          "bank_accounts",
          "device_auth",
        ]
      ) {
        counts[table] = this.tableRows(table).length;
        this.replaceTable(table, []);
      }
      return Promise.resolve({ data: counts, error: null });
    }

    if (name === "sync_ingest_apply") {
      if (this.ingestRpcMode === "missing") {
        return Promise.resolve({
          data: null,
          error: {
            code: "PGRST202",
            message: "Could not find the function public.sync_ingest_apply " +
              "in the schema cache",
          },
        });
      }
      return Promise.resolve(this.#syncIngestApply(args));
    }

    if (name === "sync_pull_page") {
      return Promise.resolve(this.#syncPullPage(args));
    }

    return Promise.resolve({
      data: null,
      error: { message: `unknown rpc ${name}` },
    });
  }

  /** Simulates the sync_ingest_apply RPC (R-357): the whole
   *  plan applies to copies of the tables and commits only
   *  when every step succeeds — all-or-nothing, like the real
   *  transaction. An injected rpc failure is handled by the
   *  caller before this runs, so nothing is applied then. */
  #syncIngestApply(
    args: Row,
  ): { data: unknown; error: FakeError | null } {
    const plan = args.p_plan as Row;
    const working = new Map<string, Row[]>();
    const table = (name: string): Row[] => {
      let rows = working.get(name);
      if (rows === undefined) {
        rows = this.tableRows(name).map((row) => ({ ...row }));
        working.set(name, rows);
      }
      return rows;
    };
    let applied = 0;
    let txInserted = 0;
    const upserts = (plan.upserts ?? {}) as Record<string, Row[]>;
    for (
      const name of [
        "properties",
        "deals",
        "obligations",
        "personal_assets",
        "journal_entries",
        "phase5_trash",
        "reminders",
        "bank_accounts",
      ]
    ) {
      for (const input of upserts[name] ?? []) {
        const rows = table(name);
        const index = rows.findIndex((row) => row.id === input.id);
        if (index >= 0) {
          const createdAt = rows[index].created_at;
          rows[index] = { ...rows[index], ...input };
          if (createdAt !== undefined) rows[index].created_at = createdAt;
        } else {
          rows.push({ ...input });
        }
        applied += 1;
      }
    }
    for (const del of (plan.deletes ?? []) as Row[]) {
      const rows = table(del.table as string);
      const kept = rows.filter((row) => row.id !== del.id);
      working.set(del.table as string, kept);
      applied += 1;
    }
    for (const update of (plan.tx_metadata_updates ?? []) as Row[]) {
      const row = table("transactions").find((r) => r.id === update.id);
      if (row !== undefined) {
        Object.assign(row, update.fields as Row);
        applied += 1;
      }
    }
    for (const input of (plan.tx_inserts ?? []) as Row[]) {
      const rows = table("transactions");
      const hash = input.sms_hash as string | null;
      if (
        hash !== null && rows.some((row) => row.sms_hash === hash)
      ) {
        continue; // on conflict (sms_hash) do nothing
      }
      if (rows.some((row) => row.id === input.id)) {
        return {
          data: null,
          error: { code: "23505", message: "duplicate key value" },
        };
      }
      rows.push({ ...input });
      txInserted += 1;
      applied += 1;
    }
    for (const [name, rows] of working) {
      this.replaceTable(name, rows);
    }
    return {
      data: { applied, tx_inserted: txInserted },
      error: null,
    };
  }

  #syncPullPage(
    args: Row,
  ): { data: unknown; error: FakeError | null } {
    const table = args.p_table as string;
    const cursorValue = args.p_cursor_value as string | null;
    const cursorId = args.p_cursor_id as string | null;
    const limit = args.p_limit as number;
    const orderColumn = PULL_ORDER_COLUMNS[table];
    if (orderColumn === undefined) {
      return { data: null, error: { message: `unknown table ${table}` } };
    }
    if (table === "bank_accounts" && cursorValue !== null) {
      return {
        data: null,
        error: { message: "bank_accounts pages carry an id cursor only" },
      };
    }
    if (
      this.pullRpcMode === "old" && table !== "bank_accounts" &&
      (cursorValue === null) !== (cursorId === null)
    ) {
      // The pre-R-341 RPC: a page cursor minted from a NULL
      // order value locked the pull on page 2.
      return {
        data: null,
        error: {
          message: "cursor value and cursor id must be given together",
        },
      };
    }
    const valueOf = (row: Row): string =>
      orderColumn === null
        ? ""
        : (row[orderColumn] as string | null) ?? "-infinity";
    const sorted = [...this.tableRows(table)].sort((a, b) => {
      const byValue = valueOf(a) < valueOf(b)
        ? -1
        : valueOf(a) > valueOf(b)
        ? 1
        : 0;
      if (byValue !== 0) return byValue;
      return String(a.id) < String(b.id)
        ? -1
        : String(a.id) > String(b.id)
        ? 1
        : 0;
    });
    const effectiveCursorValue = cursorValue ??
      (cursorId !== null && table !== "bank_accounts" ? "-infinity" : null);
    const after = sorted.filter((row) => {
      if (cursorId === null) return true;
      if (table === "bank_accounts") return String(row.id) > cursorId;
      const value = valueOf(row);
      return value > (effectiveCursorValue as string) ||
        (value === effectiveCursorValue && String(row.id) > cursorId);
    });
    const probe = after.slice(0, limit + 1);
    const hasMore = probe.length > limit;
    const page = hasMore ? probe.slice(0, limit) : probe;
    let nextCursor: Row | null = null;
    if (hasMore) {
      const last = page[page.length - 1];
      if (table === "bank_accounts") {
        nextCursor = { value: null, id: last.id };
      } else {
        const raw = last[orderColumn as string] as string | null;
        nextCursor = {
          value: this.pullRpcMode === "old" ? raw : raw ?? "-infinity",
          id: last.id,
        };
      }
    }
    return {
      data: {
        rows: page.map((row) => ({ ...row })),
        has_more: hasMore,
        next_cursor: nextCursor,
      },
      error: null,
    };
  }
}
