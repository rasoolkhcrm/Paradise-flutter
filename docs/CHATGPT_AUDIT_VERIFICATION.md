# ChatGPT Deep Audit — Verification Record

Source: `~/workspace/user/files/Paradise_flutter_deep_audit_fa.md` (ChatGPT, Persian).
Audit scope: main at commit `9f326b0850bd7d0a366aecc1fe66bf2e36991fce`, last release v1.4.0
(commit `fd3ff5a5`). Verified 2026-12-11 against a fresh clone at exactly `9f326b08`
(main had not moved since the audit). Fixes pushed to main 2026-12-11; no release
built or tagged — the owner has not authorized one.

Historical note (2026-12-12): F-04's one-time bootstrap code was later REMOVED by
the owner's explicit order (R-334, D-106) — first registration is open now and the
bootstrap_codes table is dropped. The F-04 sections below describe the state as
built on 2026-12-11, before that removal. F-04's lockout parts (per-source and
per-device proof-failure lockout) are still in force.

Severity is judged for THIS app: single manager, single device in practice, anon key
public by design. Nothing here is inflated.

## Verdicts

| Finding | Verdict | Real severity | Fixed? |
|---|---|---|---|
| F-01 Replay / cross-endpoint signatures | CONFIRMED | Lower than the audit's CRITICAL | Yes (R-289, D-069) |
| F-02 Corrupt PIN → setup bypass | CONFIRMED | LOW | Yes (R-295, D-074) |
| F-03 Background SMS before PIN | CONFIRMED | MEDIUM-LOW | Yes (R-296, D-075) |
| F-04 First-registration race + global lockout | CONFIRMED | HIGH for the race; lockout LOW | Yes (R-290, R-291, R-292; D-070, D-071, D-069) |
| F-05 Non-atomic wipe | CONFIRMED | LOW | Yes (R-293, D-072) |
| F-06 sync-pull 5000 cap | CONFIRMED | LOW | Yes (R-294, D-073) |
| F-07 INTERNET in v1.4.0 | CONFIRMED, already fixed on main | — (was the live blocker) | Already fixed (R-285, D-067) |
| F-08 PIN-derived key, fixed salt | CONFIRMED | LOW–MEDIUM | Yes (R-297, R-298, D-076) |
| F-09 Unawaited queue writes | CONFIRMED | LOW–MEDIUM | Yes (R-299, D-077) |
| F-10 JSON local storage | CONFIRMED | LOW now, MEDIUM as debt | NOT done — planned phase (R-305, D-081) |
| F-11 No CI | CONFIRMED in substance; failure-count sub-claim PARTIAL | MEDIUM | Yes (R-301, D-079); branch protection needs the owner (R-306) |
| F-12 Debug-signing fallback | CONFIRMED | LOW–MEDIUM | Yes (R-302, D-080) |
| F-13 No config.toml | CONFIRMED | LOW–MEDIUM (latent) | Yes (R-300, D-078) |
| F-14 No LICENSE / Dependabot | CONFIRMED for the absences; "newer versions" sub-claim PARTLY supported | MEDIUM for LICENSE | Dependabot yes (R-303); LICENSE needs the owner (R-304) |

## Evidence per finding

### F-01 — Replay / cross-endpoint signatures — CONFIRMED
- Zero `nonce` hits repo-wide at `9f326b08`. Signed data was
  `${timestamp}\n${rawBody}` only — no method, no path. `verifyDeviceProof` checked
  only timestamp ±300s, proof format, the device row and the HMAC.
- All 6 call sites passed `(req, supabase, rawBody)`; sync-pull and wipe-data both
  send `{}` through the same signer, so a sync-pull proof was byte-identical to a
  valid wipe-data proof.
- Real severity lower than CRITICAL: proofs travel over HTTPS; capture needs a
  compromised device or network path; a replayed server-only wipe does not touch
  the phone, and the proof stops working after the wipe deletes `device_auth`.
- Fix (R-289, D-069): signed data is now
  `POST\n/functions/v1/<endpoint>\n<timestamp>\n<nonce>\n<sha256(body)>`;
  headers X-Sync-Device / X-Sync-Timestamp / X-Sync-Nonce (32 fresh hex chars per
  call) / X-Sync-Proof; one-time `(device_id, nonce)` acceptance in `device_nonces`
  (endpoint recorded); pathless form accepted ONLY on sync-ingest; wipe-data needs
  an extra X-Wipe-Confirm HMAC. Server: `supabase/functions/_shared/device_auth.ts`;
  client: `lib/supabase/device_auth.dart`. Live rejection calls 11/11 pass; Node
  harness on the real shared verifier 24/24.

### F-02 — Corrupt PIN → setup bypass — CONFIRMED
- `lib/auth/pin_auth.dart` `_load()` returned null on any parse error; `isSet` was
  just `record != null`; `setPin` overwrote the same key `pin_auth_v1`;
  `lib/auth/pin_lock.dart` `_init()` caught read errors into `isSet=false` → setup
  screen; the old ledger stayed reachable.
- Real severity LOW: it needs a local private-storage write, which already exposes
  the data.
- Fix (R-295, D-074): `PinStatus {absent, valid, corrupt}` (`PinAuth.status`, never
  throws; storage read error = corrupt); `PinRecord.fromJson` throws on an unknown
  record version (a missing version stays valid as legacy); `setPin` refuses when
  the status is not absent; new `_PinPhase.corrupt` recovery screen (Persian) with
  exactly retry or an explicit reset; the reset wipes local data only
  (`SharedPreferences.clear()` + best-effort deletion of the `paradise_photos`
  folder and `paradise_local.json`) — the server copy is NOT deleted. Tests for
  corrupt JSON, unknown version and storage error.

### F-03 — Background SMS before PIN — CONFIRMED
- `ParadiseSmsReceiver.kt` checked only RECEIVE_SMS; `ParadiseBootReceiver.kt`
  checked nothing; `backgroundSmsMain()` checked only `Permission.sms`, no
  `PinAuth`; no `background_processing_enabled` flag existed repo-wide.
- This was a conflict between two deliberate designs (background-SMS-while-dead is
  intentional R-020/D-021 vs the PIN rule for the foreground flow).
  Real severity MEDIUM-LOW.
- Fix (R-296, D-075): `lib/background/background_gate.dart`
  (`BackgroundProcessingGate`, durable `background_processing_enabled` flag set ONLY
  from `PinLock._unlock()` after unlock, `isEnabled()` requires flag == true AND a
  valid PIN record, `disable()` for hygiene); `backgroundSmsMain()` checks the gate
  FIRST; the Kotlin receivers and the foreground service re-check it fail-closed
  (native read of `FlutterSharedPreferences`, keys
  `flutter.background_processing_enabled` and `flutter.pin_auth_v1` — correct per
  `shared_preferences_android 2.5.5` source but never run on a device). SMS stays in
  the system inbox until then. Kotlin was NOT compiled on this VM (no Android SDK).

### F-04 — First-registration race + global lockout — CONFIRMED
- `pin-register` inserted the first key with no proof when no row existed
  (documented in the file and D-033); lockout was global on the single `primary`
  row, read-modify-write (not atomic), no per-source tracking; malformed proofs did
  not count but any well-formed wrong proof did. `device_auth` had 0 rows — the race
  was open. Lockout DoS was real but low-impact (5 min per 5 garbage proofs,
  repeatable).
- D-033's "they gain nothing else" was WRONG: a first-registrant who knows the key
  can read everything via sync-pull.
- Fix (R-290, R-291, R-292; D-070, D-071, D-069):
  - `bootstrap_codes` table (SHA-256 hash only, 7-day expiry, single-use atomic
    consume); first registration is refused without a valid unused code.
  - Per-source lockout (first `x-forwarded-for` entry, 5 failures → 5 min) via
    atomic RPCs `record_proof_failure` / `reset_proof_failures`, plus a per-device
    backstop (20/hour → 15 min).
  - One `device_auth` row per device (client UUID v4 as X-Sync-Device, stored in
    SharedPreferences, not a secret), replacing the single `primary` row.
  - Live verification: bootstrap consume twice → 1 row then 0 rows; 5 failures
    recorded, then the lockout engaged. Known limit: the per-source counter has no
    time window (resets only on a successful proof); the per-device backstop has
    the 1-hour window.
  - **Owner step (exact):** in the Supabase Dashboard, Paradise-Flutter project
    (`rswkfachflzbpzzhhesg`), SQL Editor, run exactly:
    `insert into public.bootstrap_codes (code_hash) values (encode(sha256('YOUR-CODE-HERE'::bytea), 'hex'));`
    (replace `YOUR-CODE-HERE` with a code of his choice, 8–64 characters, no
    spaces). Then in the app, when it asks for the setup code (first registration,
    or Settings → sync card "وارد کردن کد راه‌اندازی" button), enter the same code
    once. It is consumed on first use. One code per device; after a wipe a fresh
    code is needed before re-registering; unused codes expire after 7 days.
    No valid bootstrap code was ever sent anywhere; `device_auth` still has 0 rows;
    no bootstrap codes, nonces, or wipe operations exist; test `proof_failures`
    rows were deleted (0 left); all user tables verified 0 rows before and after.

### F-05 — Non-atomic wipe — CONFIRMED
- Storage first (batches of 100), then tables one by one (`device_auth` last), no
  transaction/RPC; on failure it returned 500 WITH partial deleted counts, but the
  Flutter client discarded the body (`EdgeFunctionException` carried only
  message+status) and the page wrongly said "nothing was deleted". Retry recovered
  (idempotent, proof survives because `device_auth` is last). Real severity LOW.
- Fix (R-293, D-072): `wipe_operations` table; relational deletes in ONE
  transaction via RPC `wipe_all_tables()` (children first, `device_auth` last);
  storage in batches of 100 with progress stored; resume via
  `POST {resume:true, operation_id, resume_token}` with a 256-bit one-time token
  (only SHA-256 stored); `EdgeFunctionException` now carries the response body;
  `WipeOutcome.partial` + resume button. Live test: `wipe_all_tables` on empty
  tables returns cleanly. The single-wipe rule (R-288) is unchanged.

### F-06 — sync-pull 5000 cap — CONFIRMED
- `select("*").order(ascending).limit(5000)` per table, no cursor / `has_more`;
  client `fetchSnapshot()` was a single call, no paging loop; truncation was
  silent; beyond 5,000 transactions the newest never reached the second device.
  Real severity LOW (the owner's volume is nowhere near 5,000; only the second
  device's view truncated; the phone stays the source of truth).
- Fix (R-294, D-073): RPC `sync_pull_page(p_table, p_cursor_value, p_cursor_id,
  p_limit)` with keyset `(order_col, id)`, limit+1 probe, `has_more` +
  `next_cursor`, NULL `occurred_at` coalesced to `-infinity`; client
  `fetchAllPages()` loops (max 200 pages) with dedupe by id. Live test: paging
  over 3 synthetic transactions sharing one `occurred_at` returned all 3 in order.
  Migration `20261211000003` revokes RPC EXECUTE from anon/authenticated/public
  (SECURITY DEFINER, search_path pinned) — before it, anon could call
  `sync_pull_page` via PostgREST (HTTP 200); RLS returned no rows so nothing
  leaked, but the device proof was bypassable as a gate; after the fix anon RPCs
  return 401.

### F-07 — INTERNET in v1.4.0 — CONFIRMED, already fixed on main
- v1.4.0 manifest has 0 INTERNET; main fixed it (commit `cfca3ce`), regression
  test exists; `uploadOutbox` unsigned at `fd3ff5a5`, signed on main (commit
  `259e41d`); `git rev-list --count fd3ff5a5..HEAD` = 19 exactly as the audit said;
  v1.4.0 run `48687635979` proves only that the old commit built.
- Already fixed on main (R-285, D-067); the live risk is only that no release from
  main exists yet and the regression tests never ran in CI.

### F-08 — PIN-derived key, fixed salt — CONFIRMED
- Salt fixed `paradise-sync-v1`, PBKDF2 100k, key hex in cleartext SharedPreferences
  (an attacker reading prefs takes the key directly, no PIN brute-force needed);
  the PIN hash itself is properly salted (fresh random 16-byte salt + lockout) —
  only the sync key had the fixed salt; no `allowBackup` / backup-rules anywhere,
  Android defaults `allowBackup=true`, so Auto Backup exported both secrets to
  Google Drive; no `flutter_secure_storage` dependency. Real severity LOW–MEDIUM.
- Fix (R-297, R-298, D-076): random 32-byte per-device key in
  `flutter_secure_storage` (`^9.2.0`, resolved 9.2.4), `SecureKeyStore`
  abstraction, staged pending key promoted only after the server confirms,
  crash-safe ordering (migrated flag set before legacy keys removed), migration
  trigger wired into `DataWipe._defaultRegisterDevice` via `_tryMigrateSyncKey`
  and into `SupabaseService.ensureDeviceRegistered` (best-effort, offline defers,
  old key keeps signing); `android:allowBackup="false"` on `<application>`.

### F-09 — Unawaited queue writes — CONFIRMED
- Both `_save()`s used `unawaited(prefs.setString(...))`, returned void, no error
  handling/logging, no serial writer; "restart" tests used an in-memory mock that
  cannot catch the kill-window. Real severity LOW–MEDIUM (window is milliseconds
  via Android `apply()`; the ledger re-enqueue rebuild bounds damage to
  delayed/duplicate sync).
- Fix (R-299, D-077): shared `SerialPrefsWriter` (one writer per queue, latest
  snapshot wins, mutation Future completes only after the durable write, failures
  logged in `lastSaveError`, never swallowed/thrown); `enqueue` /
  `removeConfirmed` / `markFailed` return `Future<void>`; `upsert` keeps its sync
  `bool` signature with durability via `flush()` (the analyzer rejected a
  `Future<bool>` override); `backgroundSmsMain()` awaits
  `PersistentOutbox.instance.flush()`; photo drain awaits each `remove`.

### F-10 — JSON local storage — CONFIRMED
- Whole-list JSON rewrite per mutation in `JsonStore` / `phase5_store`;
  `ledger_store.dart` is 1,808 lines; no SQLite/Drift; no cross-key atomicity.
  Nuances: ledger writes ARE awaited with success reporting, and a `_applyQueue`
  serialiser prevents same-list clobbering; the `LedgerBackend` seam is already
  structured for migration. Real severity LOW now, MEDIUM as scalability debt.
- **NOT done — recorded as a planned phase (R-305, D-081).** The SQLite/Drift
  migration is a big rewrite; it was explicitly excluded from this job.

### F-11 — No CI — CONFIRMED in substance; failure-count sub-claim PARTIAL
- `.github/workflows/` contained only `release.yml`, triggered on `v*` tag pushes,
  no analyze/format/test/secret-scan step; STATUS.md's 723/723 claim was unenforced
  in CI.
- "5 failed in the last 10 runs" is PARTIAL / unverifiable as stated: the helper
  caps `list-runs` at 5 (visible last 5: 3 success, 2 failure — v1.3.1 tag
  `48657586034` failed on Windows MSVC STL1011 in `local_auth_windows`, v1.3.0+11
  tag `48645135223` failed the version gate). 5 documented failures exist across
  the 17-run history, including a Kotlin comment error on the first v1.2.0 attempt
  and two hardcoded `unzip.exe` path failures (v0.1.0, v1.0.0). The unzip path is
  now a fallback chain, not a single hardcoded path.
- Fix (R-301, D-079): new `.github/workflows/ci.yml` (PR + push to main, Flutter
  3.50.2; jobs: `check` = `dart format --output=none --set-exit-if-changed lib/
  test/` + `flutter analyze --no-fatal-infos` + grep secret scan + advisory
  `flutter pub outdated || true`; `test` = full `flutter test`; `build` matrix =
  `flutter build apk --debug` + `flutter build windows --debug`); release.yml
  unzip step replaced with an Expand-Archive shim
  (`.github/workflows/unzip-shim.ps1` + `.cmd`, supports only `-q`, `-o`,
  `-d <dir>`; verified flutter-action's `setup.sh` line 54 invokes `unzip` under
  Git Bash, so the shim only needs to cover that).
- Caveats: the CI format job WILL fail on first run — 85 files under `lib/` /
  `test/` were not dart-format clean (a `dart format` run rewrote 85 files and was
  reverted); Dependabot already opened PRs and two CI runs on Dependabot PRs
  already failed (consistent with the format failure); the Windows unzip shim is
  unproven until a real Windows runner runs it; the Gradle guard never executed
  here (no Android SDK/JDK) — if the Kotlin DSL has an error, CI's Android job
  fails at configuration and a broken script would break the next release, so the
  next CI run must be watched before any tag is pushed.
- Branch protection (R-306, D-081): could NOT be enabled — the helper has no such
  operation. The owner must click: GitHub → Settings → Branches → Add branch
  protection rule for `main` → require status checks (`Format, analyze, secrets,
  outdated`, `Flutter tests`, `Debug build smoke (android)`, `Debug build smoke
  (windows)`). The checks only appear after CI has run once on main.

### F-12 — Debug-signing fallback — CONFIRMED
- `build.gradle.kts` fell back to debug signing for release when `key.properties`
  was absent (deliberate, documented); CI always restores the keystore from
  secrets, so the risk was confined to local builds. Real severity LOW–MEDIUM.
- Fix (R-302, D-080): the release build now throws a clear Gradle error when
  `android/key.properties` is missing/incomplete (checked at configuration time
  only when a release task is requested; `doFirst` guard on `packageRelease` /
  `packageReleaseBundle` as backstop); local release-mode testing via the new
  `internal` build type (`./gradlew assembleInternal`, always debug-signed) or
  `allowDebugSigning=true` in user-level `~/.gradle/gradle.properties` (never
  committed).

### F-13 — No config.toml — CONFIRMED
- `supabase/` had only `functions/` and `migrations/`; `verify_jwt` existed only
  as prose in READMEs; wipe-data inlined the verifier (lines 139–219) because the
  Management API multipart deploy flattened imports — but the 5 verifier functions
  were byte-identical to `_shared` (no drift yet), and the R-266 CLI redeploy
  bundled `../_shared` imports properly for the other six functions, so the inline
  copy may no longer be necessary. Real severity LOW–MEDIUM (latent maintenance
  risk, not an active bug).
- Fix (R-300, D-078): `supabase/config.toml` pinning `verify_jwt` for all 8
  functions (public-share false, rest true); wipe-data now imports
  `../_shared/device_auth.ts` (no inline copy); parity tests assert all 7 verifier
  functions import shared.

### F-14 — No LICENSE / Dependabot — CONFIRMED for the absences
- No LICENSE anywhere, no `dependabot.yml`, no `renovate.json`, no
  dependency-audit workflow; `pubspec.lock` pins versions so CI resolves
  deterministically. The "newer incompatible versions" sub-claim is only PARTLY
  supported: the documented incompatibility was a newer runner toolchain
  (VS 18 / MSVC 14.52 vs pinned `local_auth_windows 2.0.2`), not newer package
  versions. Missing LICENSE is genuinely MEDIUM for a public repo.
- Fix (R-303, D-080): `.github/dependabot.yml` (weekly, pub + GitHub Actions, max
  5 open PRs). `flutter pub get` notes "22 packages have newer versions
  incompatible with dependency constraints" — expected; Dependabot surfaces them
  one by one.
- **LICENSE: NOT added (R-304, D-081).** It needs the owner's decision: MIT
  (simplest, most permissive) vs Apache-2.0 (adds an explicit patent grant).

## Deployed server state (new project rswkfachflzbpzzhhesg only)

Edge Functions live after this job: pin-register v2, sync-ingest v7, sync-pull v4,
photo-upload v3, photo-url v4, share-links v3, wipe-data v3 (public-share untouched
v1, `verify_jwt: false` deliberate). Migrations applied live: `20261211000002`
(tables `device_nonces`, `bootstrap_codes`, `wipe_operations`, `proof_failures`;
column `device_auth.failed_window_start`; RPCs) and `20261211000003` (revoke RPC
EXECUTE from anon/authenticated/public + SECURITY DEFINER, search_path pinned).
Live verification: RPC tests on real data (wipe_all_tables on empty tables,
sync_pull_page paging with 3 synthetic transactions sharing one `occurred_at`,
record_proof_failure ×5, bootstrap consume twice → 1 row then 0 rows, anon RPCs →
401, anon sync_pull_page with a real row → `[]`); live rejection calls 11/11 pass
(unsigned → 401 missing X-Sync-Device; wrong proof → 401 device not registered;
pin-register wrong code → 401; no code → 401; bad device id → 400); Node harness
against real `_shared/device_auth.ts` 24/24 pass.
**No user data was touched: all user tables verified 0 rows before and after.**
The old Paradise project (`kzdiaytylivfpuhdmueh`) was never touched.

## What the owner can only confirm on his phone (after the next release he approves)

- First registration with a bootstrap code (he must create the code first — see
  F-04 above); sync end-to-end (upload + pull); wipe resume; key migration on the
  next unlock; background SMS gate before/after first unlock and after reboot;
  fingerprint; lock-screen notification rendering; TGJU reachability from his
  network; Obligations redesign feel with real data.
- The v2 protocol means v1.4.0 on his phone will fail sync until the next release
  (expected — v1.4.0 cannot connect at all anyway, R-285).
- The Kotlin receiver behaviour and the Gradle guard were never compiled on this
  VM (no Android SDK/JDK). The next CI run and the next release build are the
  proof; watch the next CI run before pushing any tag.
- The CI format job will fail until the `dart format` pass is done (85 files).
