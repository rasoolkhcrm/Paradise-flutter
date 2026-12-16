# photo-upload Edge Function

Uploads one property photo into the private Storage bucket `property-photos`
(D-030, old R-040).

## What it does

- Accepts `POST { property_id, filename, content_base64 }` with an
  `Authorization: Bearer <anon key>` header.
- `property_id` must be the uuid of an existing property; the photo is stored
  under that property's folder.
- `filename` must end in `.jpg`, `.jpeg`, `.png` or `.webp`; the stored object
  name is a fresh random uuid, never the uploaded name.
- `content_base64` must decode to at most 5 MB and must start with JPEG, PNG or
  WebP magic bytes (old R-136), checked server-side as well as in the app.
- Returns `{ ref }` where ref is
  `property-photos/<property uuid>/<file uuid>.<ext>`. The app records the ref
  in the property row and syncs it; the ref itself never expires. Display uses
  short signed URLs from the `photo-url` function.
- Any invalid request is rejected with `400` and nothing is stored; a missing
  property is `404`.

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically. It is never hard-coded, never committed, and never
logged. The bucket is private with no permissive Storage policies — do NOT "fix"
a rejected upload by adding a public policy.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=photo-upload`,
multipart/form-data with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "photo-upload", verify_jwt: true}`),
verified ACTIVE version 1. The file part is named `file` and its filename is the
entrypoint path — the server stores files by filename, so a part named
`index.ts` with filename `file` fails with "Entrypoint path does not exist".
Redeploy after every change to `index.ts` — the live function does not follow
the repo automatically.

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
