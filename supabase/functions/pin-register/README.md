# pin-register Edge Function

Registers a device's random sync key and rotates it (D-033, R-369/D-121,
F-37/F-38). `verify_jwt: true`.

- First registration of a NEW device needs the owner's one code word (R-369,
  superseding open registration D-106): body
  `{ syncKeyHex, deviceId, codeWord }`. Only a salted PBKDF2-HMAC-SHA256 hash is
  stored, in the locked-down `registration_gate` table (RLS on, no policies,
  service-role only; seeded server-side out of band — the code word and its hash
  are never in this repo or in a log). Wrong, missing or malformed code,
  exhausted attempt quota and an unseeded gate all return the same generic 401.
  Attempts are rate-limited per source and globally before the derivation;
  codeless requests consume no quota. Already-registered devices are untouched,
  and the code word alone can never rotate or take over an existing row (correct
  code + the exact registered key only re-confirms that registration).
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
are quota-limited per device. First registration of a new device needs the owner
code word (R-369) through pin-register. A client built without this proof is
rejected with a uniform 401. Shared implementation:
`supabase/functions/_shared/device_auth.ts`.
