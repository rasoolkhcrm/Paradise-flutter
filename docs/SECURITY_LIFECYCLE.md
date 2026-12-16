# Security lifecycle (audit batch 9: F-36/F-37/F-38/F-39/F-43)

## Registration gate (R-369, D-121)

First registration of a NEW device needs the owner's one code word
(no username): pin-register verifies it against a salted
PBKDF2-HMAC-SHA256 hash (600,000 iterations) in the locked-down
`registration_gate` table (RLS + FORCE RLS, no policies,
service-role only; seeded server-side out of band — the code word
and its hash are never in this repo, a log, or the app). Every
failure returns the same generic 401; attempts are rate-limited
per source (10/hour) and globally (100/day) before the derivation,
and never feed the proof-failure lockout. Already-registered
devices are untouched and never see the code-word screen again;
the code word alone can never rotate or take over an existing
device row. This supersedes open registration (D-106), whose
accepted risk ended when real data reached the server. Owner
reset/change is server-side only: update the single
`registration_gate` row with a fresh salted hash (see D-121).
Lifecycle control around registration:

- **Device list + revocation** (Settings → «دستگاه‌های ثبت‌شده», the
  `devices` Edge Function): every registered device is visible with
  label/platform/last-seen; revoking a lost device stamps
  `revoked_at` and its key is rejected everywhere, including
  re-registration under the same id. Self-revoke is refused.
- **Key expiry/rotation**: keys are stamped with a 365-day expiry at
  registration/rotation; the client auto-rotates at 180 days when
  online and on every PIN change. An expired (unrevoked) key is
  refused for normal calls but may still prove a rotation, so a
  device offline past expiry renews itself instead of locking out.
- **New-device key**: generated secure-random first, stored only in
  secure storage. A PIN-derived key is never written to
  SharedPreferences or registered by a new device; secure-storage
  failure registers nothing. Legacy installs keep signing with the
  old derived key until the rotation succeeds.
- **Quotas**: successful first registrations are limited per source
  (10/hour) and globally (100/day); successful authenticated calls
  are limited per device (600/minute). These bound quota/cost
  flooding, on top of the code-word gate.
- **Share tokens** are stored only as SHA-256 hashes. The plaintext
  is returned once at creation and cached on the creating device;
  other devices list/revoke the link without the URL.
- **Device sync keys remain usable plaintext server-side** (HMAC
  verification needs the key). This is a documented residual: a
  database compromise is total for device auth until revocation/
  rotation. Hashing them requires an asymmetric protocol change.

## Wipe confirmation honesty

`X-Wipe-Confirm` is a second HMAC with the **same device key**,
auto-added by the client. It stops cross-endpoint proof reuse; it is
**not** PIN proof and **not** a second factor. The PIN step is
enforced locally in the app before the wipe call. The server never
sees the PIN: a server-side verifier for a 4-digit PIN would be a
brute-force target, so none is stored.

## Legacy proof transition (removal trigger)

Pathless sync-ingest proofs and no-nonce legacy rotation proofs are
accepted only for v1.9.12-era clients. Presenting a nonce forces the
v2 form (no downgrade); a legacy rotation proof is single-use (its
hash is claimed as a nonce, closing the 300-second replay window).
**Removal trigger:** every owner device on a post-transition release
for 30 days → set `PARADISE_DISABLE_LEGACY_PROOFS=1` on the Edge
Functions → delete the legacy code paths in the next batch.
Update 2026-12-16 (external audit A-05): the flag IS now set live,
so legacy proof forms are refused; deleting the dead code paths is
a later batch.

## Auth hardening (F-38)

- Source IP: only `cf-connecting-ip` is trusted by default
  (gateway-set; live behaviour unverified from the repo).
  `x-real-ip`/`x-forwarded-for` require
  `PARADISE_TRUST_PROXY_HEADERS=1`. Absent header = shared
  `unknown` source; pair/device counters still apply.
- Lockout is pair-keyed (source+device, 5/hour → 5 min) with
  source-only (50/hour) and device-only (100/hour → 15 min)
  backstops: a known device id is not a cheap DoS lever and a
  shared carrier-NAT address does not lock every device behind it.
  Success resets only the pair counter.
- DB/lockout-store errors fail closed (generic `unavailable`),
  are logged, and never count as proof failures.
- All credential failures return one uniform error; a coarse code
  distinguishes only clock skew, unavailability and rate limiting.
- Device ids must be UUIDs. Pruning is awaited and bounded.

## Windows (F-36)

Single instance via a named mutex: a second launch focuses the
existing window and exits. Autostart opens the full PIN window at
logon — no tray/hidden/background start — and the settings text says
so. The OS Startup state is respected both ways; OS call failures
are reported with the real state.

## Upgrade/downgrade (F-43)

The local schema version is stamped at startup; a stamp from a
newer build makes whole-list saves refuse to overwrite. Unknown
fields in stored rows survive an older build's whole-list save.
One structurally bad row is quarantined (preserved verbatim on
save, skipped on load) instead of killing its entity list; a
future build that understands it repairs it by parsing it.
Unknown queue versions are quarantined verbatim and never
overwritten by an older build.

## Deploy order (batch 9)

1. Migration `20261215000006_security_lifecycle_and_reproducibility.sql`
   (idempotent over live config; creates the private
   `property-photos` bucket definition, revokes table grants,
   FORCE RLS, constraints/indexes, device lifecycle columns,
   share-token hashing, rate/lockout RPCs).
2. Edge Functions: all handlers (Authorization shape check), shared
   `device_auth`, `pin-register`, `share-links`, `public-share`,
   and the new `devices` function.
3. Client release (owner's explicit order, as always).

`public.sync_outbox` is intentionally **not** dropped: wipe RPCs
still reference it, so it is not proven dead. It is locked down
(grants revoked, FORCE RLS) pending a separately verified removal.

## Release supply chain (audit F-40, R-363)

- Release tags must match `vX.Y.Z` exactly, point at a commit on
  `main`, match the pubspec version, and increase versionCode.
  If a GitHub release for the tag already exists the workflow
  fails instead of replacing its assets.
- Every release publishes exactly two app assets (Windows
  portable zip, Android ARMv8 APK) plus `SHA256SUMS.txt` and an
  SPDX SBOM (`SBOM.spdx.json`) generated from `pubspec.lock`.
  Verify downloads against the checksums.
- The Windows zip is **unsigned**: no code-signing certificate
  is available, so Windows SmartScreen may warn. This is a
  known residual; the SHA-256 checksum is the integrity check.
- Secret scans never print values (filenames / pattern names
  only), cover history including merge diffs, and fail closed.
- Residuals that need a live Gradle run or repo settings, not
  code: Gradle dependency lockfiles / verification metadata
  (generate with `./gradlew --write-locks` and
  `--write-verification-metadata sha256` on a machine with the
  Android SDK, then commit the results), and a GitHub
  environment/reviewer gate on the release job (repository
  settings, owner action). Build-provenance attestation is not
  published; checksums + SBOM are the current substitute.
