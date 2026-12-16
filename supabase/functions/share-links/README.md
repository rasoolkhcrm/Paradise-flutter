# share-links Edge Function

Creates, lists and revokes public share links for property files (D-031, old
R-046).

## What it does

- Accepts `POST { action, ... }` with an `Authorization: Bearer
  <anon key>`
  header.
- `create`: `{ property_id, expires_at, allow_location,
  photo_paths }`. The
  property must exist; `expires_at` must be a future ISO timestamp or null (no
  expiry); every photo path must be a storage reference inside this property's
  folder (`property-photos/<property uuid>/...`). The token is 32 random hex
  characters. Returns `{ link }`, including the public URL, built with the real
  project origin (old R-241):
  `<SUPABASE_URL>/functions/v1/public-share?token=<token>`.
- `list`: `{ property_id }`. Returns `{ links }`, newest first.
- `revoke`: `{ token }`. Sets `enabled=false`; the link stops opening at once.
  Returns `{ ok: true }`; an unknown token is 404.
- Any invalid request is rejected with `400` and nothing is written. The public
  page itself is the `public-share` function (verify_jwt false); this function
  never renders it.

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically. It is never hard-coded, never committed, and never
logged. RLS is enabled on `share_links` with deliberately NO permissive
policies.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=share-links`,
multipart/form-data with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "share-links", verify_jwt: true}`),
verified ACTIVE version 1. The file part is named `file` and its filename is the
entrypoint path (see photo-upload/README.md). Redeploy after every change to
`index.ts`.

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
