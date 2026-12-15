# pin-register Edge Function

Registers a device's random sync key and rotates it (D-033, D-106, F-37/F-38).
`verify_jwt: true`.

- First registration is OPEN (owner decision D-106, risk accepted 2026-12-15):
  device id + sync key, no bootstrap code, no proof. Anyone holding the public
  install file can register — that is the accepted tradeoff, recorded in
  DECISIONS.md; do not re-add a gate without the owner's say-so.
- Rotation requires the current key's proof (v2 form; the legacy no-nonce form
  is transition-only and single-use).
- Registration is rate-limited per source and globally; key expiry/revocation
  lives in docs/SECURITY_LIFECYCLE.md.

## Device proof protocol (current, D-033/F-01)

`verify_jwt: true` (supabase/config.toml) plus a device proof on every call —
the anon key alone is never enough. Headers: `X-Sync-Device` (device id),
`X-Sync-Timestamp` (unix seconds, ±300 s), `X-Sync-Nonce` (32 lowercase hex,
fresh per request), `X-Sync-Proof` = lowercase hex HMAC-SHA256, keyed by the
random per-device sync key, over
`POST\n/functions/v1/<endpoint>\n<timestamp>\n<nonce>\n<sha256 hex of raw body>`.
The nonce is claimed once (replay = rejection); failed proofs lock the
source+device pair (5 failures / 5 min, with wider backstops); successful calls
are quota-limited per device. First registration is open (no bootstrap code,
D-106) through pin-register. A client built without this proof is rejected with
a uniform 401. Shared implementation:
`supabase/functions/_shared/device_auth.ts`.
