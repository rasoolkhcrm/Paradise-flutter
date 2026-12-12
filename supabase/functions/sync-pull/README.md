# sync-pull Edge Function

The download half of sync (D-029, R-017): returns a full snapshot of the server
tables so a second device (Windows) can show the same data the phone uploaded —
properties, deals, transactions and balances.

## What it does

- Accepts `POST {}` (an empty JSON object; the body is ignored) with an
  `Authorization: Bearer <anon key>` header.
- Returns one key per table, each a list of rows: `bank_accounts`,
  `transactions`, `properties`, `deals`, `obligations`, `personal_assets`,
  `journal_entries`, `phase5_trash`. Rows are ordered by `updated_at` (or
  `occurred_at` for transactions) so a snapshot is deterministic.
- The tables are one owner's data, so a full snapshot is simpler and safer than
  incremental cursors; each table is capped at 5000 rows.
- The app merges the snapshot with last-write-wins by `updated_at` and never
  overwrites a record that has a pending outbox entry (see
  lib/sync/sync_pull.dart).

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically. It is never hard-coded, never committed, and never
logged. RLS is enabled on every table with deliberately NO permissive policies —
the anon key cannot read them directly.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=sync-pull`, multipart/form-data
with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "sync-pull", verify_jwt: true}`), verified
ACTIVE version 1. The file part is named `file` and its filename is the
entrypoint path (see photo-upload/README.md). Redeploy after every change to
`index.ts`.

## 2026-12-13 (D-107)

This function now passes its own endpoint path constant to `verifyDeviceAuth`
(see `_shared/device_auth.ts`): the Supabase gateway strips the `/functions/v1`
prefix from `req.url`, so the old `new URL(req.url).pathname` check never
matched the app's signature in production. REDEPLOY REQUIRED for this fix to
reach the live project.
