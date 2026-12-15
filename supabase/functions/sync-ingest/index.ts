// sync-ingest Edge Function (Paradise-Flutter, D-012).
//
// The ONLY write path into the financial tables of the Paradise-Flutter
// Supabase project. The Flutter app calls this function with the anon
// key; the function validates every entry strictly and then writes
// with the service_role key, which bypasses Row Level Security.
//
// Security rules:
// - The anon key can neither read nor write bank_accounts,
//   transactions or sync_outbox directly: RLS is enabled on all three
//   tables and there are deliberately NO permissive policies.
// - The service_role key comes ONLY from the Deno environment
//   (SUPABASE_SERVICE_ROLE_KEY). Supabase injects this variable
//   into Edge Functions automatically; it must NOT be set as a
//   custom project secret — the Management API rejects any secret
//   name starting with `SUPABASE_` (verified 2026-12-10: 400
//   "Secret name must not start with the SUPABASE_ prefix").
//   It is never hard-coded, never logged and never returned.
// - Device authentication (D-033): the caller must also prove it
//   knows the device sync key (derived from the owner's PIN) with
//   the X-Sync-Timestamp / X-Sync-Proof headers. The anon-key JWT
//   alone is no longer enough: without a valid proof the function
//   answers 401 and writes nothing. See
//   supabase/functions/_shared/device_auth.ts.
//
// Behaviour:
// - Accepts POST { entries: [{ entity, entity_id, payload }] }.
// - entity must be 'bank_account', 'transaction', one of the
//   Phase 5 entities: 'property', 'deal', 'obligation',
//   'personal_asset', 'journal_entry', 'trash_record', 'reminder' (D-023, R-352), or
//   (the former 'person' entity is gone since the People section
//   was removed from the app — R-260 — and the table dropped,
//   migration 20261211000001; a 'person' entry is rejected 400)
//   'delete' (D-029): removes a server row from a Phase 5 table,
//   so a deletion on one device reaches the other one.
//   Phase 5 entities are upserted by id after the same strict
//   whole-request validation; a journal entry must also be a
//   balanced double-entry (debits equal credits).
// - Every entry is validated BEFORE anything is written. Any invalid
//   entry rejects the WHOLE request with 400 and nothing is applied.
// - bank_account entries are upserted by id. Full card/account/
//   Sheba identifiers merge by the identifiers clock (R-353,
//   tightened in audit batch 4 / F-10): an older client that
//   sends no identifier fields, or a device that only knows a
//   last-four tail, can never clobber a stored full number, a
//   longer number no longer wins by length alone, and a
//   deliberate correction with a newer clock wins even when it
//   is shorter. Holder/expiry/threshold/bank name follow the
//   same details clock; balance follows the optional
//   balance_updated_at clock when both sides carry one (a
//   v1.9.12 payload has none and its balance still applies).
// - Last-write-wins (audit F-10): a whole-row upsert whose
//   conflict clock (updated_at; created_at for journal
//   entries; deleted_at for trash) is strictly older than the
//   stored clock is skipped — never applied, never re-stamped
//   as newest. The Edge Function pre-filters stale rows, and
//   the sync_ingest_apply RPC re-checks atomically inside its
//   transaction (migration 20261215000002), together with the
//   bank merge, the transaction-metadata compare-and-swap and
//   the reference re-check (F-22), so concurrent batches
//   cannot overwrite each other through a pre-read race.
// - In-batch order (F-12 server half, F-22): when one batch
//   carries several entries for the same row (upsert/delete in
//   any order), the LAST entry for that row wins and earlier
//   ones count as skipped. Delete-then-upsert ends present
//   (restore), upsert-then-delete ends deleted. The client
//   half (batch 5) may rely on exactly this semantics; the
//   plan handed to the RPC therefore never contains both a
//   delete and an upsert for one row.
// - transaction entries are inserted with onConflict 'sms_hash'
//   ignore, so a re-sent SMS is skipped, never duplicated. Before
//   inserting, entries whose id or sms_hash already exists are
//   skipped: onConflict alone is not enough, because a re-sent entry
//   carries the same id and would violate the primary key first.
// - Returns JSON { applied, skipped, errors, server_time }.
//   The batch applies ATOMICALLY through the sync_ingest_apply
//   RPC (R-357, migration 20261215000001): all-or-nothing, so
//   a failed batch applied nothing and the client retries it
//   whole. Before that migration is applied the RPC is missing
//   and the function falls back to the previous sequential
//   writes, whose counts stay honest on partial failure
//   (R-341): earlier steps' rows are reported as applied,
//   never applied:0/skipped:0 after partial writes. Either way
//   a retry is safe — upserts by id and transaction
//   id/sms_hash uniqueness skip re-sent entries instead of
//   duplicating them. Duplicate entries inside one batch are
//   deduplicated the same way and counted skipped. The
//   fallback triggers ONLY on the exact missing-function shape
//   for sync_ingest_apply itself (F-23: a 42883 raised inside
//   the RPC for another function is a real failure), the
//   response then carries fallback_used: true, and server
//   stamps are stripped only when the database proves the
//   stamp column missing (42703), never silently.
// - Server reference time (R-357): client conflict timestamps
//   (updated_at, metadata_updated_at, identifiers_updated_at)
//   further than the proof window ahead of server time are
//   clamped to server time, and every written row is stamped
//   server_updated_at, so a skewed device clock cannot win or
//   lose edits wrongly. server_time lets the client anchor
//   its clock. v1.9.11 clients are unaffected (additive).
// - sms_hash is validated (R-341): the real values are the
//   document ids the app mints — `doc-<64 hex>` for an SMS
//   transaction and `doc-manual-<16 hex>` for a manual one
//   (lib/accounting/ledger_store.dart) — plus older `doc-...`
//   ids a restored snapshot may still carry. Anything with
//   PostgREST filter characters (commas, parentheses, quotes,
//   whitespace) is rejected, and the existing-row check uses
//   parameterised .in() filters, never a hand-built .or()
//   string the raw value could break out of. One request
//   carries at most 100 entries (the client sends 25).

import {
  deviceAuthClient,
  SYNC_INGEST_PATH,
  verifyDeviceAuth,
} from "../_shared/device_auth.ts";
import {
  logServerError,
  readBodyWithLimit,
  serveFunction,
} from "../_shared/http.ts";
import { isWipeInProgress, wipeInProgressBody } from "../_shared/wipe_guard.ts";
import { parsePropertyPhotoRef } from "../_shared/photo_guard.ts";

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const LAST4_RE = /^\d{4}$/;
/** Full bank identifier formats (R-353), mirrored by the
 *  database checks in migration 20261214000002 and by the
 *  client (lib/accounting/bank_identifiers.dart). Empty means
 *  "not known on this device", never "clear the stored value".
 *  A last-four tail is not a full identifier and is rejected
 *  here; it belongs in account_number_last4. */
const CARD_NUMBER_RE = /^(?:|\d{5,19})$/;
const ACCOUNT_NUMBER_RE = /^(?:|\d{5,34})$/;
const SHEBA_RE = /^(?:|IR\d{24})$/;

/** Entries per request cap (R-341). The client batches 25
 *  (syncIngestBatchSize in lib/supabase/supabase_service.dart);
 *  100 leaves headroom without letting one request grow
 *  unbounded validation/write work. */
export const MAX_ENTRIES = 100;

/** Request body cap (R-341): 100 entries of the largest payload
 *  (a property with receipts/lines) fit well inside 1 MiB. */
const MAX_BODY_BYTES = 1024 * 1024;

/**
 * The sms_hash shapes the app really sends (R-341): the
 * transaction document id itself — `doc-<sha256 hex>` for an
 * SMS transaction, `doc-manual-<16 hex>` for a manual entry —
 * and, because the snapshot re-enqueues every transaction
 * document it holds, any older `doc-...` id from a restored
 * backup. The pattern therefore requires the `doc-` prefix and
 * a plain token after it, and rejects every PostgREST filter
 * character (comma, parentheses, quotes, whitespace, slash):
 * a crafted sms_hash can never break out of a filter. A bare
 * hex-hash pattern would reject every real transaction.
 */
const SMS_HASH_RE = /^doc-[A-Za-z0-9][A-Za-z0-9_-]{0,127}$/;

/** True when [value] is a sms_hash shape the app really sends. */
export function isValidSmsHash(value: unknown): value is string {
  return typeof value === "string" && SMS_HASH_RE.test(value);
}

const BANK_ACCOUNT_KEYS = [
  "id",
  "bank_name",
  "account_number_last4",
  "balance_rial",
  "holder_name",
  // R-352 parity fields. Optional in the payload so the
  // previous app version keeps syncing after this deploy.
  "expiry",
  "low_balance_threshold_rial",
  // R-353 full identifiers. Optional for the same reason: an
  // older client omits them and the stored values are kept.
  "card_number",
  "account_number",
  "sheba",
  "identifiers_updated_at",
  // Audit F-10: the balance-as-of clock (newest applied SMS
  // date). Optional: a v1.9.12 payload omits it and its balance
  // still applies; when both sides carry one, an older balance
  // never overwrites a newer stored balance.
  "balance_updated_at",
  // Audit F-17/F-18: details-edit clock (deliberate-clear
  // propagation) and routing identity parity. Optional: a
  // v1.9.12 payload omits them and stored values are kept.
  "details_updated_at",
  "account_clue",
  "sender",
  "ledger_account_id",
  "last_sms_at",
  "created_at",
] as const;
const BANK_ACCOUNT_REQUIRED = [
  "id",
  "bank_name",
  "account_number_last4",
  "balance_rial",
  "holder_name",
] as const;
const PROPERTY_KEYS = [
  "id",
  "code",
  "type",
  "purpose",
  "title",
  "province",
  "city",
  "address",
  "area_sqm",
  "rooms",
  "floor",
  "total_floors",
  "units_per_floor",
  "year_built",
  "deed_status",
  "land_kind",
  "apartment_scope",
  "price_per_metre_rial",
  "total_price_rial",
  "rent_deposit_rial",
  "monthly_rent_rial",
  "latitude",
  "longitude",
  "owner_name",
  // Stable person identity (audit F-28), optional for older
  // clients.
  "owner_person_id",
  "owner_phone",
  "description",
  "status",
  "photo_urls",
  "created_at",
  "updated_at",
] as const;
const DEAL_KEYS = [
  "id",
  "property_id",
  "property_code",
  "kind",
  "final_price_rial",
  "total_commission_rial",
  "buyer_name",
  "buyer_person_id",
  "seller_name",
  "seller_person_id",
  "notes",
  "status",
  "receipts",
  "completed_at",
  "created_at",
  "updated_at",
] as const;
const OBLIGATION_KEYS = [
  "id",
  "kind",
  "title",
  "amount_rial",
  "paid_rial",
  "due_date",
  "person_name",
  "deal_id",
  "status",
  "notes",
  "created_at",
  "updated_at",
  // R-352 parity fields (optional for older clients).
  "cheque_number",
  "bank_name",
  "installment_count",
  "settlements",
  "direction",
  // Person identity + rent-schedule links (audit F-28),
  // optional for older clients.
  "person_id",
  "property_id",
  "source_transaction_id",
] as const;
const OBLIGATION_REQUIRED = [
  "id",
  "kind",
  "title",
  "amount_rial",
  "paid_rial",
  "due_date",
  "person_name",
  "deal_id",
  "status",
  "notes",
  "created_at",
  "updated_at",
] as const;
const PERSONAL_ASSET_KEYS = [
  "id",
  "kind",
  "name",
  "amount",
  "unit",
  "purchase_price_rial",
  "purchase_at",
  "rate_key",
  "description",
  "last_quantity_change_reason",
  "estimated_sale_price_rial",
  "created_at",
  "updated_at",
  // R-352 parity field (optional for older clients).
  "property_kind",
] as const;
const PERSONAL_ASSET_REQUIRED = [
  "id",
  "kind",
  "name",
  "amount",
  "unit",
  "purchase_price_rial",
  "purchase_at",
  "rate_key",
  "description",
  "last_quantity_change_reason",
  "estimated_sale_price_rial",
  "created_at",
  "updated_at",
] as const;
const JOURNAL_ENTRY_KEYS = [
  "id",
  "date",
  "description",
  "kind",
  "lines",
  "deal_id",
  // Bank transaction this entry books (audit F-28 journal
  // reconciliation), optional for older clients.
  "transaction_id",
  "created_at",
  // Modification clock (audit F-12), optional for older
  // clients: absent means created_at.
  "updated_at",
] as const;
const JOURNAL_ENTRY_REQUIRED = [
  "id",
  "date",
  "description",
  "kind",
  "lines",
  "deal_id",
  "created_at",
] as const;
const TRASH_RECORD_KEYS = [
  "id",
  "kind",
  "entity_id",
  "data",
  "deleted_at",
  "reason",
] as const;
const DELETE_KEYS = ["table", "id"] as const;
/// Tables a delete entry may remove. Only Phase 5 tables: ledger
/// rows (bank accounts, transactions) are never deleted locally,
/// so they are not here (D-029).
const DELETE_TABLES = [
  "properties",
  "deals",
  "obligations",
  "personal_assets",
  "journal_entries",
  "phase5_trash",
  "reminders",
] as const;
const REMINDER_KEYS = [
  "id",
  "title",
  "due_date",
  "done",
  "created_at",
  "updated_at",
] as const;
const TRANSACTION_KEYS = [
  "id",
  "bank_account_id",
  "amount_rial",
  "balance_rial",
  "direction",
  "sms_hash",
  "occurred_at",
  // R-352 reason metadata (optional for older clients: a
  // payload without them inserts with column defaults and
  // never overwrites stored metadata).
  "reason",
  "reason_kind",
  "reason_person_name",
  "related_transaction_id",
  "property_id",
  "deal_id",
  "due_id",
  "is_own_transfer",
  "rejected",
  "source",
  "description",
  "metadata_updated_at",
  // Document kind (audit F-17): transaction (default),
  // opening, adjustment.
  "kind",
  // Stable person identity + needs-reason stamp (audit
  // F-19/F-28), optional for older clients. The stamp is
  // nullable: null means legacy/unknown and never overwrites
  // a stored stamp.
  "reason_person_id",
  "reason_requested",
] as const;
const TRANSACTION_REQUIRED = [
  "id",
  "bank_account_id",
  "amount_rial",
  "balance_rial",
  "direction",
  "sms_hash",
  "occurred_at",
] as const;
/** The metadata columns an existing transaction row may
 *  receive on re-send (R-352). Money columns never update. */
const TRANSACTION_METADATA_KEYS = [
  "reason",
  "reason_kind",
  "reason_person_name",
  "reason_person_id",
  "reason_requested",
  "related_transaction_id",
  "property_id",
  "deal_id",
  "due_id",
  "is_own_transfer",
  "rejected",
  "source",
  "description",
  "metadata_updated_at",
  "kind",
] as const;

type JsonObject = Record<string, unknown>;

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_RE.test(value);
}

// --- Validation bounds (audit F-25) ---------------------------
// Every field is type-checked and bounded before anything is
// written, so one poison entry is a clean 400 the client can
// isolate instead of a 500 that aborts the atomic batch on
// every retry. Bounds are generous against real data (the
// whole body is already capped at 1 MiB) and exist to keep
// values inside what Postgres and the other device can hold:
// a JSON 1e30 must not reach a bigint column, 1e999 parses to
// Infinity and must not serialize back as null, and a
// non-string notes field must not crash a startsWith.

/** Largest integer that survives JSON -> JS -> Postgres bigint
 *  exactly. Money is Rial; this is ~9e14 Toman, far beyond any
 *  real amount, and anything larger is poison. */
const MAX_SAFE_INT = Number.MAX_SAFE_INTEGER;
/** Name/title-ish text cap. */
const MAX_NAME_CHARS = 1000;
/** Short code/label text cap. */
const MAX_SHORT_CHARS = 500;
/** Free text (notes, description) cap. */
const MAX_TEXT_CHARS = 20_000;
/** Nested list caps (receipts, settlements, lines, photos). */
const MAX_LIST_ITEMS = 1000;
const MAX_PHOTO_URLS = 100;
/** Trash snapshot JSON cap: one deleted record, not a database. */
const MAX_TRASH_DATA_BYTES = 256 * 1024;
/** Business dates must sit in a sane window: no year-9999 due
 *  dates, no pre-epoch timestamps. Far-future installments
 *  (decades) stay legal. */
const MIN_DATE_MS = Date.UTC(1970, 0, 1);
const MAX_DATE_MS = Date.UTC(2100, 0, 1);

function isInt(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value);
}

function isIntIn(value: unknown, min: number, max: number): boolean {
  return isInt(value) && value >= min && value <= max;
}

function isNonEmptyText(value: unknown, max = MAX_NAME_CHARS): boolean {
  return typeof value === "string" && value.trim().length > 0 &&
    value.length <= max;
}

function isText(value: unknown, max = MAX_TEXT_CHARS): value is string {
  return typeof value === "string" && value.length <= max;
}

const ISO_TIMESTAMP_RE =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,6})?(Z|[+-]\d{2}:?\d{2})$/;

/**
 * Strict ISO-8601 timestamp: the exact shape the client's
 * toIso8601String produces. Bare Date.parse also accepts
 * "Dec 15 2026" and silently normalizes 2026-02-30 into
 * March; both are rejected here, as is any business date
 * outside the sane window above. Conflict clocks
 * (updated_at, metadata/identifiers/balance clocks, journal
 * created_at, trash deleted_at) pass [clock] = true: a skewed
 * device clock set years ahead is clamped to server time
 * later (R-357), not rejected — rejecting it would poison
 * every batch from that device.
 */
function isIsoTimestamp(value: unknown, clock = false): value is string {
  if (typeof value !== "string") return false;
  const match = ISO_TIMESTAMP_RE.exec(value);
  if (match === null) return false;
  const [, year, month, day, hour, minute, second] = match;
  const y = Number(year), mo = Number(month), d = Number(day);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return false;
  if (Number(hour) > 23 || Number(minute) > 59 || Number(second) > 60) {
    return false;
  }
  // Reject overflow days (Feb 30) that Date.parse normalizes.
  const probe = new Date(Date.UTC(y, mo - 1, d));
  if (
    probe.getUTCFullYear() !== y || probe.getUTCMonth() !== mo - 1 ||
    probe.getUTCDate() !== d
  ) return false;
  const parsed = Date.parse(value);
  return !Number.isNaN(parsed) && parsed >= MIN_DATE_MS &&
    (clock || parsed <= MAX_DATE_MS);
}

/** Conflict-clock timestamp: strict shape, future allowed
 *  (clamped to server time before it is compared/stored). */
function isClockTimestamp(value: unknown): value is string {
  return isIsoTimestamp(value, true);
}

function isOptInt(value: unknown, min: number, max = MAX_SAFE_INT): boolean {
  return value === null || isIntIn(value, min, max);
}

function isOptNumberIn(
  value: unknown,
  min: number,
  max: number,
): boolean {
  return value === null ||
    (typeof value === "number" && Number.isFinite(value) &&
      value >= min && value <= max);
}

function isOptUuid(value: unknown): boolean {
  return value === null || isUuid(value);
}

function isOptIso(value: unknown): boolean {
  return value === null || isIsoTimestamp(value);
}

/** dateMillis inside nested receipts/settlements: a safe
 *  integer inside the same sane window (0 = unknown, allowed
 *  for legacy rows). */
function isDateMillis(value: unknown): boolean {
  return isInt(value) &&
    (value === 0 || (value >= MIN_DATE_MS && value <= MAX_DATE_MS));
}

/**
 * A photo_urls entry (F-25): the app stores storage references
 * (`property-photos/<property uuid>/<file>`, see
 * lib/sync/photo_upload.dart); older rows may carry an https
 * URL. Anything else — javascript:/data: schemes, traversal,
 * control characters, whitespace, unbounded length — is
 * poison that would sync to the other device and the public
 * share link as-is.
 */
export function isValidPhotoRef(value: unknown): value is string {
  if (typeof value !== "string" || value.length === 0) return false;
  if (value.length > 2048) return false;
  // deno-lint-ignore no-control-regex
  if (/[\u0000-\u001f\u007f\s\\]/.test(value)) return false;
  if (value.includes("..")) return false;
  if (value.startsWith("https://")) return value.length > 8;
  // A storage reference or legacy relative path: plain path
  // segments only, no scheme, no leading slash.
  if (value.includes(":") || value.startsWith("/")) return false;
  return value.split("/").every((segment) => segment.length > 0);
}

function jsonResponse(
  status: number,
  body: {
    applied: number;
    skipped: number;
    errors: string[];
    server_time?: string;
    fallback_used?: boolean;
  },
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/// Rejects unknown keys so a mistyped field can never slip through
/// silently. Returns an error message, or null when the keys are fine.
function checkKeys(
  payload: JsonObject,
  allowed: readonly string[],
  where: string,
  required: readonly string[] = allowed,
): string | null {
  for (const key of Object.keys(payload)) {
    if (!allowed.includes(key)) {
      return `${where}: unexpected field '${key}'`;
    }
  }
  for (const key of required) {
    if (!(key in payload)) {
      return `${where}: missing field '${key}'`;
    }
  }
  return null;
}

function validateBankAccount(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(
    payload,
    BANK_ACCOUNT_KEYS,
    where,
    BANK_ACCOUNT_REQUIRED,
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isNonEmptyText(payload.bank_name, MAX_SHORT_CHARS)) {
    return `${where}: bank_name must be non-empty text`;
  }
  const last4 = payload.account_number_last4;
  if (last4 !== null && !(typeof last4 === "string" && LAST4_RE.test(last4))) {
    return `${where}: account_number_last4 must be null or exactly 4 digits`;
  }
  // Negative balance is legitimate (overdraft, audit F-13).
  if (!isIntIn(payload.balance_rial, -MAX_SAFE_INT, MAX_SAFE_INT)) {
    return `${where}: balance_rial must be an integer`;
  }
  if (
    payload.holder_name !== undefined &&
    !isText(payload.holder_name, MAX_NAME_CHARS)
  ) {
    return `${where}: holder_name must be text`;
  }
  if (
    payload.expiry !== undefined && !isText(payload.expiry, MAX_SHORT_CHARS)
  ) {
    return `${where}: expiry must be text`;
  }
  if (
    payload.low_balance_threshold_rial !== undefined &&
    !isOptInt(payload.low_balance_threshold_rial, 0)
  ) {
    return `${where}: low_balance_threshold_rial must be an integer >= 0 or null`;
  }
  // Full identifiers (R-353): canonical forms only. The error
  // names the field, never the value.
  if (
    payload.card_number !== undefined &&
    !(typeof payload.card_number === "string" &&
      CARD_NUMBER_RE.test(payload.card_number))
  ) {
    return `${where}: card_number must be empty or 5-19 digits`;
  }
  if (
    payload.account_number !== undefined &&
    !(typeof payload.account_number === "string" &&
      ACCOUNT_NUMBER_RE.test(payload.account_number))
  ) {
    return `${where}: account_number must be empty or 5-34 digits`;
  }
  if (
    payload.sheba !== undefined &&
    !(typeof payload.sheba === "string" && SHEBA_RE.test(payload.sheba))
  ) {
    return `${where}: sheba must be empty or IR plus 24 digits`;
  }
  if (
    payload.identifiers_updated_at !== undefined &&
    payload.identifiers_updated_at !== null &&
    !isClockTimestamp(payload.identifiers_updated_at)
  ) {
    return `${where}: identifiers_updated_at must be an ISO timestamp or null`;
  }
  if (
    payload.balance_updated_at !== undefined &&
    payload.balance_updated_at !== null &&
    !isClockTimestamp(payload.balance_updated_at)
  ) {
    return `${where}: balance_updated_at must be an ISO timestamp or null`;
  }
  for (const key of ["details_updated_at", "last_sms_at", "created_at"]) {
    if (
      payload[key] !== undefined && payload[key] !== null &&
      !isClockTimestamp(payload[key])
    ) {
      return `${where}: ${key} must be an ISO timestamp or null`;
    }
  }
  for (const key of ["account_clue", "sender", "ledger_account_id"]) {
    if (payload[key] !== undefined && !isText(payload[key], MAX_SHORT_CHARS)) {
      return `${where}: ${key} must be text`;
    }
  }
  return null;
}

/** Digit count of an identifier value (letters ignored). */
function identifierDigitCount(value: string): number {
  return value.replace(/\D/g, "").length;
}

/**
 * Merges one incoming bank-account row with the stored row
 * (R-353), exported for unit tests.
 *
 * - holder_name / expiry / low_balance_threshold_rial /
 *   bank_name: an older client omits the first three, and a
 *   v1.9.12 client whose SMS balance refresh wiped them
 *   locally uploads empty/null (audit F-02); empty/null
 *   therefore never clears a stored value. A non-empty value
 *   lands when its details clock (identifiers_updated_at) is
 *   at least the stored clock, or over an empty stored value;
 *   a stale snapshot with an older clock cannot revert a
 *   newer rename (F-10). A deliberate clear still does not
 *   sync — empty is indistinguishable from the wipe.
 * - card_number / account_number / sheba: absent, empty or
 *   last-4 incoming values never replace a stored full value.
 *   A full value backfills over an unknown/tail stored value;
 *   between two full values the newer identifiers clock wins,
 *   so a deliberate correction (even to a shorter number)
 *   applies, while a stale device cannot resurrect an old
 *   one. Length alone never wins (the F-10 clock bypass).
 * - balance_rial follows balance_updated_at when both sides
 *   carry one: a strictly older balance is kept out. A
 *   clockless upload (v1.9.12) still applies its balance, and
 *   the stored balance clock only ever advances.
 * - identifiers_updated_at only advances when an incoming full
 *   identifier actually lands.
 * - account_number_last4 is re-derived from the merged full
 *   number so older clients keep showing the right tail.
 *
 * The sync_ingest_apply RPC re-runs this exact merge inside
 * its transaction against the row read FOR UPDATE (F-22);
 * this edge-side copy protects the sequential fallback and a
 * server whose migration has not landed yet. Keep them in
 * step.
 */
export function mergeBankAccountRow(
  incoming: JsonObject,
  existing: JsonObject | undefined,
  serverNowMs: number = Date.now(),
): JsonObject {
  const merged: JsonObject = { ...incoming };
  // Both clocks are clamped to server time (R-357): a skewed
  // device clock set ahead must not make its identifiers win
  // forever, and a stored future clock must not block every
  // later correction.
  const clampClock = (value: unknown): number | null =>
    typeof value === "string" ? Math.min(Date.parse(value), serverNowMs) : null;
  // Details clock (audit F-17): details_updated_at when the
  // client sends it, else the identifiers clock. Only a
  // payload WITH a details clock may deliberately clear.
  const hasDetailsClock = typeof incoming.details_updated_at === "string";
  const incomingClock = clampClock(
    incoming.details_updated_at ?? incoming.identifiers_updated_at,
  );
  const existingClock = clampClock(
    existing?.details_updated_at ?? existing?.identifiers_updated_at,
  );
  // The details clock wins ties; a missing incoming clock
  // (older client) never overwrites a stored detail, but may
  // fill an empty one.
  const clockWins = incomingClock !== null &&
    (existingClock === null || incomingClock >= existingClock);
  // Audit F-02 + F-10: empty/null is what a wiped client
  // uploads, so it must not clobber a stored
  // holder/expiry/threshold; and a non-empty stale value with
  // an older clock must not revert a newer edit. Only a
  // brand-new row (no stored value) keeps the incoming empty.
  for (
    const key of [
      "holder_name",
      "expiry",
      "account_clue",
      "sender",
      "ledger_account_id",
    ]
  ) {
    const sent = typeof incoming[key] === "string" ? incoming[key] : "";
    const stored = typeof existing?.[key] === "string"
      ? existing[key] as string
      : "";
    merged[key] = (sent === "" && !(hasDetailsClock && clockWins)) ||
        (stored !== "" && sent !== stored && !clockWins)
      ? stored
      : sent;
  }
  // Details clock advances when a current client's details win.
  merged.details_updated_at = hasDetailsClock && clockWins
    ? clampFutureTimestamp(incoming.details_updated_at as string, serverNowMs)
    : existing?.details_updated_at ?? null;
  // Newest applied SMS only ever advances.
  const incomingLastSms = clampClock(incoming.last_sms_at);
  const existingLastSms = clampClock(existing?.last_sms_at);
  merged.last_sms_at = incomingLastSms !== null &&
      (existingLastSms === null || incomingLastSms >= existingLastSms)
    ? incoming.last_sms_at
    : existing?.last_sms_at ?? incoming.last_sms_at ?? null;
  // Creation time is the stored one once the row exists.
  if (existing?.created_at !== undefined) {
    merged.created_at = existing.created_at;
  }
  const sentThreshold = incoming.low_balance_threshold_rial;
  const storedThreshold = existing?.low_balance_threshold_rial;
  if (
    ((sentThreshold === undefined || sentThreshold === null) &&
      !(hasDetailsClock && clockWins)) ||
    (typeof storedThreshold === "number" && !clockWins &&
      sentThreshold !== storedThreshold)
  ) {
    merged.low_balance_threshold_rial = typeof storedThreshold === "number"
      ? storedThreshold
      : null;
  }
  // Bank name follows the details clock (a stale snapshot
  // cannot revert a rename).
  if (existing !== undefined && !clockWins) {
    merged.bank_name = existing.bank_name;
  }
  // Balance follows its own clock when both sides carry one.
  const incomingBalanceClock = clampClock(incoming.balance_updated_at);
  const existingBalanceClock = clampClock(existing?.balance_updated_at);
  if (
    existing !== undefined &&
    incomingBalanceClock !== null && existingBalanceClock !== null &&
    incomingBalanceClock < existingBalanceClock
  ) {
    merged.balance_rial = existing.balance_rial;
    merged.balance_updated_at = existing.balance_updated_at ?? null;
  } else {
    merged.balance_updated_at = incoming.balance_updated_at ??
      existing?.balance_updated_at ?? null;
  }
  let landedFullIdentifier = false;
  for (const key of ["card_number", "account_number", "sheba"]) {
    const stored = (existing?.[key] as string | undefined) ?? "";
    const sent = incoming[key] as string | undefined;
    if (sent === "" && hasDetailsClock && clockWins) {
      // Deliberate identifier clear (audit F-17).
      merged[key] = "";
      landedFullIdentifier = true;
      continue;
    }
    if (sent === undefined || identifierDigitCount(sent) <= 4) {
      merged[key] = stored;
      continue;
    }
    if (identifierDigitCount(stored) <= 4 || clockWins) {
      merged[key] = sent;
      landedFullIdentifier = true;
    } else {
      merged[key] = stored;
    }
  }
  if (
    landedFullIdentifier && incomingClock !== null &&
    (existingClock === null || incomingClock > existingClock)
  ) {
    merged.identifiers_updated_at = clampFutureTimestamp(
      incoming.identifiers_updated_at as string,
      serverNowMs,
    );
  } else if (existing !== undefined) {
    merged.identifiers_updated_at = existing.identifiers_updated_at ?? null;
  } else {
    merged.identifiers_updated_at = incoming.identifiers_updated_at ?? null;
  }
  const fullDigits = ((merged.card_number as string) ||
    (merged.account_number as string)).replace(/\D/g, "");
  if (fullDigits.length > 4) {
    merged.account_number_last4 = fullDigits.slice(-4);
  } else if (
    merged.account_number_last4 === undefined ||
    merged.account_number_last4 === null
  ) {
    merged.account_number_last4 = existing?.account_number_last4 ?? null;
  }
  return merged;
}

function validateTransaction(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(
    payload,
    TRANSACTION_KEYS,
    where,
    TRANSACTION_REQUIRED,
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isUuid(payload.bank_account_id)) {
    return `${where}: bank_account_id must be a uuid`;
  }
  const docKind = payload.kind ?? "transaction";
  if (!["transaction", "opening", "adjustment"].includes(docKind as string)) {
    return `${where}: kind must be transaction, opening or adjustment`;
  }
  if (
    !isInt(payload.amount_rial) ||
    (docKind === "transaction" && payload.amount_rial === 0)
  ) {
    return `${where}: amount_rial must be a non-zero integer for transactions`;
  }
  const balance = payload.balance_rial;
  if (balance !== null && !isIntIn(balance, -MAX_SAFE_INT, MAX_SAFE_INT)) {
    return `${where}: balance_rial must be an integer or null`;
  }
  if (payload.direction !== "in" && payload.direction !== "out") {
    return `${where}: direction must be 'in' or 'out'`;
  }
  // Sign and direction must agree (F-25 business invariant):
  // the client derives direction from the signed amount, so a
  // mismatch is poison that would flip money on the other
  // device.
  if (
    payload.amount_rial !== 0 &&
    (payload.amount_rial > 0) !== (payload.direction === "in")
  ) {
    return `${where}: direction must match the sign of amount_rial`;
  }
  const smsHash = payload.sms_hash;
  if (smsHash !== null && !isValidSmsHash(smsHash)) {
    return `${where}: sms_hash must be a doc- document id or null`;
  }
  const occurredAt = payload.occurred_at;
  if (occurredAt !== null && !isIsoTimestamp(occurredAt)) {
    return `${where}: occurred_at must be an ISO timestamp or null`;
  }
  for (
    const key of [
      "reason",
      "reason_kind",
      "reason_person_name",
      "reason_person_id",
      "related_transaction_id",
      "property_id",
      "deal_id",
      "due_id",
      "source",
      "description",
    ]
  ) {
    if (payload[key] !== undefined && !isText(payload[key])) {
      return `${where}: ${key} must be text`;
    }
  }
  for (const key of ["property_id", "deal_id", "due_id"]) {
    const value = payload[key];
    if (
      typeof value === "string" && value !== "" && !isUuid(value)
    ) {
      return `${where}: ${key} must be a uuid or empty text`;
    }
  }
  const related = payload.related_transaction_id;
  if (
    typeof related === "string" && related !== "" &&
    !isValidSmsHash(related)
  ) {
    return `${where}: related_transaction_id must be a doc- document id or empty text`;
  }
  if (
    payload.source !== undefined &&
    payload.source !== "sms" && payload.source !== "manual"
  ) {
    return `${where}: source must be 'sms' or 'manual'`;
  }
  for (const key of ["is_own_transfer", "rejected"]) {
    if (payload[key] !== undefined && typeof payload[key] !== "boolean") {
      return `${where}: ${key} must be a boolean`;
    }
  }
  if (
    payload.reason_requested !== undefined &&
    payload.reason_requested !== null &&
    typeof payload.reason_requested !== "boolean"
  ) {
    return `${where}: reason_requested must be a boolean or null`;
  }
  if (
    payload.metadata_updated_at !== undefined &&
    payload.metadata_updated_at !== null &&
    !isClockTimestamp(payload.metadata_updated_at)
  ) {
    return `${where}: metadata_updated_at must be an ISO timestamp or null`;
  }
  return null;
}

function validateProperty(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(
    payload,
    PROPERTY_KEYS,
    where,
    PROPERTY_KEYS.filter((k) => k !== "owner_person_id"),
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isNonEmptyText(payload.code, MAX_SHORT_CHARS)) {
    return `${where}: code must be non-empty text`;
  }
  if (
    !["apartment", "house", "land", "shop", "office", "garden", "other"]
      .includes(payload.type as string)
  ) return `${where}: type is not a known property type`;
  if (payload.purpose !== "sale" && payload.purpose !== "rent") {
    return `${where}: purpose must be 'sale' or 'rent'`;
  }
  if (
    !["available", "sold", "rented", "archived"].includes(
      payload.status as string,
    )
  ) return `${where}: status is not a known property status`;
  for (
    const key of [
      "title",
      "province",
      "city",
      "address",
      "deed_status",
      "land_kind",
      "apartment_scope",
      "owner_name",
      "owner_phone",
      "description",
    ]
  ) {
    if (!isText(payload[key])) {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    payload.owner_person_id !== undefined &&
    !isText(payload.owner_person_id, MAX_SHORT_CHARS)
  ) {
    return `${where}: owner_person_id must be text`;
  }
  if (!isOptNumberIn(payload.area_sqm, 0, 1e9)) {
    return `${where}: area_sqm must be a number >= 0 or null`;
  }
  if (!isOptNumberIn(payload.latitude, -90, 90)) {
    return `${where}: latitude must be between -90 and 90 or null`;
  }
  if (!isOptNumberIn(payload.longitude, -180, 180)) {
    return `${where}: longitude must be between -180 and 180 or null`;
  }
  // Floor may be negative (basement); the rest are counts.
  if (!isOptInt(payload.floor, -100, 1000)) {
    return `${where}: floor must be an integer or null`;
  }
  for (
    const key of ["rooms", "total_floors", "units_per_floor"]
  ) {
    if (!isOptInt(payload[key], 0, 100_000)) {
      return `${where}: ${key} must be an integer >= 0 or null`;
    }
  }
  // Jalali (~1300-1450) or Gregorian year; 0/null = unknown.
  if (!isOptInt(payload.year_built, 0, 3000)) {
    return `${where}: year_built must be an integer >= 0 or null`;
  }
  for (
    const key of [
      "price_per_metre_rial",
      "total_price_rial",
      "rent_deposit_rial",
      "monthly_rent_rial",
    ]
  ) {
    if (!isOptInt(payload[key], 0)) {
      return `${where}: ${key} must be an integer >= 0 or null`;
    }
  }
  if (
    !Array.isArray(payload.photo_urls) ||
    payload.photo_urls.length > MAX_PHOTO_URLS ||
    !payload.photo_urls.every((item) => isValidPhotoRef(item))
  ) {
    return `${where}: photo_urls must be an array of photo references`;
  }
  if (
    !isClockTimestamp(payload.created_at) ||
    !isClockTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  return null;
}

function validateDeal(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(
    payload,
    DEAL_KEYS,
    where,
    DEAL_KEYS.filter(
      (k) => k !== "buyer_person_id" && k !== "seller_person_id",
    ),
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isOptUuid(payload.property_id)) {
    return `${where}: property_id must be a uuid or null`;
  }
  if (!["buy", "sell", "rent"].includes(payload.kind as string)) {
    return `${where}: kind must be 'buy', 'sell' or 'rent'`;
  }
  if (!isIntIn(payload.final_price_rial, 0, MAX_SAFE_INT)) {
    return `${where}: final_price_rial must be an integer >= 0`;
  }
  if (!isIntIn(payload.total_commission_rial, 0, MAX_SAFE_INT)) {
    return `${where}: total_commission_rial must be an integer >= 0`;
  }
  if (
    !["draft", "active", "completed", "cancelled"].includes(
      payload.status as string,
    )
  ) return `${where}: status is not a known deal status`;
  for (const key of ["property_code", "buyer_name", "seller_name", "notes"]) {
    if (!isText(payload[key])) {
      return `${where}: ${key} must be text`;
    }
  }
  for (const key of ["buyer_person_id", "seller_person_id"]) {
    if (payload[key] !== undefined && !isText(payload[key], MAX_SHORT_CHARS)) {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    !Array.isArray(payload.receipts) ||
    payload.receipts.length > MAX_LIST_ITEMS
  ) {
    return `${where}: receipts must be an array`;
  }
  for (const receipt of payload.receipts as unknown[]) {
    if (!isRecord(receipt)) return `${where}: each receipt must be an object`;
    for (const key of Object.keys(receipt)) {
      if (
        !["id", "amountRial", "dateMillis", "kind", "note", "transactionId"]
          .includes(key)
      ) return `${where}: receipt has unexpected field '${key}'`;
    }
    if (!isInt(receipt.amountRial) || receipt.amountRial <= 0) {
      return `${where}: receipt amountRial must be a positive integer`;
    }
    if (
      receipt.dateMillis !== undefined && !isDateMillis(receipt.dateMillis)
    ) {
      return `${where}: receipt dateMillis must be an integer timestamp`;
    }
    if (receipt.id !== undefined && !isText(receipt.id, MAX_SHORT_CHARS)) {
      return `${where}: receipt id must be text`;
    }
    if (
      receipt.kind !== undefined &&
      !["receipt", "cheque", "installment", "bank", "paid"].includes(
        receipt.kind as string,
      )
    ) return `${where}: receipt kind is not a known receipt kind`;
    if (receipt.note !== undefined && !isText(receipt.note)) {
      return `${where}: receipt note must be text`;
    }
    if (
      receipt.transactionId !== undefined &&
      !(isText(receipt.transactionId, MAX_SHORT_CHARS) &&
        (receipt.transactionId === "" ||
          isValidSmsHash(receipt.transactionId)))
    ) {
      return `${where}: receipt transactionId must be a doc- document id or empty text`;
    }
  }
  if (!isOptIso(payload.completed_at)) {
    return `${where}: completed_at must be an ISO timestamp or null`;
  }
  if (
    !isClockTimestamp(payload.created_at) ||
    !isClockTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  return null;
}

function validateObligation(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(
    payload,
    OBLIGATION_KEYS,
    where,
    OBLIGATION_REQUIRED,
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!["cheque", "installment", "debt"].includes(payload.kind as string)) {
    return `${where}: kind must be 'cheque', 'installment' or 'debt'`;
  }
  if (!isNonEmptyText(payload.title)) {
    return `${where}: title must be non-empty text`;
  }
  if (!isInt(payload.amount_rial) || payload.amount_rial <= 0) {
    return `${where}: amount_rial must be a positive integer`;
  }
  if (
    !isInt(payload.paid_rial) || payload.paid_rial < 0 ||
    payload.paid_rial > payload.amount_rial
  ) return `${where}: paid_rial must be an integer between 0 and amount_rial`;
  if (!isIsoTimestamp(payload.due_date)) {
    return `${where}: due_date must be an ISO timestamp`;
  }
  if (!isOptUuid(payload.deal_id)) {
    return `${where}: deal_id must be a uuid or null`;
  }
  if (
    payload.property_id !== undefined && !isOptUuid(payload.property_id)
  ) {
    return `${where}: property_id must be a uuid or null`;
  }
  if (
    payload.person_id !== undefined &&
    !isText(payload.person_id, MAX_SHORT_CHARS)
  ) {
    return `${where}: person_id must be text`;
  }
  if (
    payload.source_transaction_id !== undefined &&
    !(isText(payload.source_transaction_id, MAX_SHORT_CHARS) &&
      (payload.source_transaction_id === "" ||
        isValidSmsHash(payload.source_transaction_id)))
  ) {
    return `${where}: source_transaction_id must be a doc- document id or empty text`;
  }
  if (
    !["pending", "partial", "settled", "bounced"].includes(
      payload.status as string,
    )
  ) return `${where}: status is not a known obligation status`;
  // person_name/notes were not type-checked before: a
  // non-string notes crashed the direction promotion below at
  // startsWith and 500'd the whole batch (F-25).
  for (const key of ["person_name", "notes"]) {
    if (!isText(payload[key])) {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    !isClockTimestamp(payload.created_at) ||
    !isClockTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  for (const key of ["cheque_number", "bank_name"]) {
    if (payload[key] !== undefined && !isText(payload[key], MAX_SHORT_CHARS)) {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    payload.installment_count !== undefined &&
    !isIntIn(payload.installment_count, 0, 100_000)
  ) {
    return `${where}: installment_count must be an integer >= 0`;
  }
  if (
    payload.direction !== undefined &&
    payload.direction !== "payable" &&
    payload.direction !== "receivable"
  ) {
    return `${where}: direction must be 'payable' or 'receivable'`;
  }
  if (payload.settlements !== undefined) {
    if (
      !Array.isArray(payload.settlements) ||
      payload.settlements.length > MAX_LIST_ITEMS
    ) {
      return `${where}: settlements must be an array`;
    }
    for (const settlement of payload.settlements as unknown[]) {
      if (!isRecord(settlement)) {
        return `${where}: each settlement must be an object`;
      }
      for (const key of Object.keys(settlement)) {
        if (!["amountRial", "dateMillis", "transactionId"].includes(key)) {
          return `${where}: settlement has unexpected field '${key}'`;
        }
      }
      if (!isInt(settlement.amountRial) || settlement.amountRial <= 0) {
        return `${where}: settlement amountRial must be a positive integer`;
      }
      if (!isDateMillis(settlement.dateMillis)) {
        return `${where}: settlement dateMillis must be an integer timestamp`;
      }
      if (
        settlement.transactionId !== undefined &&
        !(isText(settlement.transactionId, MAX_SHORT_CHARS) &&
          (settlement.transactionId === "" ||
            isValidSmsHash(settlement.transactionId)))
      ) {
        return `${where}: settlement transactionId must be a doc- document id or empty text`;
      }
    }
  }
  return null;
}

function validatePersonalAsset(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(
    payload,
    PERSONAL_ASSET_KEYS,
    where,
    PERSONAL_ASSET_REQUIRED,
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (
    !["gold", "coin", "dollar", "cash", "other"].includes(
      payload.kind as string,
    )
  ) return `${where}: kind must be a known asset kind`;
  if (!isNonEmptyText(payload.name)) {
    return `${where}: name must be non-empty text`;
  }
  if (
    typeof payload.amount !== "number" ||
    !Number.isFinite(payload.amount) ||
    payload.amount < 0 || payload.amount > 1e15
  ) {
    return `${where}: amount must be a number >= 0`;
  }
  if (!isOptInt(payload.purchase_price_rial, 0)) {
    return `${where}: purchase_price_rial must be an integer >= 0 or null`;
  }
  if (!isOptIso(payload.purchase_at)) {
    return `${where}: purchase_at must be an ISO timestamp or null`;
  }
  if (!isOptInt(payload.estimated_sale_price_rial, 0)) {
    return `${where}: estimated_sale_price_rial must be an integer >= 0 or null`;
  }
  for (
    const key of [
      "unit",
      "rate_key",
      "description",
      "last_quantity_change_reason",
    ]
  ) {
    if (!isText(payload[key])) {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    payload.property_kind !== undefined &&
    !isText(payload.property_kind, MAX_SHORT_CHARS)
  ) {
    return `${where}: property_kind must be text`;
  }
  if (
    !isClockTimestamp(payload.created_at) ||
    !isClockTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  return null;
}

function validateJournalEntry(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(
    payload,
    JOURNAL_ENTRY_KEYS,
    where,
    JOURNAL_ENTRY_REQUIRED,
  );
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (
    payload.updated_at !== undefined &&
    !isClockTimestamp(payload.updated_at)
  ) {
    return `${where}: updated_at must be an ISO timestamp`;
  }
  if (!isIsoTimestamp(payload.date)) {
    return `${where}: date must be an ISO timestamp`;
  }
  if (!["income", "expense", "transfer"].includes(payload.kind as string)) {
    return `${where}: kind must be 'income', 'expense' or 'transfer'`;
  }
  if (!isOptUuid(payload.deal_id)) {
    return `${where}: deal_id must be a uuid or null`;
  }
  if (
    payload.transaction_id !== undefined &&
    !(isText(payload.transaction_id, MAX_SHORT_CHARS) &&
      (payload.transaction_id === "" ||
        isValidSmsHash(payload.transaction_id)))
  ) {
    return `${where}: transaction_id must be a doc- document id or empty text`;
  }
  if (!isText(payload.description)) {
    return `${where}: description must be text`;
  }
  if (
    !Array.isArray(payload.lines) || payload.lines.length < 2 ||
    payload.lines.length > MAX_LIST_ITEMS
  ) {
    return `${where}: lines must be an array of at least two lines`;
  }
  let debits = 0;
  let credits = 0;
  for (const line of payload.lines as unknown[]) {
    if (!isRecord(line)) return `${where}: each line must be an object`;
    for (const key of Object.keys(line)) {
      if (!["account", "debitRial", "creditRial"].includes(key)) {
        return `${where}: line has unexpected field '${key}'`;
      }
    }
    if (!isNonEmptyText(line.account, MAX_SHORT_CHARS)) {
      return `${where}: each line needs a non-empty account`;
    }
    if (!isInt(line.debitRial) || line.debitRial < 0) {
      return `${where}: line debitRial must be an integer >= 0`;
    }
    if (!isInt(line.creditRial) || line.creditRial < 0) {
      return `${where}: line creditRial must be an integer >= 0`;
    }
    const oneSided = (line.debitRial > 0 && line.creditRial === 0) ||
      (line.creditRial > 0 && line.debitRial === 0);
    if (!oneSided) {
      return `${where}: each line must be one-sided (debit or credit only)`;
    }
    debits += line.debitRial;
    credits += line.creditRial;
    if (!Number.isSafeInteger(debits) || !Number.isSafeInteger(credits)) {
      return `${where}: journal entry amounts are too large`;
    }
  }
  if (debits <= 0 || debits !== credits) {
    return `${where}: journal entry must balance (debits equal credits, both positive)`;
  }
  if (!isClockTimestamp(payload.created_at)) {
    return `${where}: created_at must be an ISO timestamp`;
  }
  return null;
}

function validateReminder(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(payload, REMINDER_KEYS, where);
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isNonEmptyText(payload.title)) {
    return `${where}: title must be non-empty text`;
  }
  if (!isIsoTimestamp(payload.due_date)) {
    return `${where}: due_date must be an ISO timestamp`;
  }
  if (typeof payload.done !== "boolean") {
    return `${where}: done must be a boolean`;
  }
  if (
    !isClockTimestamp(payload.created_at) ||
    !isClockTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  return null;
}

function validateTrashRecord(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(payload, TRASH_RECORD_KEYS, where);
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  // The kinds the client mints (TrashRecord in
  // lib/phase5/phase5_models.dart, plus 'reminder'/'asset'
  // spellings older builds used).
  if (
    ![
      "property",
      "person",
      "deal",
      "obligation",
      "asset",
      "personal_asset",
      "journal",
      "journal_entry",
      "reminder",
    ].includes(payload.kind as string)
  ) {
    return `${where}: kind is not a known trash kind`;
  }
  if (!isNonEmptyText(payload.entity_id, MAX_SHORT_CHARS)) {
    return `${where}: entity_id must be non-empty text`;
  }
  if (!isRecord(payload.data)) return `${where}: data must be an object`;
  // F-30: local absolute photo paths never sync. The client
  // strips them too; this is the server guarantee for old or
  // modified clients. Storage references (photoUrls) stay, so
  // a restore on the other device still finds the photos.
  delete payload.data.photoPaths;
  delete payload.data.photo_paths;
  // The snapshot is one deleted record; bound its size and
  // nesting so it cannot carry an arbitrary blob to the other
  // device (F-25).
  if (JSON.stringify(payload.data).length > MAX_TRASH_DATA_BYTES) {
    return `${where}: data is too large`;
  }
  if (!isClockTimestamp(payload.deleted_at)) {
    return `${where}: deleted_at must be an ISO timestamp`;
  }
  if (!isText(payload.reason)) {
    return `${where}: reason must be text`;
  }
  return null;
}

/// A delete entry removes one server row: payload {table, id}.
/// The table must be a Phase 5 table and the id must be the same
/// uuid as the entry's entity_id, so a mistyped entry can never
/// delete the wrong row (D-029).
function validateDelete(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(payload, DELETE_KEYS, where);
  if (keyError) return keyError;
  if (!(DELETE_TABLES as readonly string[]).includes(payload.table as string)) {
    return `${where}: table must be one of ${DELETE_TABLES.join(", ")}`;
  }
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  return null;
}

/**
 * Deduplicates upsert rows by id, keeping the LAST occurrence
 * (the later entry in the batch is the newer write). Postgres
 * rejects one upsert statement that touches the same row
 * twice, and the duplicates are real batch entries, so the
 * caller counts them as skipped: applied + skipped still
 * covers the whole batch (R-341).
 */
function dedupeById(
  rows: JsonObject[],
): { rows: JsonObject[]; duplicates: number } {
  const byId = new Map<string, JsonObject>();
  for (const row of rows) {
    byId.set(row.id as string, row);
  }
  return { rows: [...byId.values()], duplicates: rows.length - byId.size };
}

/**
 * How far ahead of server time a client conflict timestamp may
 * lie before it is clamped (R-357). Matches the device-proof
 * window: a correctly set clock never exceeds it, a skewed one
 * is pulled back to server time instead of winning forever.
 */
export const MAX_FUTURE_SKEW_MS = 300_000;

/**
 * Clamps a client conflict timestamp to server time when it
 * lies further in the future than [MAX_FUTURE_SKEW_MS]
 * (R-357). Past timestamps pass through unchanged: an old edit
 * arriving late still loses to a newer stored one, exactly as
 * before. Exported for unit tests.
 */
export function clampFutureTimestamp(
  value: string,
  serverNowMs: number,
): string {
  const parsed = Date.parse(value);
  if (Number.isNaN(parsed) || parsed <= serverNowMs + MAX_FUTURE_SKEW_MS) {
    return value;
  }
  return new Date(serverNowMs).toISOString();
}

/**
 * True ONLY when the sync_ingest_apply RPC itself does not
 * exist yet (migration not applied), in the exact shapes
 * PostgREST/Postgres report that (audit F-23):
 * - PGRST202 "Could not find the function
 *   public.sync_ingest_apply(...) in the schema cache", or
 * - 42883 "function public.sync_ingest_apply(jsonb) does not
 *   exist".
 * A bare 42883 is NOT enough: the same code is raised for an
 * undefined function INSIDE sync_ingest_apply, and schema-cache
 * drift for some other object must not silently downgrade the
 * batch to non-atomic sequential writes. Only the exact
 * missing-function shape may fall back; anything else is a
 * real failure and the batch applied nothing.
 */
export function isMissingRpcError(error: unknown): boolean {
  if (!isRecord(error)) return false;
  const message = typeof error.message === "string" ? error.message : "";
  if (error.code === "PGRST202") {
    return message.includes("sync_ingest_apply") &&
      message.includes("schema cache");
  }
  if (error.code === "42883") {
    return /function (public\.)?sync_ingest_apply\(jsonb\) does not exist/
      .test(message);
  }
  return false;
}

/**
 * The sync-ingest handler, exported for unit tests with a
 * mocked Supabase client (R-341). [supabase] is the
 * service_role client, or null when the server is not
 * configured. Top-level guard (F-25): any unexpected throw
 * becomes a generic 500 — never an uncaught crash with
 * internals in the response.
 */
export async function handleRequest(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response> {
  try {
    return await handleRequestInner(req, supabase);
  } catch (error) {
    logServerError("sync-ingest: unhandled error", error);
    return jsonResponse(500, {
      applied: 0,
      skipped: 0,
      errors: ["internal error"],
    });
  }
}

async function handleRequestInner(
  req: Request,
  // deno-lint-ignore no-explicit-any
  supabase: any,
): Promise<Response> {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204 });
  }
  if (req.method !== "POST") {
    return jsonResponse(405, {
      applied: 0,
      skipped: 0,
      errors: ["only POST is allowed"],
    });
  }

  const auth = req.headers.get("Authorization");
  if (auth === null || !auth.startsWith("Bearer ") || auth.length < 10) {
    return jsonResponse(401, {
      applied: 0,
      skipped: 0,
      errors: ["missing Authorization Bearer token"],
    });
  }

  if (supabase === null) {
    return jsonResponse(500, {
      applied: 0,
      skipped: 0,
      errors: ["server is not configured"],
    });
  }

  // Device authentication (D-033): the proof is computed over the
  // exact raw body bytes, so the body is read as text first.
  // The read is size-capped (R-341) before anything hashes it.
  const rawBody = await readBodyWithLimit(req, MAX_BODY_BYTES);
  if (rawBody === null) {
    return jsonResponse(413, {
      applied: 0,
      skipped: 0,
      errors: ["request body is too large"],
    });
  }
  const deviceCheck = await verifyDeviceAuth(
    req,
    supabase,
    rawBody,
    SYNC_INGEST_PATH,
  );
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      applied: 0,
      skipped: 0,
      errors: [deviceCheck.error ?? "device authentication failed"],
    });
  }

  // F-24 wipe guard: no ingest lands while a wipe is in
  // progress. 409 is retryable; the entries stay queued.
  if (await isWipeInProgress(supabase)) {
    return jsonResponse(409, {
      applied: 0,
      skipped: 0,
      ...wipeInProgressBody(),
    });
  }

  let body: unknown;
  try {
    body = JSON.parse(rawBody);
  } catch {
    return jsonResponse(400, {
      applied: 0,
      skipped: 0,
      errors: ["request body must be valid JSON"],
    });
  }
  if (!isRecord(body)) {
    return jsonResponse(400, {
      applied: 0,
      skipped: 0,
      errors: ["request body must be an object with an 'entries' array"],
    });
  }
  const entries = body.entries;
  if (!Array.isArray(entries)) {
    return jsonResponse(400, {
      applied: 0,
      skipped: 0,
      errors: ["'entries' must be an array"],
    });
  }
  if (entries.length > MAX_ENTRIES) {
    return jsonResponse(400, {
      applied: 0,
      skipped: 0,
      errors: [
        `'entries' must contain at most ${MAX_ENTRIES} entries ` +
        `(got ${entries.length}); send smaller batches`,
      ],
    });
  }

  // Validate EVERY entry before writing anything. One bad entry
  // rejects the whole request; nothing is partially applied.
  const errors: string[] = [];
  const bankAccounts: JsonObject[] = [];
  const transactions: JsonObject[] = [];
  const properties: JsonObject[] = [];
  const deals: JsonObject[] = [];
  const obligations: JsonObject[] = [];
  const personalAssets: JsonObject[] = [];
  const journalEntries: JsonObject[] = [];
  const trashRecords: JsonObject[] = [];
  const reminders: JsonObject[] = [];
  const deletes: JsonObject[] = [];
  const validators: Record<
    string,
    (payload: JsonObject, where: string) => string | null
  > = {
    bank_account: validateBankAccount,
    transaction: validateTransaction,
    property: validateProperty,
    deal: validateDeal,
    obligation: validateObligation,
    personal_asset: validatePersonalAsset,
    journal_entry: validateJournalEntry,
    trash_record: validateTrashRecord,
    reminder: validateReminder,
    delete: validateDelete,
  };
  const buckets: Record<string, JsonObject[]> = {
    bank_account: bankAccounts,
    transaction: transactions,
    property: properties,
    deal: deals,
    obligation: obligations,
    personal_asset: personalAssets,
    journal_entry: journalEntries,
    trash_record: trashRecords,
    reminder: reminders,
    delete: deletes,
  };
  // Entity -> table, for the in-batch order resolution below.
  const entityTables: Record<string, string> = {
    property: "properties",
    deal: "deals",
    obligation: "obligations",
    personal_asset: "personal_assets",
    journal_entry: "journal_entries",
    trash_record: "phase5_trash",
    reminder: "reminders",
  };
  // Accepted entries in batch order, for last-entry-wins
  // resolution of same-row upsert/delete pairs (F-12/F-22).
  const ordered: Array<{
    entity: string;
    table: string | null;
    id: string;
    payload: JsonObject;
  }> = [];
  entries.forEach((entry, index) => {
    const where = `entries[${index}]`;
    if (!isRecord(entry)) {
      errors.push(`${where}: entry must be an object`);
      return;
    }
    const validator = typeof entry.entity === "string"
      ? validators[entry.entity]
      : undefined;
    if (!validator) {
      errors.push(
        `${where}: entity must be one of ${Object.keys(validators).join(", ")}`,
      );
      return;
    }
    if (!isUuid(entry.entity_id)) {
      errors.push(`${where}: entity_id must be a uuid`);
      return;
    }
    if (!isRecord(entry.payload)) {
      errors.push(`${where}: payload must be an object`);
      return;
    }
    const payload = entry.payload;
    // UUID case normalisation (F-25): Postgres uuids are
    // case-insensitive, JS string keys are not — the same row
    // sent upper- and lowercase must deduplicate as one row,
    // not 500 the batch on a primary-key clash. Every uuid
    // field is lowercased at intake.
    const entityId = (entry.entity_id as string).toLowerCase();
    for (
      const key of [
        "id",
        "bank_account_id",
        "property_id",
        "deal_id",
        "due_id",
      ]
    ) {
      if (typeof payload[key] === "string" && isUuid(payload[key])) {
        payload[key] = (payload[key] as string).toLowerCase();
      }
    }
    // entity_id must equal payload.id for EVERY entity, not
    // just deletes (F-25), so a mistyped entry can never write
    // or delete the wrong row.
    if (payload.id !== entityId) {
      errors.push(`${where}: payload id must equal entity_id`);
      return;
    }
    const error = validator(payload, where);
    if (error) {
      errors.push(error);
      return;
    }
    buckets[entry.entity as string].push(payload);
    ordered.push({
      entity: entry.entity as string,
      table: entry.entity === "delete"
        ? payload.table as string
        : entityTables[entry.entity as string] ?? null,
      id: entityId,
      payload,
    });
  });
  if (errors.length > 0) {
    return jsonResponse(400, { applied: 0, skipped: 0, errors });
  }

  // In-batch order (F-12 server half, F-22): several entries
  // for the same row — upsert/delete in any order, or repeated
  // upserts — resolve last-entry-wins. Earlier entries for the
  // row are dropped and count as skipped, so applied + skipped
  // still covers the batch. Delete-then-upsert ends present
  // (a restore), upsert-then-delete ends deleted, regardless
  // of the dependency order the plan applies in. Bank accounts
  // and transactions have no delete entity and keep their own
  // deduplication below.
  let orderSkipped = 0;
  {
    const lastIndexByRow = new Map<string, number>();
    ordered.forEach((op, index) => {
      if (op.table !== null) {
        lastIndexByRow.set(`${op.table}:${op.id}`, index);
      }
    });
    const superseded = new Set<JsonObject>();
    ordered.forEach((op, index) => {
      if (
        op.table !== null &&
        lastIndexByRow.get(`${op.table}:${op.id}`) !== index
      ) {
        superseded.add(op.payload);
        orderSkipped += 1;
      }
    });
    if (superseded.size > 0) {
      for (const bucket of Object.values(buckets)) {
        for (let i = bucket.length - 1; i >= 0; i--) {
          if (superseded.has(bucket[i])) bucket.splice(i, 1);
        }
      }
    }
  }

  // A transaction references a bank account through a foreign key.
  // Check the referenced accounts exist (in the database or in this
  // same batch) before writing, so a bad reference fails the whole
  // request instead of leaving half-applied bank accounts behind.
  if (transactions.length > 0) {
    const batchAccountIds = new Set(
      bankAccounts.map((account) => account.id as string),
    );
    const referencedIds = [
      ...new Set(
        transactions.map((tx) => tx.bank_account_id as string),
      ),
    ].filter((id) => !batchAccountIds.has(id));
    if (referencedIds.length > 0) {
      const { data, error } = await supabase
        .from("bank_accounts")
        .select("id")
        .in("id", referencedIds);
      if (error) {
        logServerError("sync-ingest: failed to check bank accounts", error);
        return jsonResponse(500, {
          applied: 0,
          skipped: 0,
          errors: ["failed to check bank accounts"],
        });
      }
      const existingIds = new Set(
        (data ?? []).map((row: JsonObject) => row.id as string),
      );
      const missing = referencedIds.filter((id) => !existingIds.has(id));
      if (missing.length > 0) {
        return jsonResponse(400, {
          applied: 0,
          skipped: 0,
          errors: missing.map(
            (id) => `transaction references unknown bank_account_id ${id}`,
          ),
        });
      }
    }
  }

  // Phase 5 references: a deal's property must exist (in the
  // database or in this same batch); an obligation's or journal
  // entry's deal must exist the same way. A bad reference fails
  // the whole request instead of leaving half-applied rows behind.
  async function checkReferences(
    table: string,
    ids: string[],
    batchIds: Set<string>,
    label: string,
  ): Promise<{ status: number; message: string } | null> {
    const missing = [...new Set(ids.filter((id) => !batchIds.has(id)))];
    if (missing.length === 0) return null;
    const { data, error } = await supabase.from(table).select("id").in(
      "id",
      missing,
    );
    if (error) {
      logServerError(`sync-ingest: failed to check ${label}`, error);
      return { status: 500, message: `failed to check ${label}` };
    }
    const existing = new Set(
      (data ?? []).map((row: JsonObject) => row.id as string),
    );
    const unknown = missing.filter((id) => !existing.has(id));
    if (unknown.length > 0) {
      return {
        status: 400,
        message: `unknown ${label}: ${unknown.join(", ")}`,
      };
    }
    return null;
  }
  const propertyIds = new Set(properties.map((p) => p.id as string));
  const dealIds = new Set(deals.map((d) => d.id as string));
  const dealPropertyRefs = deals
    .map((d) => d.property_id as string | null)
    .filter((id): id is string => id !== null);
  const dealRefs = [
    ...obligations.map((o) => o.deal_id as string | null),
    ...journalEntries.map((j) => j.deal_id as string | null),
  ].filter((id): id is string => id !== null);
  const refError = (await checkReferences(
    "properties",
    dealPropertyRefs,
    propertyIds,
    "property_id",
  )) ??
    (await checkReferences("deals", dealRefs, dealIds, "deal_id"));
  if (refError) {
    return jsonResponse(refError.status, {
      applied: 0,
      skipped: 0,
      errors: [refError.message],
    });
  }

  // Bank-account merge (R-353): read the stored rows first so
  // absent/empty/last-4 identifier fields from an older or
  // less-informed client keep the stored full numbers (and the
  // stored expiry/threshold). Duplicates inside the batch merge
  // sequentially, so a later stale copy cannot undo an earlier
  // fuller one. A read failure writes nothing.
  if (bankAccounts.length > 0) {
    const ids = [...new Set(bankAccounts.map((row) => row.id as string))];
    let { data, error } = await supabase
      .from("bank_accounts")
      .select(
        "id, bank_name, balance_rial, balance_updated_at, " +
          "account_number_last4, holder_name, expiry, " +
          "low_balance_threshold_rial, " +
          "card_number, account_number, sheba, identifiers_updated_at, " +
          "details_updated_at, account_clue, sender, " +
          "ledger_account_id, last_sms_at, created_at",
      )
      .in("id", ids);
    if (error && isRecord(error) && error.code === "42703") {
      // balance_updated_at does not exist yet (migration
      // 20261215000002 not applied): read without it and let
      // the merge treat the stored balance clock as unknown.
      logServerError(
        "sync-ingest: balance_updated_at column missing, " +
          "reading bank accounts without it",
        error,
      );
      ({ data, error } = await supabase
        .from("bank_accounts")
        .select(
          "id, bank_name, balance_rial, balance_updated_at, " +
            "account_number_last4, holder_name, expiry, " +
            "low_balance_threshold_rial, " +
            "card_number, account_number, sheba, identifiers_updated_at",
        )
        .in("id", ids));
      if (error && isRecord(error) && error.code === "42703") {
        ({ data, error } = await supabase
          .from("bank_accounts")
          .select(
            "id, bank_name, balance_rial, " +
              "account_number_last4, holder_name, expiry, " +
              "low_balance_threshold_rial, " +
              "card_number, account_number, sheba, identifiers_updated_at",
          )
          .in("id", ids));
      }
    }
    if (error) {
      logServerError("sync-ingest: failed to read bank accounts", error);
      return jsonResponse(500, {
        applied: 0,
        skipped: 0,
        errors: ["failed to read bank accounts"],
      });
    }
    const storedById = new Map<string, JsonObject>(
      (data ?? []).map((row: JsonObject) => [row.id as string, row]),
    );
    for (let i = 0; i < bankAccounts.length; i++) {
      const merged = mergeBankAccountRow(
        bankAccounts[i],
        storedById.get(bankAccounts[i].id as string),
      );
      bankAccounts[i] = merged;
      storedById.set(merged.id as string, merged);
    }
  }

  // --- Server reference time (R-357) ---------------------------
  // Conflict timestamps come from device clocks, which can be
  // skewed. A timestamp further in the future than the proof
  // window is clamped down to server time, so a device with its
  // clock set ahead cannot win every future edit; every written
  // row is also stamped with server_updated_at, and sync-pull
  // merges on that stamp when present. The response carries
  // server_time so the client can anchor its own clock.
  const serverNow = new Date();
  const serverNowMs = serverNow.getTime();
  const serverNowIso = serverNow.toISOString();
  const clampRow = (row: JsonObject, key: string) => {
    const value = row[key];
    if (typeof value === "string") {
      row[key] = clampFutureTimestamp(value, serverNowMs);
    }
  };
  for (
    const rows of [
      properties,
      deals,
      obligations,
      personalAssets,
      reminders,
    ]
  ) {
    for (const row of rows) {
      clampRow(row, "updated_at");
      row.server_updated_at = serverNowIso;
    }
  }
  // Journal entries and trash records carry the server stamp
  // too (migration 20261215000002); their conflict clocks
  // (created_at / deleted_at) are future-clamped like every
  // other conflict timestamp, so a skewed device cannot mint
  // a journal entry that wins forever.
  for (const row of journalEntries) {
    clampRow(row, "created_at");
    row.updated_at ??= row.created_at;
    clampRow(row, "updated_at");
    row.server_updated_at = serverNowIso;
  }
  for (const row of trashRecords) {
    clampRow(row, "deleted_at");
    row.server_updated_at = serverNowIso;
  }
  for (const row of bankAccounts) {
    clampRow(row, "identifiers_updated_at");
    clampRow(row, "balance_updated_at");
    clampRow(row, "details_updated_at");
    clampRow(row, "last_sms_at");
    row.balance_updated_at ??= null;
    row.details_updated_at ??= null;
    row.account_clue ??= "";
    row.sender ??= "";
    row.ledger_account_id ??= "";
    row.last_sms_at ??= null;
    row.server_updated_at = serverNowIso;
    // Complete row for the atomic plan (jsonb_populate_recordset
    // fills missing keys with NULL): created_at is excluded
    // from the RPC's conflict update, updated_at is the server
    // stamp. The sequential fallback strips created_at again so
    // it can never rewrite a stored creation time.
    row.created_at ??= serverNowIso;
    row.updated_at = serverNowIso;
  }
  for (const tx of transactions) {
    clampRow(tx, "metadata_updated_at");
  }

  let applied = 0;
  let skipped = orderSkipped;

  // Every failure from here on reports the REAL applied/skipped
  // counts (R-341). With the atomic RPC a failed batch applied
  // nothing and says so; in the sequential fallback earlier
  // steps may already have written rows, and claiming
  // applied:0/skipped:0 would lie to the retrying client. A
  // retry is safe either way — upserts by id and transaction
  // id/sms_hash uniqueness make re-sent entries skip instead of
  // duplicating.
  let fallbackUsed = false;
  const failWrite = (message: string): Response =>
    jsonResponse(500, {
      applied,
      skipped,
      errors: [message],
      server_time: serverNowIso,
      ...(fallbackUsed ? { fallback_used: true } : {}),
    });

  // Normalize optional R-352 fields (older clients omit them):
  // fill column defaults so a mixed batch upserts cleanly, and
  // promote the interim receivable notes marker (R-351) into
  // the real direction column for rows older builds send.
  for (const row of obligations) {
    row.cheque_number ??= "";
    row.bank_name ??= "";
    row.installment_count ??= 0;
    row.settlements ??= [];
    if (row.direction === undefined) {
      const notes = row.notes as string;
      if (notes === "[paradise:receivable]") {
        row.direction = "receivable";
        row.notes = "";
      } else if (notes.startsWith("[paradise:receivable]\n")) {
        row.direction = "receivable";
        row.notes = notes.slice("[paradise:receivable]\n".length);
      } else {
        row.direction = "payable";
      }
    }
  }
  for (const row of personalAssets) {
    row.property_kind ??= "";
  }

  // Last-write-wins pre-filter (audit F-10): a whole-row
  // upsert whose conflict clock is strictly older than the
  // stored clock is dropped here and counted skipped, so the
  // sequential fallback is protected too. The RPC re-checks
  // atomically inside its transaction (F-22), which is the
  // decision that counts under concurrency; this read only
  // keeps the common stale case (offline edit uploaded after
  // a newer one, quarantined retry, echo re-enqueue) out of
  // the plan entirely. Equal clocks pass: idempotent re-send
  // and journal deal-link clearing carry the same clock. A
  // stored future clock is compared clamped to server time,
  // mirroring the RPC. A read failure writes nothing.
  {
    const lwwTables: Array<{
      table: string;
      rows: JsonObject[];
      clock: string;
    }> = [
      { table: "properties", rows: properties, clock: "updated_at" },
      { table: "deals", rows: deals, clock: "updated_at" },
      { table: "obligations", rows: obligations, clock: "updated_at" },
      {
        table: "personal_assets",
        rows: personalAssets,
        clock: "updated_at",
      },
      { table: "journal_entries", rows: journalEntries, clock: "created_at" },
      { table: "phase5_trash", rows: trashRecords, clock: "deleted_at" },
      { table: "reminders", rows: reminders, clock: "updated_at" },
    ];
    for (const { table, rows, clock } of lwwTables) {
      if (rows.length === 0) continue;
      const ids = [...new Set(rows.map((row) => row.id as string))];
      const { data, error } = await supabase
        .from(table)
        .select(`id, ${clock}`)
        .in("id", ids);
      if (error) {
        logServerError(
          `sync-ingest: failed to read ${table} clocks`,
          error,
        );
        return failWrite(`failed to read ${table}`);
      }
      const storedClockById = new Map<string, number>();
      for (const stored of (data ?? []) as JsonObject[]) {
        const raw = stored[clock];
        if (typeof raw === "string") {
          storedClockById.set(
            stored.id as string,
            Math.min(Date.parse(raw), serverNowMs + MAX_FUTURE_SKEW_MS),
          );
        }
      }
      for (let i = rows.length - 1; i >= 0; i--) {
        const storedClock = storedClockById.get(rows[i].id as string);
        const incomingClock = Date.parse(rows[i][clock] as string);
        if (storedClock !== undefined && incomingClock < storedClock) {
          rows.splice(i, 1);
          skipped += 1;
        }
      }
    }
  }

  // Build the whole write plan BEFORE writing anything (R-357):
  // deduplicated upserts in dependency order, deduplicated
  // deletes, transaction metadata updates and fresh transaction
  // inserts. The plan then applies either atomically through
  // the sync_ingest_apply RPC (one transaction, all-or-nothing)
  // or, before migration 20261215000001 is applied, through
  // the previous sequential writes with honest partial counts.
  const upsertPlan: Array<{ table: string; rows: JsonObject[] }> = [];
  for (
    const { table, rows: batchRows } of [
      { table: "properties", rows: properties },
      { table: "deals", rows: deals },
      { table: "obligations", rows: obligations },
      { table: "personal_assets", rows: personalAssets },
      { table: "journal_entries", rows: journalEntries },
      { table: "phase5_trash", rows: trashRecords },
      { table: "reminders", rows: reminders },
      { table: "bank_accounts", rows: bankAccounts },
    ]
  ) {
    if (batchRows.length === 0) continue;
    const { rows, duplicates } = dedupeById(batchRows);
    skipped += duplicates;
    upsertPlan.push({ table, rows });
  }

  // Deletes run after the upserts: a batch that upserts and
  // then deletes the same row ends deleted, never resurrected.
  // Deleting a missing row is not an error (the row is already
  // gone), so it still counts as applied. A duplicate delete
  // in the same batch counts as skipped.
  const deletePlan: JsonObject[] = [];
  const seenDeletes = new Set<string>();
  for (const row of deletes) {
    const key = `${row.table as string}:${row.id as string}`;
    if (seenDeletes.has(key)) {
      skipped += 1;
      continue;
    }
    seenDeletes.add(key);
    deletePlan.push(row);
  }

  // Photo orphan cleanup (audit F-27/F-30): capture the
  // pre-apply photo lists so that, after a successful apply,
  // objects the property no longer lists are deleted from
  // Storage instead of lingering signable forever. A property
  // deleted into trash keeps its objects (restore must find
  // them; photo-url/public-share refuse them meanwhile because
  // the property row is gone) — they are deleted when the
  // trash row is purged. Cleanup failure never fails the sync:
  // the refs are already unlisted, so nothing can sign them,
  // and the next shrink/purge retries the removal.
  const photoPropertyIds = [
    ...new Set([
      ...properties.map((row) => row.id as string),
      ...deletePlan
        .filter((row) => row.table === "properties")
        .map((row) => row.id as string),
    ]),
  ];
  const prePhotoUrls = new Map<string, string[]>();
  if (photoPropertyIds.length > 0) {
    const { data } = await supabase
      .from("properties")
      .select("id, photo_urls")
      .in("id", photoPropertyIds);
    for (const row of (data ?? []) as JsonObject[]) {
      prePhotoUrls.set(
        row.id as string,
        Array.isArray(row.photo_urls) ? row.photo_urls as string[] : [],
      );
    }
  }
  const purgedTrashIds = deletePlan
    .filter((row) => row.table === "phase5_trash")
    .map((row) => row.id as string);
  const purgedTrashRefs: string[] = [];
  if (purgedTrashIds.length > 0) {
    const { data } = await supabase
      .from("phase5_trash")
      .select("id, kind, data")
      .in("id", purgedTrashIds);
    for (const row of (data ?? []) as JsonObject[]) {
      if (row.kind !== "property" || !isRecord(row.data)) continue;
      const urls = row.data.photoUrls;
      if (Array.isArray(urls)) {
        for (const ref of urls) {
          if (typeof ref === "string") purgedTrashRefs.push(ref);
        }
      }
    }
  }
  const cleanupOrphanPhotos = async (): Promise<void> => {
    try {
      const doomed = new Set<string>();
      const purgedPropertyIds = new Set(
        purgedTrashRefs
          .map((ref) => parsePropertyPhotoRef(ref)?.propertyId)
          .filter((id): id is string => id !== undefined),
      );
      const checkIds = [
        ...new Set([...photoPropertyIds, ...purgedPropertyIds]),
      ];
      const current = new Map<string, string[] | null>();
      if (checkIds.length > 0) {
        const { data, error } = await supabase
          .from("properties")
          .select("id, photo_urls")
          .in("id", checkIds);
        if (error) return;
        for (const id of checkIds) current.set(id, null);
        for (const row of (data ?? []) as JsonObject[]) {
          current.set(
            row.id as string,
            Array.isArray(row.photo_urls) ? row.photo_urls as string[] : [],
          );
        }
      }
      for (const [id, refs] of prePhotoUrls) {
        const now = current.get(id);
        if (now === null || now === undefined) {
          // Property gone: objects die only with the trash
          // purge, never while a restore is still possible.
          if (purgedPropertyIds.has(id)) {
            for (const ref of refs) doomed.add(ref);
          }
        } else {
          for (const ref of refs) {
            if (!now.includes(ref)) doomed.add(ref);
          }
        }
      }
      for (const ref of purgedTrashRefs) {
        const parsed = parsePropertyPhotoRef(ref);
        if (parsed === null) continue;
        const now = current.get(parsed.propertyId);
        if (now === null || now === undefined) {
          doomed.add(ref);
        } else if (!now.includes(ref)) {
          doomed.add(ref);
        }
      }
      const objectPaths = [...doomed]
        .map((ref) => parsePropertyPhotoRef(ref)?.objectPath)
        .filter((path): path is string => path !== undefined);
      if (objectPaths.length === 0) return;
      const { error } = await supabase.storage
        .from("property-photos")
        .remove(objectPaths);
      if (error) {
        logServerError(
          "sync-ingest: orphan photo cleanup failed",
          error,
        );
      }
    } catch (error) {
      logServerError("sync-ingest: orphan photo cleanup failed", error);
    }
  };

  const fresh: JsonObject[] = [];
  const metadataUpdates: Array<{ id: string; fields: JsonObject }> = [];
  if (transactions.length > 0) {
    // Deduplicate inside the batch first (R-341): the same id
    // or the same sms_hash twice in one upsert statement would
    // fail in Postgres instead of skipping honestly.
    const seenIds = new Set<string>();
    const seenHashes = new Set<string>();
    const uniqueTransactions: JsonObject[] = [];
    for (const tx of transactions) {
      const id = tx.id as string;
      const hash = tx.sms_hash as string | null;
      if (seenIds.has(id) || (hash !== null && seenHashes.has(hash))) {
        skipped += 1;
        continue;
      }
      seenIds.add(id);
      if (hash !== null) seenHashes.add(hash);
      uniqueTransactions.push(tx);
    }

    // Idempotency: a re-sent entry must be skipped, never fail. The
    // upsert's `onConflict: 'sms_hash'` alone is NOT enough — a
    // re-sent entry carries the same `id`, so it would violate the
    // primary key first and return 500. So check both keys up front:
    // skip entries whose id already exists (same entry retried) or
    // whose sms_hash already exists (same SMS, new id). The
    // onConflict below stays as a belt-and-braces guard for races.
    // The checks are parameterised .in() filters (R-341): the
    // old hand-built .or() string interpolated the raw sms_hash,
    // so a crafted value could break out of the filter.
    const txIds = uniqueTransactions.map((tx) => tx.id as string);
    const txHashes = uniqueTransactions
      .map((tx) => tx.sms_hash as string | null)
      .filter((hash): hash is string => hash !== null);
    const existingSelect = "id, sms_hash, metadata_updated_at, " +
      "amount_rial, " + TRANSACTION_METADATA_KEYS.join(", ");
    let byId = await supabase
      .from("transactions")
      .select(existingSelect)
      .in("id", txIds);
    if (byId.error && isRecord(byId.error) && byId.error.code === "42703") {
      // kind column missing (migration 20261215000003 not
      // applied): read without it; kind then defaults.
      byId = await supabase
        .from("transactions")
        .select(
          existingSelect.replace(", kind", "").replace(
            ", reason_person_id, reason_requested",
            "",
          ),
        )
        .in("id", txIds);
    }
    if (byId.error) {
      logServerError(
        "sync-ingest: failed to check existing transactions",
        byId.error,
      );
      return failWrite("failed to check existing transactions");
    }
    let existingRows: JsonObject[] = byId.data ?? [];
    if (txHashes.length > 0) {
      let byHash = await supabase
        .from("transactions")
        .select(existingSelect)
        .in("sms_hash", txHashes);
      if (
        byHash.error && isRecord(byHash.error) &&
        byHash.error.code === "42703"
      ) {
        byHash = await supabase
          .from("transactions")
          .select(
            existingSelect.replace(", kind", "").replace(
              ", reason_person_id, reason_requested",
              "",
            ),
          )
          .in("sms_hash", txHashes);
      }
      if (byHash.error) {
        logServerError(
          "sync-ingest: failed to check existing transactions",
          byHash.error,
        );
        return failWrite("failed to check existing transactions");
      }
      existingRows = [...existingRows, ...(byHash.data ?? [])];
    }
    const existingById = new Map<string, JsonObject>();
    const existingByHash = new Map<string, JsonObject>();
    for (const row of existingRows) {
      existingById.set(row.id as string, row);
      if (typeof row.sms_hash === "string") {
        existingByHash.set(row.sms_hash, row);
      }
    }
    for (const tx of uniqueTransactions) {
      const hash = tx.sms_hash as string | null;
      const existing = existingById.get(tx.id as string) ??
        (hash !== null ? existingByHash.get(hash) : undefined);
      if (!existing) {
        fresh.push(tx);
        continue;
      }
      // Existing row (R-352): the money columns never change,
      // but reason metadata updates last-write-wins on
      // metadata_updated_at. A payload without metadata (older
      // client) or with an older clock never overwrites what
      // is stored; an identical re-send counts as skipped. Both
      // clocks are clamped to server time first (R-357): a
      // stored future clock from a skewed device must not block
      // every later edit forever.
      const incomingClock = typeof tx.metadata_updated_at === "string"
        ? Date.parse(tx.metadata_updated_at)
        : NaN;
      const storedRaw = typeof existing.metadata_updated_at === "string"
        ? Date.parse(existing.metadata_updated_at)
        : NaN;
      const storedClock = Number.isNaN(storedRaw)
        ? NaN
        : Math.min(storedRaw, serverNowMs);
      if (
        Number.isNaN(incomingClock) ||
        (!Number.isNaN(storedClock) && incomingClock < storedClock)
      ) {
        skipped += 1;
        continue;
      }
      const fields: JsonObject = {};
      let changed = false;
      for (const key of TRANSACTION_METADATA_KEYS) {
        if (tx[key] === undefined) continue;
        // A null needs-reason stamp means legacy/unknown
        // (audit F-19): it must never erase a stored stamp.
        if (key === "reason_requested" && tx[key] === null) continue;
        fields[key] = tx[key];
        if (existing[key] !== tx[key]) changed = true;
      }
      // Opening/adjustment amount correction under the
      // metadata clock (audit F-17); transaction money never
      // changes. Direction follows the corrected sign.
      if (
        (tx.kind === "opening" || tx.kind === "adjustment") &&
        typeof tx.amount_rial === "number"
      ) {
        fields.amount_rial = tx.amount_rial;
        fields.direction = tx.amount_rial >= 0 ? "in" : "out";
        if (existing.amount_rial !== tx.amount_rial) changed = true;
      }
      if (!changed) {
        skipped += 1;
        continue;
      }
      fields.server_updated_at = serverNowIso;
      metadataUpdates.push({ id: existing.id as string, fields });
    }
    for (const tx of fresh) {
      // Column defaults for payloads from older clients, so a
      // mixed batch inserts with one consistent shape, plus the
      // server stamps (R-357). created_at is server time: the
      // row's arrival, not a device claim.
      tx.reason ??= "";
      tx.reason_kind ??= "";
      tx.reason_person_name ??= "";
      tx.reason_person_id ??= "";
      tx.reason_requested ??= null;
      tx.related_transaction_id ??= "";
      tx.property_id ??= "";
      tx.deal_id ??= "";
      tx.due_id ??= "";
      tx.is_own_transfer ??= false;
      tx.rejected ??= false;
      tx.source ??= "sms";
      tx.description ??= "";
      tx.metadata_updated_at ??= null;
      tx.kind ??= "transaction";
      tx.created_at = serverNowIso;
      tx.server_updated_at = serverNowIso;
    }
  }

  // Atomic path (R-357): one RPC, one transaction. A failure
  // applies NOTHING and reports applied:0 with the intra-batch
  // duplicates already counted as skipped; the client retries
  // the whole batch. Only a MISSING RPC (migration not applied
  // yet) falls back to the sequential writes below, so deploy
  // order can never break sync.
  const plan = {
    upserts: Object.fromEntries(
      upsertPlan.map(({ table, rows }) => [table, rows]),
    ),
    deletes: deletePlan,
    tx_metadata_updates: metadataUpdates,
    tx_inserts: fresh,
  };
  const rpcResult = await supabase.rpc("sync_ingest_apply", {
    p_plan: plan,
  });
  if (!rpcResult.error) {
    const result = isRecord(rpcResult.data) ? rpcResult.data : {};
    const rpcApplied = typeof result.applied === "number" ? result.applied : 0;
    const txInserted = typeof result.tx_inserted === "number"
      ? result.tx_inserted
      : 0;
    applied += rpcApplied;
    // Rows the RPC did not write were decided inside its
    // transaction (F-10/F-22): a stale upsert that lost the
    // LWW check against a concurrent newer write, an
    // identical re-send, a metadata update that lost the
    // compare-and-swap, or a fresh transaction ignored as a
    // duplicate / missing its bank account. All count as
    // skipped, never duplicated, so applied + skipped covers
    // the batch. The pre-20261215000002 RPC returns no
    // per-category counts; there every planned row applied.
    const plannedUpserts = upsertPlan.reduce(
      (sum, { rows }) => sum + rows.length,
      0,
    );
    const upsertsApplied = typeof result.upserts_applied === "number"
      ? result.upserts_applied
      : plannedUpserts;
    const metadataApplied = typeof result.metadata_applied === "number"
      ? result.metadata_applied
      : metadataUpdates.length;
    skipped += (plannedUpserts - upsertsApplied) +
      (metadataUpdates.length - metadataApplied) +
      (fresh.length - txInserted);
    await cleanupOrphanPhotos();
    return jsonResponse(200, {
      applied,
      skipped,
      errors: [],
      server_time: serverNowIso,
    });
  }
  if (!isMissingRpcError(rpcResult.error)) {
    // F-24: the wipe guard trigger rejected the apply — a wipe
    // started after this request authenticated. Retryable 409,
    // never a partial apply (the RPC transaction rolled back).
    if (
      rpcResult.error.code === "P0001" &&
      String(rpcResult.error.message ?? "").includes("wipe_in_progress")
    ) {
      return jsonResponse(409, {
        applied: 0,
        skipped: 0,
        ...wipeInProgressBody(),
      });
    }
    logServerError("sync-ingest: atomic apply failed", rpcResult.error);
    return failWrite("failed to apply batch");
  }
  fallbackUsed = true;
  logServerError(
    "sync-ingest: sync_ingest_apply missing, sequential fallback",
    rpcResult.error,
  );

  // Sequential fallback (pre-migration server only, F-23):
  // the previous write path, with honest partial counts
  // (R-341) and fallback_used: true in the response so the
  // downgrade is never silent. Server stamps are written
  // as-is; they are stripped ONLY when the database proves a
  // stamp column does not exist yet (42703 undefined column),
  // and that strip is logged — never a silent default.
  // Bank-account created_at is always stripped so an upsert
  // can never rewrite it.
  const stripStamps = (
    table: string,
    rows: JsonObject[],
  ): JsonObject[] =>
    rows.map((row) => {
      const copy = { ...row };
      delete copy.server_updated_at;
      delete copy.balance_updated_at;
      // Batch-5 columns (migration 20261215000003): strip only
      // the ones this table gained, never a real updated_at.
      if (table === "bank_accounts") {
        delete copy.details_updated_at;
        delete copy.account_clue;
        delete copy.sender;
        delete copy.ledger_account_id;
        delete copy.last_sms_at;
      }
      if (table === "journal_entries") {
        delete copy.updated_at;
        delete copy.transaction_id;
      }
      if (table === "transactions") {
        delete copy.kind;
        delete copy.reason_person_id;
        delete copy.reason_requested;
      }
      if (table === "properties") delete copy.owner_person_id;
      if (table === "deals") {
        delete copy.buyer_person_id;
        delete copy.seller_person_id;
      }
      if (table === "obligations") {
        delete copy.person_id;
        delete copy.property_id;
        delete copy.source_transaction_id;
      }
      return copy;
    });
  const fallbackUpsert = async (
    table: string,
    rows: JsonObject[],
    options: { onConflict: string; ignoreDuplicates?: boolean },
    // deno-lint-ignore no-explicit-any
  ): Promise<{ data: any; error: any }> => {
    const prepare = (input: JsonObject[]): JsonObject[] =>
      input.map((row) => {
        const copy = { ...row };
        if (table === "bank_accounts") delete copy.created_at;
        return copy;
      });
    let result = await supabase
      .from(table)
      .upsert(prepare(rows), options)
      .select("id");
    if (
      result.error && isRecord(result.error) &&
      result.error.code === "42703"
    ) {
      logServerError(
        `sync-ingest: fallback upsert ${table} hit a missing ` +
          "stamp column, retrying without server stamps",
        result.error,
      );
      result = await supabase
        .from(table)
        .upsert(prepare(stripStamps(table, rows)), options)
        .select("id");
    }
    return result;
  };
  for (const { table, rows } of upsertPlan) {
    const { data, error } = await fallbackUpsert(table, rows, {
      onConflict: "id",
    });
    if (error) {
      logServerError(`sync-ingest: failed to upsert ${table}`, error);
      return failWrite(`failed to upsert ${table}`);
    }
    if (data === null) {
      // No error but no confirmation either: do not claim the
      // rows applied. The client retries; the upsert is
      // idempotent, so the retry confirms them honestly.
      logServerError(
        `sync-ingest: upsert ${table} returned no rows`,
        "empty response",
      );
      return failWrite(`failed to upsert ${table}`);
    }
    applied += data.length;
    // Rows the upsert did not confirm are not silently dropped
    // from the accounting: they count as skipped, so
    // applied + skipped still covers the batch.
    skipped += rows.length - data.length;
  }
  for (const row of deletePlan) {
    const { error } = await supabase
      .from(row.table as string)
      .delete()
      .eq("id", row.id as string);
    if (error) {
      logServerError(
        `sync-ingest: failed to delete ${row.table as string}`,
        error,
      );
      return failWrite(`failed to delete ${row.table as string}`);
    }
    applied += 1;
  }
  for (const update of metadataUpdates) {
    let { error } = await supabase
      .from("transactions")
      .update(update.fields)
      .eq("id", update.id);
    if (error && isRecord(error) && error.code === "42703") {
      logServerError(
        "sync-ingest: fallback metadata update hit a missing " +
          "stamp column, retrying without the server stamp",
        error,
      );
      const fields = { ...update.fields };
      delete fields.server_updated_at;
      delete fields.kind;
      delete fields.reason_person_id;
      delete fields.reason_requested;
      ({ error } = await supabase
        .from("transactions")
        .update(fields)
        .eq("id", update.id));
    }
    if (error) {
      logServerError(
        "sync-ingest: failed to update transaction metadata",
        error,
      );
      return failWrite("failed to update transaction metadata");
    }
    applied += 1;
  }
  if (fresh.length > 0) {
    // upsert, not insert: supabase-js 2.120.0 types .insert() without
    // onConflict, while .upsert() accepts it. With ignoreDuplicates
    // a conflicting row is skipped, never updated, so this behaves
    // exactly like the previous insert-on-conflict-ignore.
    const { data, error } = await fallbackUpsert("transactions", fresh, {
      onConflict: "sms_hash",
      ignoreDuplicates: true,
    });
    if (error) {
      logServerError("sync-ingest: failed to insert transactions", error);
      return failWrite("failed to insert transactions");
    }
    if (data === null) {
      logServerError(
        "sync-ingest: insert transactions returned no rows",
        "empty response",
      );
      return failWrite("failed to insert transactions");
    }
    const inserted = data.length;
    applied += inserted;
    skipped += fresh.length - inserted;
  }

  await cleanupOrphanPhotos();
  return jsonResponse(200, {
    applied,
    skipped,
    errors: [],
    server_time: serverNowIso,
    fallback_used: true,
  });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
