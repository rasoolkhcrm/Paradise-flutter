// sync-pull Edge Function (Paradise-Flutter, D-029).
//
// The download half of sync: returns a full snapshot of the
// server tables so a second device (Windows) can show the same
// data the phone uploaded — properties, deals, transactions and
// balances (R-017). The Flutter app calls this function with the
// anon key (verify_jwt true); the function reads the tables with
// the service_role key (D-012). Device authentication (D-033):
// the caller must also prove it knows the device sync key with the
// X-Sync-Timestamp / X-Sync-Proof headers. RLS is enabled on every table with
// deliberately NO permissive policies, so the anon key cannot read
// them directly.
//
// Behaviour:
// - Accepts POST {} (an empty JSON object; the body is ignored).
// - Returns one key per table, each a list of rows:
//   bank_accounts, transactions, properties, deals,
//   obligations, personal_assets, journal_entries, phase5_trash.
//   (The former 'people' key is gone: the table was dropped,
//   migration 20261211000001 — R-260 removed the People section.)
//   Rows are ordered by updated_at (or occurred_at for
//   transactions) so a snapshot is deterministic.
// - The tables are one owner's data, so a full snapshot is simpler
//   and safer than incremental cursors; each table is capped at
//   5000 rows.
// - The app merges the snapshot with last-write-wins by
//   updated_at and never overwrites a record that has a pending
//   outbox entry (see lib/sync/sync_pull.dart).

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { verifyDeviceAuth } from "../_shared/device_auth.ts";

const TABLES = [
  "bank_accounts",
  "transactions",
  "properties",
  "deals",
  "obligations",
  "personal_assets",
  "journal_entries",
  "phase5_trash",
] as const;

const ORDER_COLUMN: Record<string, string> = {
  bank_accounts: "id",
  transactions: "occurred_at",
  properties: "updated_at",
  deals: "updated_at",
  obligations: "updated_at",
  personal_assets: "updated_at",
  journal_entries: "date",
  phase5_trash: "deleted_at",
};

type JsonObject = Record<string, unknown>;

function jsonResponse(status: number, body: JsonObject): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204 });
  }
  if (req.method !== "POST") {
    return jsonResponse(405, { errors: ["only POST is allowed"] });
  }

  const auth = req.headers.get("Authorization");
  if (auth === null || !auth.startsWith("Bearer ") || auth.length < 10) {
    return jsonResponse(401, { errors: ["missing Authorization Bearer token"] });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(500, { errors: ["server is not configured"] });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // Device authentication (D-033): the proof is computed over the
  // exact raw body bytes. This function takes no input, so the body
  // is the empty object the app sends.
  const rawBody = await req.text();
  const deviceCheck = await verifyDeviceAuth(req, supabase, rawBody);
  if (!deviceCheck.ok) {
    return jsonResponse(401, {
      errors: [deviceCheck.error ?? "device authentication failed"],
    });
  }

  const snapshot: JsonObject = {};
  for (const table of TABLES) {
    const { data, error } = await supabase
      .from(table)
      .select("*")
      .order(ORDER_COLUMN[table], { ascending: true })
      .limit(5000);
    if (error) {
      return jsonResponse(500, {
        errors: [`failed to read ${table}: ${error.message}`],
      });
    }
    snapshot[table] = data ?? [];
  }

  return jsonResponse(200, snapshot);
});
