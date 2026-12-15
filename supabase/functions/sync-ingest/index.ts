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
//   Sheba identifiers merge by completeness + identifiers clock
//   (R-353): an older client that sends no identifier fields, or
//   a device that only knows a last-four tail, can never clobber
//   a stored full number.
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
//   deduplicated the same way and counted skipped.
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
  "seller_name",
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
  "related_transaction_id",
  "property_id",
  "deal_id",
  "due_id",
  "is_own_transfer",
  "rejected",
  "source",
  "description",
  "metadata_updated_at",
] as const;

type JsonObject = Record<string, unknown>;

function isRecord(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID_RE.test(value);
}

function isInt(value: unknown): value is number {
  return typeof value === "number" && Number.isInteger(value);
}

function isNonEmptyText(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

function isIsoTimestamp(value: unknown): value is string {
  return typeof value === "string" && !Number.isNaN(Date.parse(value));
}

function isOptInt(value: unknown, min: number): boolean {
  return value === null || (isInt(value) && value >= min);
}

function isOptNumber(value: unknown): boolean {
  return value === null || typeof value === "number";
}

function isOptUuid(value: unknown): boolean {
  return value === null || isUuid(value);
}

function isOptIso(value: unknown): boolean {
  return value === null || isIsoTimestamp(value);
}

function isTextArray(value: unknown): value is string[] {
  return Array.isArray(value) &&
    value.every((item) => typeof item === "string");
}

function jsonResponse(
  status: number,
  body: {
    applied: number;
    skipped: number;
    errors: string[];
    server_time?: string;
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
  if (!isNonEmptyText(payload.bank_name)) {
    return `${where}: bank_name must be non-empty text`;
  }
  const last4 = payload.account_number_last4;
  if (last4 !== null && !(typeof last4 === "string" && LAST4_RE.test(last4))) {
    return `${where}: account_number_last4 must be null or exactly 4 digits`;
  }
  if (!isInt(payload.balance_rial) || payload.balance_rial < 0) {
    return `${where}: balance_rial must be an integer >= 0`;
  }
  if (
    payload.holder_name !== undefined &&
    typeof payload.holder_name !== "string"
  ) {
    return `${where}: holder_name must be text`;
  }
  if (payload.expiry !== undefined && typeof payload.expiry !== "string") {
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
    !isIsoTimestamp(payload.identifiers_updated_at)
  ) {
    return `${where}: identifiers_updated_at must be an ISO timestamp or null`;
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
 * - holder_name / expiry / low_balance_threshold_rial: an older
 *   client omits them, and a v1.9.12 client whose SMS balance
 *   refresh wiped them locally uploads empty/null (audit F-02);
 *   in both cases the stored non-empty values are kept instead
 *   of being reset. Empty/null therefore never clears a stored
 *   value — the same rule as the identifiers below — so a
 *   deliberate clear does not sync until a details-edit clock
 *   exists to tell it apart from the wipe; a non-empty incoming
 *   value always lands.
 * - card_number / account_number / sheba: absent, empty or
 *   last-4 incoming values never replace a stored full value.
 *   A fuller incoming value backfills even with an older clock;
 *   between two full values the newer identifiers clock wins,
 *   so a deliberate correction (even to a shorter number)
 *   applies, while a stale device cannot resurrect an old one.
 * - identifiers_updated_at only advances when an incoming full
 *   identifier actually lands.
 * - account_number_last4 is re-derived from the merged full
 *   number so older clients keep showing the right tail.
 */
export function mergeBankAccountRow(
  incoming: JsonObject,
  existing: JsonObject | undefined,
  serverNowMs: number = Date.now(),
): JsonObject {
  const merged: JsonObject = { ...incoming };
  // Audit F-02: empty/null is what a wiped client uploads, so it
  // must not clobber a stored holder/expiry/threshold. Only a
  // brand-new row (no stored value) keeps the incoming empty.
  if (
    (merged.holder_name === undefined || merged.holder_name === "") &&
    typeof existing?.holder_name === "string" &&
    existing.holder_name !== ""
  ) {
    merged.holder_name = existing.holder_name;
  } else if (merged.holder_name === undefined) {
    merged.holder_name = "";
  }
  if (
    (merged.expiry === undefined || merged.expiry === "") &&
    typeof existing?.expiry === "string" &&
    existing.expiry !== ""
  ) {
    merged.expiry = existing.expiry;
  } else if (merged.expiry === undefined) {
    merged.expiry = "";
  }
  if (
    (merged.low_balance_threshold_rial === undefined ||
      merged.low_balance_threshold_rial === null) &&
    typeof existing?.low_balance_threshold_rial === "number"
  ) {
    merged.low_balance_threshold_rial = existing.low_balance_threshold_rial;
  } else if (merged.low_balance_threshold_rial === undefined) {
    merged.low_balance_threshold_rial = null;
  }
  // Both clocks are clamped to server time (R-357): a skewed
  // device clock set ahead must not make its identifiers win
  // forever, and a stored future clock must not block every
  // later correction.
  const clampClock = (value: unknown): number | null =>
    typeof value === "string" ? Math.min(Date.parse(value), serverNowMs) : null;
  const incomingClock = clampClock(incoming.identifiers_updated_at);
  const existingClock = clampClock(existing?.identifiers_updated_at);
  let landedFullIdentifier = false;
  for (const key of ["card_number", "account_number", "sheba"]) {
    const stored = (existing?.[key] as string | undefined) ?? "";
    const sent = incoming[key] as string | undefined;
    if (sent === undefined || identifierDigitCount(sent) <= 4) {
      merged[key] = stored;
      continue;
    }
    if (
      identifierDigitCount(stored) <= 4 ||
      (incomingClock !== null &&
        (existingClock === null || incomingClock >= existingClock)) ||
      sent.length > stored.length
    ) {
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
  } else if (merged.account_number_last4 === undefined) {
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
  if (!isInt(payload.amount_rial) || payload.amount_rial === 0) {
    return `${where}: amount_rial must be a non-zero integer`;
  }
  const balance = payload.balance_rial;
  if (balance !== null && (!isInt(balance) || balance < 0)) {
    return `${where}: balance_rial must be an integer >= 0 or null`;
  }
  if (payload.direction !== "in" && payload.direction !== "out") {
    return `${where}: direction must be 'in' or 'out'`;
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
      "related_transaction_id",
      "property_id",
      "deal_id",
      "due_id",
      "source",
      "description",
    ]
  ) {
    if (payload[key] !== undefined && typeof payload[key] !== "string") {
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
  for (const key of ["is_own_transfer", "rejected"]) {
    if (payload[key] !== undefined && typeof payload[key] !== "boolean") {
      return `${where}: ${key} must be a boolean`;
    }
  }
  if (
    payload.metadata_updated_at !== undefined &&
    payload.metadata_updated_at !== null &&
    !isIsoTimestamp(payload.metadata_updated_at)
  ) {
    return `${where}: metadata_updated_at must be an ISO timestamp or null`;
  }
  return null;
}

function validateProperty(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(payload, PROPERTY_KEYS, where);
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isNonEmptyText(payload.code)) {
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
    if (typeof payload[key] !== "string") {
      return `${where}: ${key} must be text`;
    }
  }
  for (const key of ["area_sqm", "latitude", "longitude"]) {
    if (!isOptNumber(payload[key])) {
      return `${where}: ${key} must be a number or null`;
    }
  }
  for (
    const key of [
      "rooms",
      "floor",
      "total_floors",
      "units_per_floor",
      "year_built",
    ]
  ) {
    if (!isOptInt(payload[key], 0)) {
      return `${where}: ${key} must be an integer >= 0 or null`;
    }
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
  if (!isTextArray(payload.photo_urls)) {
    return `${where}: photo_urls must be an array of text`;
  }
  if (
    !isIsoTimestamp(payload.created_at) || !isIsoTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  return null;
}

function validateDeal(payload: JsonObject, where: string): string | null {
  const keyError = checkKeys(payload, DEAL_KEYS, where);
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isOptUuid(payload.property_id)) {
    return `${where}: property_id must be a uuid or null`;
  }
  if (!["buy", "sell", "rent"].includes(payload.kind as string)) {
    return `${where}: kind must be 'buy', 'sell' or 'rent'`;
  }
  if (!isInt(payload.final_price_rial) || payload.final_price_rial < 0) {
    return `${where}: final_price_rial must be an integer >= 0`;
  }
  if (
    !isInt(payload.total_commission_rial) || payload.total_commission_rial < 0
  ) return `${where}: total_commission_rial must be an integer >= 0`;
  if (
    !["draft", "active", "completed", "cancelled"].includes(
      payload.status as string,
    )
  ) return `${where}: status is not a known deal status`;
  if (!Array.isArray(payload.receipts)) {
    return `${where}: receipts must be an array`;
  }
  for (const receipt of payload.receipts as unknown[]) {
    if (!isRecord(receipt)) return `${where}: each receipt must be an object`;
    if (!isInt(receipt.amountRial) || receipt.amountRial <= 0) {
      return `${where}: receipt amountRial must be a positive integer`;
    }
  }
  if (!isOptIso(payload.completed_at)) {
    return `${where}: completed_at must be an ISO timestamp or null`;
  }
  if (
    !isIsoTimestamp(payload.created_at) || !isIsoTimestamp(payload.updated_at)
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
    !["pending", "partial", "settled", "bounced"].includes(
      payload.status as string,
    )
  ) return `${where}: status is not a known obligation status`;
  if (
    !isIsoTimestamp(payload.created_at) || !isIsoTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  for (const key of ["cheque_number", "bank_name"]) {
    if (payload[key] !== undefined && typeof payload[key] !== "string") {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    payload.installment_count !== undefined &&
    (!isInt(payload.installment_count) || payload.installment_count < 0)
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
    if (!Array.isArray(payload.settlements)) {
      return `${where}: settlements must be an array`;
    }
    for (const settlement of payload.settlements as unknown[]) {
      if (!isRecord(settlement)) {
        return `${where}: each settlement must be an object`;
      }
      if (!isInt(settlement.amountRial) || settlement.amountRial <= 0) {
        return `${where}: settlement amountRial must be a positive integer`;
      }
      if (!isInt(settlement.dateMillis) || settlement.dateMillis < 0) {
        return `${where}: settlement dateMillis must be an integer >= 0`;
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
  if (typeof payload.amount !== "number" || payload.amount < 0) {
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
    if (typeof payload[key] !== "string") {
      return `${where}: ${key} must be text`;
    }
  }
  if (
    payload.property_kind !== undefined &&
    typeof payload.property_kind !== "string"
  ) {
    return `${where}: property_kind must be text`;
  }
  if (
    !isIsoTimestamp(payload.created_at) || !isIsoTimestamp(payload.updated_at)
  ) return `${where}: created_at and updated_at must be ISO timestamps`;
  return null;
}

function validateJournalEntry(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(payload, JOURNAL_ENTRY_KEYS, where);
  if (keyError) return keyError;
  if (!isUuid(payload.id)) return `${where}: id must be a uuid`;
  if (!isIsoTimestamp(payload.date)) {
    return `${where}: date must be an ISO timestamp`;
  }
  if (!["income", "expense", "transfer"].includes(payload.kind as string)) {
    return `${where}: kind must be 'income', 'expense' or 'transfer'`;
  }
  if (!isOptUuid(payload.deal_id)) {
    return `${where}: deal_id must be a uuid or null`;
  }
  if (!Array.isArray(payload.lines) || payload.lines.length < 2) {
    return `${where}: lines must be an array of at least two lines`;
  }
  let debits = 0;
  let credits = 0;
  for (const line of payload.lines as unknown[]) {
    if (!isRecord(line)) return `${where}: each line must be an object`;
    if (!isNonEmptyText(line.account)) {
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
  }
  if (debits <= 0 || debits !== credits) {
    return `${where}: journal entry must balance (debits equal credits, both positive)`;
  }
  if (!isIsoTimestamp(payload.created_at)) {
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
    !isIsoTimestamp(payload.created_at) || !isIsoTimestamp(payload.updated_at)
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
  if (!isNonEmptyText(payload.kind)) {
    return `${where}: kind must be non-empty text`;
  }
  if (!isNonEmptyText(payload.entity_id)) {
    return `${where}: entity_id must be non-empty text`;
  }
  if (!isRecord(payload.data)) return `${where}: data must be an object`;
  if (!isIsoTimestamp(payload.deleted_at)) {
    return `${where}: deleted_at must be an ISO timestamp`;
  }
  if (typeof payload.reason !== "string") {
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
 * True when the sync_ingest_apply RPC does not exist yet
 * (migration 20261215000001 not applied): PostgREST reports
 * PGRST202, Postgres 42883. Only then may ingest fall back to
 * sequential writes; any other RPC error is a real failure and
 * the batch applied nothing.
 */
export function isMissingRpcError(error: unknown): boolean {
  if (!isRecord(error)) return false;
  if (error.code === "PGRST202" || error.code === "42883") return true;
  const message = typeof error.message === "string" ? error.message : "";
  return message.includes("sync_ingest_apply") &&
    (message.includes("does not exist") ||
      message.includes("not find") ||
      message.includes("schema cache"));
}

/**
 * The sync-ingest handler, exported for unit tests with a
 * mocked Supabase client (R-341). [supabase] is the
 * service_role client, or null when the server is not
 * configured.
 */
export async function handleRequest(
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
  entries.forEach((entry, index) => {
    const where = `entries[${index}]`;
    if (!isRecord(entry)) {
      errors.push(`${where}: entry must be an object`);
      return;
    }
    const validator = validators[entry.entity as string];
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
    // A delete entry's payload id must be the entry's entity_id,
    // so a mistyped entry can never delete the wrong row.
    if (entry.entity === "delete" && entry.payload.id !== entry.entity_id) {
      errors.push(`${where}: delete payload id must equal entity_id`);
      return;
    }
    const error = validator(entry.payload, where);
    if (error) {
      errors.push(error);
      return;
    }
    buckets[entry.entity as string].push(entry.payload);
  });
  if (errors.length > 0) {
    return jsonResponse(400, { applied: 0, skipped: 0, errors });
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
    const { data, error } = await supabase
      .from("bank_accounts")
      .select(
        "id, account_number_last4, holder_name, expiry, " +
          "low_balance_threshold_rial, " +
          "card_number, account_number, sheba, identifiers_updated_at",
      )
      .in("id", ids);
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
  for (const row of bankAccounts) {
    clampRow(row, "identifiers_updated_at");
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
  let skipped = 0;

  // Every failure from here on reports the REAL applied/skipped
  // counts (R-341). With the atomic RPC a failed batch applied
  // nothing and says so; in the sequential fallback earlier
  // steps may already have written rows, and claiming
  // applied:0/skipped:0 would lie to the retrying client. A
  // retry is safe either way — upserts by id and transaction
  // id/sms_hash uniqueness make re-sent entries skip instead of
  // duplicating.
  const failWrite = (message: string): Response =>
    jsonResponse(500, {
      applied,
      skipped,
      errors: [message],
      server_time: serverNowIso,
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
      TRANSACTION_METADATA_KEYS.join(", ");
    const byId = await supabase
      .from("transactions")
      .select(existingSelect)
      .in("id", txIds);
    if (byId.error) {
      logServerError(
        "sync-ingest: failed to check existing transactions",
        byId.error,
      );
      return failWrite("failed to check existing transactions");
    }
    let existingRows: JsonObject[] = byId.data ?? [];
    if (txHashes.length > 0) {
      const byHash = await supabase
        .from("transactions")
        .select(existingSelect)
        .in("sms_hash", txHashes);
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
        fields[key] = tx[key];
        if (existing[key] !== tx[key]) changed = true;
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
      tx.related_transaction_id ??= "";
      tx.property_id ??= "";
      tx.deal_id ??= "";
      tx.due_id ??= "";
      tx.is_own_transfer ??= false;
      tx.rejected ??= false;
      tx.source ??= "sms";
      tx.description ??= "";
      tx.metadata_updated_at ??= null;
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
    // Fresh rows the insert ignored were re-sent SMS messages
    // that arrived between the check above and the apply:
    // skipped, never duplicated.
    skipped += fresh.length - txInserted;
    return jsonResponse(200, {
      applied,
      skipped,
      errors: [],
      server_time: serverNowIso,
    });
  }
  if (!isMissingRpcError(rpcResult.error)) {
    logServerError("sync-ingest: atomic apply failed", rpcResult.error);
    return failWrite("failed to apply batch");
  }
  logServerError(
    "sync-ingest: sync_ingest_apply missing, sequential fallback",
    rpcResult.error,
  );

  // Sequential fallback (pre-migration server): the previous
  // write path. server_updated_at does not exist there yet, so
  // the stamp is stripped; bank-account created_at is stripped
  // so an upsert can never rewrite it. Partial failures report
  // the real counts (R-341).
  const stripForFallback = (rows: JsonObject[]): JsonObject[] =>
    rows.map((row) => {
      const copy = { ...row };
      delete copy.server_updated_at;
      return copy;
    });
  for (const { table, rows } of upsertPlan) {
    const fallbackRows = stripForFallback(rows).map((row) => {
      if (table === "bank_accounts") delete row.created_at;
      return row;
    });
    const { data, error } = await supabase
      .from(table)
      .upsert(fallbackRows, { onConflict: "id" })
      .select("id");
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
    const fields = { ...update.fields };
    delete fields.server_updated_at;
    const { error } = await supabase
      .from("transactions")
      .update(fields)
      .eq("id", update.id);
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
    const { data, error } = await supabase
      .from("transactions")
      // upsert, not insert: supabase-js 2.120.0 types .insert() without
      // onConflict, while .upsert() accepts it. With ignoreDuplicates
      // a conflicting row is skipped, never updated, so this behaves
      // exactly like the previous insert-on-conflict-ignore.
      .upsert(stripForFallback(fresh), {
        onConflict: "sms_hash",
        ignoreDuplicates: true,
      })
      .select("id");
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

  return jsonResponse(200, {
    applied,
    skipped,
    errors: [],
    server_time: serverNowIso,
  });
}

serveFunction((req: Request) => handleRequest(req, deviceAuthClient()));
