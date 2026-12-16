# sync-ingest Edge Function

The only write path into the financial tables of the Paradise-Flutter Supabase
project. The Flutter app calls this function with the anon key; the function
validates every entry strictly and then writes with the service_role key, which
bypasses Row Level Security.

## What it does

- Accepts `POST { entries: [{ entity, entity_id, payload }] }` with an
  `Authorization: Bearer <anon key>` header.
- `entity` must be `bank_account` or `transaction`, or one of the Phase 5
  entities (D-023): `property`, `deal`, `obligation`, `personal_asset`,
  `journal_entry`, `trash_record`, or `delete` (D-029): removes a server row
  from a Phase 5 table, so a deletion on one device reaches the other one. A
  delete payload is `{ table, id }` with the table one of `properties`, `deals`,
  `obligations`, `personal_assets`, `journal_entries`, `phase5_trash`, and the
  id equal to the entry's `entity_id`. Deleting a missing row is not an error.
- Every entry is validated **before** anything is written. Any invalid entry
  rejects the whole request with `400` and nothing is applied.
- `bank_account` entries are upserted by `id`.
- `transaction` entries are inserted with `onConflict: 'sms_hash'` and
  duplicates ignored, so a re-sent SMS is skipped, never duplicated. Before
  inserting, entries whose `id` or `sms_hash` already exists are skipped:
  `onConflict` alone is not enough, because a re-sent entry carries the same
  `id` and would violate the primary key first (fixed 2026-12-10 after an
  end-to-end test returned 500 on a re-send).
- Phase 5 entries are upserted by `id` (properties, deals, obligations, personal
  assets, journal entries, trash records), in dependency order. A journal entry
  must be a balanced double-entry (debits equal credits, both positive, every
  line one-sided) or the whole request is rejected. A deal's `property_id` and
  an obligation's / journal entry's `deal_id` must exist in the database or in
  the same batch, or the whole request is rejected.
- Returns JSON `{ applied, skipped, errors }`.

### Validation rules (Phase 5)

`property` payload: `id` uuid; `code` non-empty text; `type` one of
apartment/house/land/shop/office/garden/other; `purpose` sale/rent; `status`
available/sold/rented/archived; money fields integers >= 0 or null; `photo_urls`
an array of text; `created_at`/`updated_at` ISO timestamps.

`person` entity: no longer accepted — the People section was removed from the
app (R-260) and the `public.people` table was dropped (migration
20261211000001); a `person` entry is rejected with 400. Deals and obligations
carry buyer/seller/person names as plain text.

`deal` payload: `id` uuid; `property_id` uuid or null; `kind` buy/sell/rent;
`final_price_rial` and `total_commission_rial` integers >= 0; `status`
draft/active/completed/cancelled; `receipts` an array whose amounts are positive
integers; `completed_at` ISO or null.

`obligation` payload: `id` uuid; `kind` cheque/installment/debt; `title`
non-empty; `amount_rial` positive integer; `paid_rial` between 0 and
`amount_rial`; `due_date` ISO; `deal_id` uuid or null; `status`
pending/partial/settled/bounced.

`personal_asset` payload: `id` uuid; `kind` gold/coin/dollar/cash/ other; `name`
non-empty; `amount` a number >= 0; `purchase_price_rial` and
`estimated_sale_price_rial` integers >= 0 or null; `purchase_at` ISO or null.

`journal_entry` payload: `id` uuid; `date` ISO; `kind` income/expense/transfer;
`lines` at least two one-sided lines whose debits equal credits; `deal_id` uuid
or null.

`trash_record` payload: `id` uuid; `kind` and `entity_id` non-empty text; `data`
an object; `deleted_at` ISO; `reason` text.

Unknown or missing payload fields are rejected. Money is always whole Rial
(bigint); 1 Toman = 10 Rial.

### Validation rules

`bank_account` payload:

- `id`: uuid
- `bank_name`: non-empty text
- `account_number_last4`: `null` or exactly 4 digits
- `balance_rial`: integer `>= 0`

`transaction` payload:

- `id`: uuid
- `bank_account_id`: uuid (must exist in `bank_accounts`, or be part of the same
  batch, otherwise the whole request is rejected)
- `amount_rial`: non-zero integer
- `balance_rial`: integer `>= 0` or `null`
- `direction`: `'in'` or `'out'`
- `sms_hash`: text or `null`
- `occurred_at`: ISO timestamp or `null`

Unknown or missing payload fields are rejected. Money is always whole Rial
(bigint); 1 Toman = 10 Rial.

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically — together with `SUPABASE_URL`. Do **not** try to
set it as a custom project secret: the `SUPABASE_` prefix is reserved, and the
Management API rejects it (verified 2026-12-10:
`POST /v1/projects/{ref}/secrets` returns
`400 "Secret name must not start with the SUPABASE_ prefix"`). `list-secrets`
therefore correctly shows no custom secrets for this project. The key is never
hard-coded, never committed, and never logged.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=sync-ingest`,
multipart/form-data with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "sync-ingest", verify_jwt: true}`),
verified ACTIVE version 1. Redeployed 2026-12-10 as version 3 with the Phase 5
entities (D-023) and verified end-to-end the same day: a valid property +
balanced journal entry applied (applied 2), an unbalanced journal entry rejected
with 400 and nothing applied, a deal referencing an unknown property rejected
with 400; test rows deleted afterwards, tables empty again. Redeployed
2026-12-10 as version 4 with the `delete` entity (D-029). The file part in the
multipart body is named `file` and its filename is the entrypoint path — the
server stores files by filename, so a part named `index.ts` with filename `file`
fails with "Entrypoint path does not exist" (found while deploying v4). The
Supabase CLI is not needed; the same deploy can also be done from a machine with
the CLI:

```sh
supabase functions deploy sync-ingest --project-ref rswkfachflzbpzzhhesg
```

Redeploy after every change to `index.ts` — the live function does not follow
the repo automatically.

After deploying, verify the write path end-to-end: call the function once with a
valid test entry and once with an invalid entry, and check that the valid row
lands in `public.transactions` while the invalid request is rejected with `400`.
Until the function is deployed, a direct anon-key insert into
`public.transactions` must still be rejected by RLS — that is the secure
default, not a bug.

## Security notes

- RLS is enabled on `bank_accounts`, `transactions` and `sync_outbox` with
  deliberately NO permissive policies, so the anon key cannot read or write
  these tables directly.
- The service_role key bypasses RLS. It is injected by Supabase into the Edge
  Function runtime only (`SUPABASE_SERVICE_ROLE_KEY`) and must never appear in
  the repo, in logs, in a client, or as a custom project secret (the `SUPABASE_`
  prefix is reserved).
- Owner PIN / authenticated access is a later phase. This function currently
  trusts any caller presenting a valid anon-key JWT (the Supabase gateway
  verifies the JWT before the function runs). Do not treat this as full
  authentication.

## 2026-12-13 (D-107)

This function now passes its own endpoint path constant to `verifyDeviceAuth`
(see `_shared/device_auth.ts`): the Supabase gateway strips the `/functions/v1`
prefix from `req.url`, so the old `new URL(req.url).pathname` check never
matched the app's signature in production. REDEPLOY REQUIRED for this fix to
reach the live project.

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
