# sync-ingest Edge Function

The only write path into the financial tables of the Paradise-Flutter
Supabase project. The Flutter app calls this function with the anon
key; the function validates every entry strictly and then writes with
the service_role key, which bypasses Row Level Security.

## What it does

- Accepts `POST { entries: [{ entity, entity_id, payload }] }` with an
  `Authorization: Bearer <anon key>` header.
- `entity` must be `bank_account` or `transaction`.
- Every entry is validated **before** anything is written. Any invalid
  entry rejects the whole request with `400` and nothing is applied.
- `bank_account` entries are upserted by `id`.
- `transaction` entries are inserted with `onConflict: 'sms_hash'`
  and duplicates ignored, so a re-sent SMS is skipped, never
  duplicated. Before inserting, entries whose `id` or `sms_hash`
  already exists are skipped: `onConflict` alone is not enough,
  because a re-sent entry carries the same `id` and would violate
  the primary key first (fixed 2026-12-10 after an end-to-end test
  returned 500 on a re-send).
- Returns JSON `{ applied, skipped, errors }`.

### Validation rules

`bank_account` payload:

- `id`: uuid
- `bank_name`: non-empty text
- `account_number_last4`: `null` or exactly 4 digits
- `balance_rial`: integer `>= 0`

`transaction` payload:

- `id`: uuid
- `bank_account_id`: uuid (must exist in `bank_accounts`, or be part
  of the same batch, otherwise the whole request is rejected)
- `amount_rial`: non-zero integer
- `balance_rial`: integer `>= 0` or `null`
- `direction`: `'in'` or `'out'`
- `sms_hash`: text or `null`
- `occurred_at`: ISO timestamp or `null`

Unknown or missing payload fields are rejected. Money is always whole
Rial (bigint); 1 Toman = 10 Rial.

## Required secret

None to set. The function reads the service_role key **only** from
the environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase
injects into Edge Functions automatically — together with
`SUPABASE_URL`. Do **not** try to set it as a custom project secret:
the `SUPABASE_` prefix is reserved, and the Management API rejects
it (verified 2026-12-10: `POST /v1/projects/{ref}/secrets` returns
`400 "Secret name must not start with the SUPABASE_ prefix"`).
`list-secrets` therefore correctly shows no custom secrets for this
project. The key is never hard-coded, never committed, and never
logged.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=sync-ingest`,
multipart/form-data with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "sync-ingest", verify_jwt: true}`),
verified ACTIVE version 1. The Supabase CLI is not needed; the same
deploy can also be done from a machine with the CLI:

```sh
supabase functions deploy sync-ingest --project-ref rswkfachflzbpzzhhesg
```

Redeploy after every change to `index.ts` — the live function does
not follow the repo automatically.

After deploying, verify the write path end-to-end: call the function
once with a valid test entry and once with an invalid entry, and check
that the valid row lands in `public.transactions` while the invalid
request is rejected with `400`. Until the function is deployed, a
direct anon-key insert into `public.transactions` must still be
rejected by RLS — that is the secure default, not a bug.

## Security notes

- RLS is enabled on `bank_accounts`, `transactions` and
  `sync_outbox` with deliberately NO permissive policies, so the anon
  key cannot read or write these tables directly.
- The service_role key bypasses RLS. It is injected by Supabase
  into the Edge Function runtime only (`SUPABASE_SERVICE_ROLE_KEY`)
  and must never appear in the repo, in logs, in a client, or as a
  custom project secret (the `SUPABASE_` prefix is reserved).
- Owner PIN / authenticated access is a later phase. This function
  currently trusts any caller presenting a valid anon-key JWT (the
  Supabase gateway verifies the JWT before the function runs). Do not
  treat this as full authentication.
