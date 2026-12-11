# Claude Deep Audit — Verification Record

Source: the Claude deep-audit round ordered by the owner on 2026-12-11
("ادامه بده" / "fix them"). Audit scope: main at commit
`4653942b1ab62ffba40915261ee3729b0ce17a59` (client agent's
P-03/P-06/P-09/P-10/P-11 push; the server agent's work was already on
main at `94fd2ba0`). Verified 2026-12-11 against the real files on
main, in three agents — server (P-01/P-02/P-05/P-07/P-08/P-12),
client (P-03/P-06/P-09/P-10/P-11) and CI/docs (P-04/P-12 CI job /
P-13/P-14/P-15/P-16, this file). Fixes pushed to main 2026-12-11; no
release built or tagged — the owner has not authorized one.

Severity is judged for THIS app: single manager, single device in
practice, anon key public by design. Nothing here is inflated.

Note on wording: the two earlier agents' reports were not in this
agent's context, so their R-307..R-318 / D-082..D-089 texts in
REQUIREMENTS.md and DECISIONS.md are written from the round's
handoff descriptions and verified against the real code cited here —
not copied from reports this agent could not read. Where the handoff
was imprecise, the code decides and the difference is recorded
(P-12 "9/9 files", P-15, D-086/D-087 collision).

## Verdicts

| Finding | Verdict | Real severity | Fixed? |
|---|---|---|---|
| P-01 Public share returns HTML | CONFIRMED | LOW | Yes (R-307, D-082) |
| P-02 Proof not bound to body | CONFIRMED | MEDIUM | Yes (R-308, D-083, D-084) |
| P-03 PIN store weak | CONFIRMED | MEDIUM | Yes (R-313, R-314, D-086, D-087); ledger encryption NOT done — planned phase (R-318) |
| P-04 Release workflow unchecked | CONFIRMED | MEDIUM | Yes (R-319, D-090) |
| P-05 Wipe pagination / empty | CONFIRMED | LOW | Yes (R-309) |
| P-06 dotenv silently offline | CONFIRMED | MEDIUM (was a live dev blocker) | Yes (R-315) |
| P-07 Lockout source IP | CONFIRMED | LOW–MEDIUM | Yes (R-310) |
| P-08 Unpinned supabase-js / serve | CONFIRMED | LOW | Yes (R-311) |
| P-09 PBKDF2 on UI isolate | CONFIRMED | LOW–MEDIUM | Yes (R-314, D-087) |
| P-10 Unbatched uploads | CONFIRMED | LOW | Yes (R-316, D-088) |
| P-11 Clock skew invisible | CONFIRMED | LOW | Yes (R-317, D-089) |
| P-12 No Deno tests / CI job | CONFIRMED | LOW | Yes (R-312, R-320, D-091) |
| P-13 Stale docs | CONFIRMED | LOW | Yes (R-321, D-092) |
| P-14 Keystore only in secrets | CONFIRMED | MEDIUM (owner action) | NOT done by the assistant — owner action (R-322, D-092) |
| P-15 Dependabot PRs unreviewed | PARTIAL | LOW | Reviewed, none merged (R-323, D-093) |
| P-16 Manifest cleartext | CONFIRMED | LOW | Yes (R-324, D-093) |

## Evidence per finding

### P-01 — Public share returns HTML — CONFIRMED
- `supabase/functions/public-share/index.ts:11-17`: "This function
  returns JSON ONLY (P-01). It used to return a full HTML page, but
  Supabase rewrites text/html responses to text/plain unless the
  project has a custom domain, so customers saw raw tags instead of
  a page." The page lives as a static file (`docs/share/index.html`,
  served by GitHub Pages) and renders with textContent, never
  innerHTML.
- Fix (R-307, D-082): JSON-only function plus the static page; the
  share token is the only credential in the URL (D-085).

### P-02 — Proof not bound to body — CONFIRMED
- `lib/supabase/device_auth.dart:429-431`: the v2 signer computes
  `bodyHash = _sha256Hex(bodyJson)` and signs
  `POST\n$timestamp\n$nonce\n$bodyHash` (endpoint-bound form at
  lines 13-14). Header comment lines 95-97: "The body hash binds
  the proof to the body: a captured proof cannot be replayed with a
  different body."
- Fix (R-308, D-083, D-084): body hash in the signed data; the
  pathless legacy form stays only for sync-ingest, whose call site
  signs without knowing the endpoint name (lines 16-19), and the
  server accepts it only on that path.

### P-03 — PIN store weak — CONFIRMED
- `lib/auth/pin_auth.dart:1,15,53`: PIN hash is PBKDF2-HMAC-SHA256,
  600,000 iterations (OWASP target), 16-byte random salt, 32-byte
  key; records written before R-314 carry 100,000 iterations and
  are re-hashed on the next successful verify. Lockout is
  monotonic (lines 28-29): the record keeps the latest time ever
  seen, so turning the phone clock back cannot shorten a lockout.
- `lib/auth/pin_store.dart:2,10,84`: SecurePinStore keeps the
  record in flutter_secure_storage, with a one-time migration from
  the legacy SharedPreferences copy; the two copies never coexist.
- Fix (R-313, R-314, D-086, D-087). NOT fixed: ledger encryption
  at rest (R-318) — a planned phase, recorded as Planned, not
  pretended done.
- Collision note: `lib/accounting/ledger_store.dart:406,863,1681`
  cites D-086/D-087 for old R-088 pending-reasons work. Those
  citations come from the old project's decision numbering (commit
  b0bfe44) and predate this repo's decision log, which had no
  D-086/D-087 until this round. They do not refer to the new
  D-086/D-087; see D-086/D-087 collision notes.

### P-04 — Release workflow unchecked — CONFIRMED
- `.github/workflows/release.yml` at `4653942b` had no analyze/test
  job and no `needs` on CI; secrets (`SUPABASE_URL`,
  `SUPABASE_ANON_KEY`, `ANDROID_KEYSTORE_BASE64`, keystore
  passwords) were inline in `run:` scripts; actions were pinned by
  tag (`actions/checkout@v4`, `subosito/flutter-action@v2`,
  `actions/upload-artifact@v4`, `actions/download-artifact@v4`,
  `softprops/action-gh-release@v2`); the unzip block was duplicated
  in `ci.yml` and `release.yml`.
- Fix (R-319, D-090): `verify` job (flutter analyze
  --no-fatal-infos + flutter test on the tagged commit, plus a
  `git merge-base --is-ancestor` check that the tag commit is on
  main), `needs: verify` on both build jobs, secrets read once into
  each job's `env:` block, all actions pinned by full commit SHA
  with the version as a trailing comment (checkout
  `11d5960a326750d5838078e36cf38b85af677262`, flutter-action
  `1a449444c387b1966244ae4d4f8c696479add0b2`, upload-artifact
  `ea165f8d65b6e75b540449e92b4886f43607fa02`, download-artifact
  `d3f86a106a0bac45b974a628896c90dbdf5c8093`, action-gh-release
  `3bb12739c298aeb8a4eeaf626c5b8d85266b0e65` — each verified live
  against the tag it replaces), and the shared composite action
  `.github/actions/ensure-unzip/action.yml` (Git-folder search +
  Chocolatey fallback, the proven v1.3.1/v1.4.0 approach; no .cmd
  shim). YAML parses; the workflows themselves run only on GitHub.

### P-05 — Wipe pagination / empty — CONFIRMED
- `supabase/functions/wipe-data/index.ts:54-60`: "Storage deletes
  run in batches of 100 (the Storage API limit) ... Listing
  paginates past 1000 objects per folder"; lines 65,74: "An empty
  table or an empty bucket counts as 0 deleted ... the second wipe
  finds empty tables and deletes nothing." Listing paginates with
  offset (lines 110-146, `limit: 1000`, `offset` stepping).
- Fix (R-309).

### P-06 — dotenv silently offline — CONFIRMED
- `lib/supabase/supabase_service.dart:234-239`: `_setting()`
  reads `String.fromEnvironment(key)` only; "There is no `.env`
  fallback anymore — flutter_dotenv is gone." Header lines 4-9:
  local dev uses `--dart-define-from-file=.env.json`, CI/release
  use `--dart-define` from GitHub Actions secrets. `pubspec.yaml`
  has no flutter_dotenv dependency. `.env.json.example` holds fake
  values.
- Fix (R-315): the code change plus README "How to run it" now
  documents the `.env.json` flow; `.env.example` now points at
  `.env.json` instead of telling the owner to copy it to `.env`.

### P-07 — Lockout source IP — CONFIRMED
- `supabase/functions/_shared/device_auth.ts:154-164`:
  `clientSourceKey` trusts `cf-connecting-ip`, then `x-real-ip`,
  then the last X-Forwarded-For entry. Lines 36-38: per-device
  backstop is 20 failures in a rolling 1-hour window (migration
  `20261211000004`). Lines 244-265: `pruneNonces` /
  `pruneProofFailures` delete claims older than a day.
- Fix (R-310).

### P-08 — Unpinned supabase-js / serve — CONFIRMED
- Every function imports
  `https://esm.sh/@supabase/supabase-js@2.120.0` (verified in all
  8 `index.ts` files) and serves with `Deno.serve` (photo-upload:112,
  photo-url:42, pin-register:99, public-share:83, share-links:85,
  sync-ingest:589, sync-pull:73, wipe-data:152).
- Fix (R-311).

### P-09 — PBKDF2 on UI isolate — CONFIRMED
- `lib/auth/pin_auth.dart:400-406`: `pbkdf2Sha256Async` runs the
  hash with `Isolate.run(...)`; call sites at lines 599 and 741
  await it. Header lines 20-22: "The hash runs on a worker
  isolate ([pbkdf2Sha256Async]), never on the UI isolate (P-09):
  600,000 iterations of pure-Dart HMAC would visibly freeze the
  lock screen."
- Fix (R-314, D-087).

### P-10 — Unbatched uploads — CONFIRMED
- `lib/supabase/supabase_service.dart:41-46`:
  "Entries per sync-ingest request (R-316) ... 25 keeps the signed
  body small on a slow network"; `syncIngestBatchSize = 25`
  (line 47); `test/upload_order_test.dart:124` has a "batched
  upload (R-316)" group.
- Fix (R-316, D-088).

### P-11 — Clock skew invisible — CONFIRMED
- `lib/supabase/clock_skew.dart:1`: "Device/server clock skew
  (P-11, R-317)"; `test/clock_skew_test.dart` covers it; the
  service surfaces the skew in diagnostics.
- Fix (R-317, D-089).

### P-12 — No Deno tests / CI job — CONFIRMED
- `supabase/functions/_shared/device_auth_test.ts`: 10 tests,
  green locally with Deno 2.9.9 (`deno test --allow-all`:
  "ok | 10 passed | 0 failed"). Before this round there was no CI
  job for the functions at all, and three pre-existing failures
  would have made any job red forever:
  1. `deno fmt --check` failed on 15 files (8 `.ts` + 7 READMEs;
     the "9/9 function files" report was imprecise —
     `public-share/index.ts` was already format-clean).
  2. `deno lint` had 2 errors: unused `isOptText` in
     `sync-ingest/index.ts:139` and an unused
     `deno-lint-ignore no-explicit-any` in `wipe-data/index.ts:328`.
  3. `deno check` failed at `sync-ingest/index.ts:696`: `onConflict`
     is not in supabase-js 2.120.0's `.insert()` options type
     (TS2353, type-only error).
- Fix (R-312, R-320, D-091): `deno fmt` with Deno 2.9.9
  normalized the 15 files (verified formatting-only: identical
  word sequence before/after; the only changes are line wrapping,
  trailing commas, brace expansion of single-statement `if`s and
  one import-member reorder); the unused helper and the unused
  ignore comment were deleted; the `.insert()` became an
  `.upsert()` with the same `{ onConflict: "sms_hash",
  ignoreDuplicates: true }` options (the file already uses
  `.upsert()` with onConflict at lines 838/853, and with
  `ignoreDuplicates` a conflicting row is skipped, never updated —
  exactly the previous insert-on-conflict-ignore behaviour).
  Re-verified locally with Deno 2.9.9: `deno fmt --check .` exit 0,
  `deno lint` exit 0 (10 files), `deno check` exit 0 (all 8
  functions + shared files), `deno test` 10/10. The CI
  `edge-functions` job pins Deno 2.9.9 so the formatter cannot
  drift again.

### P-13 — Stale docs — CONFIRMED
- README at `4653942b` said "v1.0.0 published" and "flutter test
  276/276 passed" while the repo was at 1.4.0+13 with 820 tests;
  it also said "Migrations only add things; they never drop a table
  or a column" while `20261211000001_drop_people.sql` drops the
  `people` table; it documented the old `.env` copy flow.
- `lib/auth/pin_auth.dart:42-45` still said "It does NOT yet
  authenticate the sync-ingest calls to Supabase — those still use
  the anon key (D-012). Server-side PIN authentication is a later
  step" — closed by D-033 on 2026-12-10 (DECISIONS.md line 197).
  The header was already fixed by the client agent; this paragraph
  was not. `lib/supabase/supabase_service.dart` still cited D-012
  in its header and security note (D-012 is Replaced by D-033).
- `supabase/migrations/20261210000005_device_auth.sql` still said
  "One row, id 'primary': the single-manager app registers exactly
  one sync key, derived from the owner's device PIN" — wrong on
  both counts since F-08 (random 32-byte key, one row per device).
- `pubspec.yaml` description still said "Paradise SMS engine —
  Locket logic"; `android/app/build.gradle.kts:124` still had the
  `TODO: Specify your own unique Application ID` line above the
  real `applicationId`; `environment.flutter` was `>=3.22.0`
  while CI and releases run only 3.50.2.
- Fix (R-321, D-092): README status (v1.4.0, current test count),
  the drop-migration exception, and the `.env.json` dev flow;
  pin_auth/supabase_service headers; the migration comment
  (comment-only, no SQL change); pubspec description and Flutter
  floor `>=3.50.2`; the build.gradle.kts TODO replaced with a
  never-change note (R-027). STATUS.md (108 KB), DECISIONS.md
  (150 KB) and REQUIREMENTS.md (173 KB) were NOT archived: R/D
  numbers are referenced across docs and moving them would break
  those references.

### P-14 — Keystore only in secrets — CONFIRMED (owner action)
- The release keystore exists only in the GitHub Actions secret
  `ANDROID_KEYSTORE_BASE64` (plus its passwords in secrets).
  During this round the client agent's initial sync cleanup
  permanently deleted the local untracked file
  `android/app/paradise-release.keystore` (content unknown, no
  other copy found in `~/workspace`). Releases are unaffected
  because CI restores the keystore from the secret, but if the
  owner has another copy elsewhere it is worth confirming.
- NOT fixed by the assistant (R-322, D-092): the owner keeps an
  offline encrypted backup of the keystore and its passwords (for
  example in a password manager or on an encrypted USB stick).
  Recorded as a Planned owner action, not pretended done.

### P-15 — Dependabot PRs unreviewed — PARTIAL
- `.github/dependabot.yml` exists (weekly, pub + GitHub Actions,
  max 5 open PRs) and `pubspec.lock` IS committed. 9 open
  Dependabot PRs were listed live and every diff read (2026-12-11):
  #1 download-artifact 4→8, #2 checkout 4→7, #3 action-gh-release
  2→3, #4 upload-artifact 4→7, #5 package_info_plus 8.3.1→9.0.1,
  #6 flutter_dotenv 5.2.1→6.0.2, #7 launch_at_startup 0.3.1→0.6.0,
  #8 flutter_lints 4.0.0→6.0.0, #9 latlong2 0.9.1→0.10.1.
- NONE was merged (R-323, D-093): #1–#4 are major action jumps
  superseded by the P-04 SHA pinning at the current majors
  (merging them would replace pinned SHAs with newer major tags);
  #5 and #7 are deferred major bumps (package_info_plus,
  launch_at_startup — the latter also adds new native-toolchain
  dependencies and its CI run failed the Flutter tests); #6 is
  obsolete and unmergeable (flutter_dotenv was removed by R-315,
  the PR is based on a pubspec that no longer contains it);
  #8 and #9 are blocked by branch protection — their CI runs (on a
  stale base, before the client agent's push) failed the
  format/analyze check and the Windows build, so they cannot merge
  until their branches are updated and CI is green. Both bumps were
  verified safe locally on current main (scratch copy, not
  committed): flutter_lints 6.0.0 gives analyze 0 errors / 0
  warnings (120 info — 6 new info-level
  unintended_html_in_doc_comment) and flutter test 821/821;
  latlong2 0.10.1 gives analyze 0 errors / 0 warnings (114 info,
  unchanged) and flutter test 821/821. The latlong2 test run was
  interrupted once by a VM runtime restart (empty log, /tmp wiped)
  and re-run cleanly from a scratch copy under ~/workspace.

### P-16 — Manifest cleartext — CONFIRMED
- `android/app/src/main/AndroidManifest.xml` already had
  `allowBackup="false"`, `INTERNET`, correct receiver exported
  flags and the `dataSync` foreground service; only the explicit
  cleartext denial was missing. `GeneratedPluginRegistrant` is the
  standard Flutter generated pattern and was left as-is.
- Fix (R-324, D-093): `android:usesCleartextTraffic="false"` on
  the `<application>` element, plus a regression test in
  `test/android_manifest_test.dart`.
