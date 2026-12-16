# photo-url Edge Function

Resolves a Storage reference to a short-lived signed URL for display (D-030).

## What it does

- Accepts `POST { ref }` with an `Authorization: Bearer <anon key>` header.
- `ref` must be exactly `property-photos/<property uuid>/<file uuid>.<ext>` and
  still listed in that property's `photo_urls` (audit F-27): orphaned objects
  (removed photo, deleted property) are never signable.
- Returns `{ url }`, a signed URL valid for one hour. The app caches it in
  memory for 50 minutes and re-resolves it when it expires; the storage
  reference itself never expires.
- Any invalid request is rejected with `400`; an unknown photo is `404`.

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically. It is never hard-coded, never committed, and never
logged.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=photo-url`, multipart/form-data
with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "photo-url", verify_jwt: true}`), verified
ACTIVE version 1. The file part is named `file` and its filename is the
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
