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
// - Owner PIN / authenticated access is a later phase; this function
//   currently trusts any caller that presents a valid anon-key JWT
//   (the Supabase gateway verifies the JWT before the function runs).
//   Do not treat this as full authentication.
//
// Behaviour:
// - Accepts POST { entries: [{ entity, entity_id, payload }] }.
// - entity must be 'bank_account' or 'transaction'.
// - Every entry is validated BEFORE anything is written. Any invalid
//   entry rejects the WHOLE request with 400 and nothing is applied.
// - bank_account entries are upserted by id.
// - transaction entries are inserted with onConflict 'sms_hash'
//   ignore, so a re-sent SMS is skipped, never duplicated. Before
//   inserting, entries whose id or sms_hash already exists are
//   skipped: onConflict alone is not enough, because a re-sent entry
//   carries the same id and would violate the primary key first.
// - Returns JSON { applied, skipped, errors }.

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const LAST4_RE = /^\d{4}$/;

const BANK_ACCOUNT_KEYS = [
  "id",
  "bank_name",
  "account_number_last4",
  "balance_rial",
] as const;
const TRANSACTION_KEYS = [
  "id",
  "bank_account_id",
  "amount_rial",
  "balance_rial",
  "direction",
  "sms_hash",
  "occurred_at",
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

function jsonResponse(
  status: number,
  body: { applied: number; skipped: number; errors: string[] },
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
): string | null {
  for (const key of Object.keys(payload)) {
    if (!allowed.includes(key)) {
      return `${where}: unexpected field '${key}'`;
    }
  }
  for (const key of allowed) {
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
  const keyError = checkKeys(payload, BANK_ACCOUNT_KEYS, where);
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
  return null;
}

function validateTransaction(
  payload: JsonObject,
  where: string,
): string | null {
  const keyError = checkKeys(payload, TRANSACTION_KEYS, where);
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
  if (smsHash !== null && typeof smsHash !== "string") {
    return `${where}: sms_hash must be text or null`;
  }
  const occurredAt = payload.occurred_at;
  if (occurredAt !== null && !isIsoTimestamp(occurredAt)) {
    return `${where}: occurred_at must be an ISO timestamp or null`;
  }
  return null;
}

serve(async (req: Request) => {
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

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(500, {
      applied: 0,
      skipped: 0,
      errors: ["server is not configured"],
    });
  }

  let body: unknown;
  try {
    body = await req.json();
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

  // Validate EVERY entry before writing anything. One bad entry
  // rejects the whole request; nothing is partially applied.
  const errors: string[] = [];
  const bankAccounts: JsonObject[] = [];
  const transactions: JsonObject[] = [];
  entries.forEach((entry, index) => {
    const where = `entries[${index}]`;
    if (!isRecord(entry)) {
      errors.push(`${where}: entry must be an object`);
      return;
    }
    if (entry.entity !== "bank_account" && entry.entity !== "transaction") {
      errors.push(
        `${where}: entity must be 'bank_account' or 'transaction'`,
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
    const error = entry.entity === "bank_account"
      ? validateBankAccount(entry.payload, where)
      : validateTransaction(entry.payload, where);
    if (error) {
      errors.push(error);
      return;
    }
    if (entry.entity === "bank_account") {
      bankAccounts.push(entry.payload);
    } else {
      transactions.push(entry.payload);
    }
  });
  if (errors.length > 0) {
    return jsonResponse(400, { applied: 0, skipped: 0, errors });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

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
        return jsonResponse(500, {
          applied: 0,
          skipped: 0,
          errors: [`failed to check bank accounts: ${error.message}`],
        });
      }
      const existingIds = new Set((data ?? []).map((row) => row.id as string));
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

  let applied = 0;
  let skipped = 0;

  if (bankAccounts.length > 0) {
    const { data, error } = await supabase
      .from("bank_accounts")
      .upsert(bankAccounts, { onConflict: "id" })
      .select("id");
    if (error) {
      return jsonResponse(500, {
        applied: 0,
        skipped: 0,
        errors: [`failed to upsert bank_accounts: ${error.message}`],
      });
    }
    applied += data?.length ?? 0;
  }

  if (transactions.length > 0) {
    // Idempotency: a re-sent entry must be skipped, never fail. The
    // insert's `onConflict: 'sms_hash'` alone is NOT enough — a
    // re-sent entry carries the same `id`, so it would violate the
    // primary key first and return 500. So check both keys up front:
    // skip entries whose id already exists (same entry retried) or
    // whose sms_hash already exists (same SMS, new id). The
    // onConflict below stays as a belt-and-braces guard for races.
    const txIds = transactions.map((tx) => tx.id as string);
    const txHashes = transactions
      .map((tx) => tx.sms_hash as string | null)
      .filter((hash): hash is string => hash !== null);
    const { data: existing, error: existingError } = await supabase
      .from("transactions")
      .select("id, sms_hash")
      .or(`id.in.(${txIds.join(",")})${txHashes.length > 0 ? `,sms_hash.in.(${txHashes.join(",")})` : ""}`);
    if (existingError) {
      return jsonResponse(500, {
        applied,
        skipped: 0,
        errors: [`failed to check existing transactions: ${existingError.message}`],
      });
    }
    const existingIds = new Set((existing ?? []).map((row) => row.id as string));
    const existingHashes = new Set(
      (existing ?? []).map((row) => row.sms_hash as string | null),
    );
    const fresh = transactions.filter((tx) => {
      if (existingIds.has(tx.id as string)) return false;
      const hash = tx.sms_hash as string | null;
      return !(hash !== null && existingHashes.has(hash));
    });
    skipped += transactions.length - fresh.length;
    if (fresh.length > 0) {
      const { data, error } = await supabase
        .from("transactions")
        .insert(fresh, {
          onConflict: "sms_hash",
          ignoreDuplicates: true,
        })
        .select("id");
      if (error) {
        return jsonResponse(500, {
          applied,
          skipped: 0,
          errors: [`failed to insert transactions: ${error.message}`],
        });
      }
      const inserted = data?.length ?? 0;
      applied += inserted;
      // Rows ignored by onConflict were re-sent SMS messages that
      // arrived between the check above and the insert: skipped,
      // never duplicated.
      skipped += fresh.length - inserted;
    }
  }

  return jsonResponse(200, { applied, skipped, errors: [] });
});
