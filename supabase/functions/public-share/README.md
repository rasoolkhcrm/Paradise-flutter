# public-share Edge Function

The public customer page for one shared property file (old R-046, D-031). This
function has `verify_jwt: false` ON PURPOSE — it is the public read path, opened
in any browser without an account. The token in the URL is the only credential:
a random 32-character secret, and the property id alone opens nothing.

## What it does

- `GET ?token=<token>` returns JSON ONLY (the customer page is the static
  `docs/share/index.html` on GitHub Pages; new links carry the token in the URL
  fragment `#token=`, old `?token=` links still work). A missing, disabled or
  expired token, or a link whose property is gone, returns the same JSON 404, so
  a stranger cannot tell which part failed.
- Rate-limited per source (120/minute, `check_and_record_rate` kind
  `public_share`, migration 20261215000007 — apply it before deploying this
  function): over the limit is 429 with `Retry-After: 60`.
- Shows the property type, purpose, title, province, city, area, rooms, floor,
  prices, status badge and description, plus the photos the manager chose for
  this link. It NEVER shows the owner, the file code, the street address or the
  coordinates. The coordinates appear ONLY when the link's `allow_location` is
  true. A negative stored price is corrupt data and is never displayed.
- Photos are served as signed URLs (15 minutes, so a revoked link's issued URLs
  die quickly) created here with the service_role key; the bucket stays private.
- Money is shown in Toman, truncated toward zero, never rounded (D-004). The
  JSON carries no markup; the static page renders with textContent.

## Required secret

None to set. The function reads the service_role key **only** from the
environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase injects into
Edge Functions automatically. It is never hard-coded, never committed, and never
logged.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=public-share`,
multipart/form-data with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "public-share", verify_jwt: false}`),
verified ACTIVE version 1. The file part is named `file` and its filename is the
entrypoint path (see photo-upload/README.md). Redeploy after every change to
`index.ts`.
