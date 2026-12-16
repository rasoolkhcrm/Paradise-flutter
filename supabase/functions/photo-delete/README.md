# photo-delete Edge Function

Deletes one orphaned property-photo object from the private `property-photos`
bucket (audit F-27/F-30): a removed photo, or a queued upload whose property was
deleted before registration.

- Accepts `POST { ref }` with device authentication (D-033).
- `ref` must be exactly `property-photos/<property uuid>/<file uuid>.<ext>`.
- A photo still listed in its property's `photo_urls` is refused (`409`):
  orphans only, so a live photo can never vanish from the other device.
- Idempotent: deleting a missing object succeeds.

## Required secret

None to set. The service_role key comes only from the injected
`SUPABASE_SERVICE_ROLE_KEY` environment variable.

## Deploy

New function (batch 8): deploy with `verify_jwt: true` like photo-url, after the
migration (none needed for this function) and before/with the client release
that calls it. The client treats a missing function as a retryable cleanup
failure and keeps the tombstone queued, so deploying the client first cannot
lose data — but deploy this first anyway.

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
