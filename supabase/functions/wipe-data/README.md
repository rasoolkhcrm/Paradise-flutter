# wipe-data Edge Function

The owner's "wipe all data" feature: deletes **all** user data from the
Paradise-Flutter Supabase project. This is **irreversible**. There is no undo,
no trash and no recovery. After a successful call the server holds no user data
at all, and the owner's device must be re-registered before the app can sync
again (the `device_auth` row is deleted too).

## What it does

- Accepts `POST {}` (an empty JSON object) with an
  `Authorization: Bearer <anon key>` header.
- Deletes **every row** from every user-data table in the public schema,
  children first so no foreign key can block a delete: `transactions`,
  `sync_outbox`, `journal_entries`, `obligations`, `deals`, `share_links`,
  `properties`, `personal_assets`, `phase5_trash`, `bank_accounts`, and
  `device_auth` **last** (the device proof is verified against that row before
  anything is deleted).
- Removes **every object** in the private Storage bucket `property-photos`
  (listed recursively, removed in batches of 100). An empty table or an empty
  bucket counts as 0 deleted: that is success, not an error.
- Returns
  `200 { deleted: { bank_accounts, transactions,
  sync_outbox, properties, deals, obligations,
  personal_assets, journal_entries, phase5_trash, share_links,
  device_auth, property_photos } }`
  with the counts of rows and objects actually deleted.
- If any delete fails, the function aborts with `500 { deleted,
  errors }`,
  naming the table or step that failed and reporting how much was already
  deleted, so a partial wipe is never reported as success.

## Authentication

Two gates, both required (same pattern as sync-ingest, D-012 / D-033):

1. **JWT** (`verify_jwt: true`): the Supabase gateway verifies the anon-key JWT
   before the function runs. A call without a valid `Authorization: Bearer`
   header is rejected with 401 by the gateway and never reaches the function.
2. **Device proof (D-033)**: the caller must also prove it knows the device sync
   key (derived from the owner's PIN) with the `X-Sync-Timestamp` /
   `X-Sync-Proof` headers, computed over the exact raw request body. A missing,
   invalid, expired or locked proof returns `401 { errors: [...] }` and deletes
   nothing. The proof is verified **before** the body is parsed and before
   anything is deleted.

A malformed body (invalid JSON, or not a JSON object) returns `400`. A `500` is
returned only on a real server failure.

Only the owner's registered device can call this function successfully. The
device must be registered first (through the `pin-register` function): with no
`device_auth` row the proof check answers 401 "device is not registered".

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically — together with `SUPABASE_URL`. Do **not** try to
set it as a custom project secret: the `SUPABASE_` prefix is reserved, and the
Management API rejects it. The key is never hard-coded, never committed, and
never logged.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=wipe-data`, multipart/form-data
with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "wipe-data", verify_jwt: true}`), verified
ACTIVE version 1, `verify_jwt: true`. The file part in the multipart body is
named `file` and its filename is the entrypoint path — the server stores files
by filename, so a part named `index.ts` with filename `file` fails with
"Entrypoint path does not exist".

Deploy note: the device-auth code is **inlined** in `index.ts` instead of
imported from `../_shared/device_auth.ts`. The multipart deploy endpoint stores
the uploaded files in one flat source directory (entrypoint `index.ts`), so the
relative `../_shared` import cannot resolve there — the first deploy attempt
failed to bundle with `Module not found
".../_shared/device_auth.ts"`. The
inlined code is a verbatim copy of the shared module's proof verification
(constants, HMAC check, lockout) and must be kept in sync with it if D-033 ever
changes. Redeploy after every change to `index.ts` — the live function does not
follow the repo automatically. The Supabase CLI is not needed; the same deploy
can also be done from a machine with the CLI:

```sh
supabase functions deploy wipe-data --project-ref rswkfachflzbpzzhhesg
```

## Verification (2026-12-10)

- `list-functions` / `get-function` shows `wipe-data` ACTIVE, version 1,
  `verify_jwt: true`.
- An unsigned call (no `Authorization` header) returns 401 from the gateway:
  `Missing authorization header`. The JWT gate works.
- A call with a valid anon-key JWT but a deliberately wrong `X-Sync-Proof`
  returns 401 from the function itself. The device gate works, and the function
  boots and runs correctly (a broken bundle would have answered 500 instead).
- A call with a valid anon-key JWT but no device headers returns 401
  `missing X-Sync-Timestamp / X-Sync-Proof`.
- A live successful wipe was **not** tested: there is no registered owner device
  key in this environment (the `device_auth` table is empty, so the function
  currently answers "device is not registered"), and a real wipe would delete
  the owner's server data. The owner confirms it on his phone after the next
  release he approves. All tables were verified empty (0 rows) after the 401
  tests, so the tests deleted nothing.

## Verification update (2026-12-13, R-335)

The live-proof gap above was closed with a sandbox device registered through the
real open registration (D-106), calling the deployed function with correctly
computed proofs:

- The device gate VERIFIES live when the proof is signed over the path the
  deployed function actually sees. The Supabase gateway strips the
  `/functions/v1` prefix from `req.url`, so the deployed function saw
  `/wipe-data` while the app signs `/functions/v1/wipe-data` — every path-bound
  proof from the app failed with 401 "proof does not match". That gateway
  rewrite is the root cause of the owner's wipe failure (D-107): the function
  now verifies against the `WIPE_DATA_PATH` constant, exactly the path the app
  signs, and must be REDEPLOYED for the fix to reach the live project.
- With a verified device proof, the wipe then failed at the RPC with
  `failed to delete tables: DELETE requires a WHERE clause` — the live database
  rejects a WHERE-less DELETE (a guard no repo migration ever enabled; see
  migration 20261213000001, D-108). The single transaction rolled back and
  NOTHING was deleted; the failed attempt is recorded in `wipe_operations`
  (state `failed`).
- After the path fix + migration are deployed, a correctly proved wipe-data call
  is expected to complete; the owner's retry from the app then wipes the server
  AND the local data in one flow.

## Security notes

- RLS is enabled on every table with deliberately NO permissive policies, so the
  anon key cannot read or write any of these tables directly. The service_role
  key bypasses RLS. It is injected by Supabase into the Edge Function runtime
  only (`SUPABASE_SERVICE_ROLE_KEY`) and must never appear in the repo, in logs,
  in a client, or as a custom project secret (the `SUPABASE_` prefix is
  reserved).
- No RLS policy was added and no migration was needed: this function changes no
  schema, it only deletes rows and Storage objects.
- The old Paradise project (`kzdiaytylivfpuhdmueh`) is untouched. This function
  is deployed only to the new Paradise-Flutter project (`rswkfachflzbpzzhhesg`).

## Wipe epoch, phase resume and pruning (audit F-24, 2026-12-15)

Deploy order: apply migration `20261215000005_wipe_epoch_and_resume.sql`
**before** deploying the new `wipe-data`, `sync-ingest`, `photo-upload` and
`pin-register` functions. The v1.9.12 client flow is wire-compatible: same
request, same response fields. One visible contract change: a partial response
now carries a **rotated** resume token (the old client already reads and uses
the returned token), and a resume token expires after 7 days — after that the
owner re-registers and wipes fresh instead of resuming.

- The operation records its **phase** (`database` → `storage` → `done`)
  separately from its state. A resume after a post-database failure continues at
  storage/verify and never re-runs the database wipe over data created or
  re-registered since; the original deleted counts are preserved.
- While a wipe is in progress, `sync-ingest`, `photo-upload` and `pin-register`
  answer **409** (retryable), and a database trigger rejects inserts/updates to
  user-data tables, so a concurrent write cannot land after the table wipe and
  survive a completed wipe. A guard untouched for 30 minutes is stale and stops
  blocking.
- Final verify covers **tables and storage**: residual rows/objects stamped at
  or before the last failure are deleted and added to the counts; data created
  after a failed wipe released the guard is preserved.
- Resume tokens are single-use (rotated on every claim, compare-and-swap so
  concurrent resumes cannot both run), expire in 7 days, are compared in
  constant time, and wrong tokens are rate-limited (5 failures → 5-minute lock,
  `429`).
- The database wipe also deletes `device_nonces` and `proof_failures`. At
  completion the operation row is scrubbed (device id and error detail removed;
  counts only) and expires within an hour; expired operations, nonces and
  proof-failure rows are pruned on every wipe-data request. Nothing about the
  wiped data is retained indefinitely.

## Device proof protocol (current, D-033/F-01)

`verify_jwt: true` (supabase/config.toml) plus a device proof on every call —
the anon key alone is never enough. Headers: `X-Sync-Device` (device id),
`X-Sync-Timestamp` (unix seconds, ±300 s), `X-Sync-Nonce` (32 lowercase hex,
fresh per request), `X-Sync-Proof` = lowercase hex HMAC-SHA256, keyed by the
random per-device sync key, over
`POST\n/functions/v1/<endpoint>\n<timestamp>\n<nonce>\n<sha256 hex of raw body>`.
The nonce is claimed once (replay = rejection); failed proofs lock the
source+device pair (5 failures / 5 min, with wider backstops); successful calls
are quota-limited per device. First registration of a new device needs the owner
code word (R-369) through pin-register. A client built without this proof is
rejected with a uniform 401. Shared implementation:
`supabase/functions/_shared/device_auth.ts`.
