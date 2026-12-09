# public-share Edge Function

The public customer page for one shared property file (old R-046,
D-031). This function has `verify_jwt: false` ON PURPOSE — it is
the public read path, opened in any browser without an account.
The token in the URL is the only credential: a random 32-character
secret, and the property id alone opens nothing.

## What it does

- `GET ?token=<token>`. A missing, disabled or expired token, or a
  link whose property is gone, returns the same plain 404 page, so
  a stranger cannot tell which part failed.
- Shows the property type, purpose, title, province, city, area,
  rooms, floor, prices and description, plus the photos the manager
  chose for this link. It NEVER shows the owner, the file code, the
  street address, the coordinates or the internal status. The
  coordinates (with an OpenStreetMap link) appear ONLY when the
  link's `allow_location` is true.
- Photos are served as signed URLs (one hour) created here with the
  service_role key; the bucket stays private.
- Money is shown in Toman, truncated toward zero, never rounded
  (D-004). All text from the database is HTML-escaped before it is
  rendered.

## Required secret

None to set. The function reads the service_role key **only** from
the environment variable `SUPABASE_SERVICE_ROLE_KEY`, which Supabase
injects into Edge Functions automatically. It is never hard-coded,
never committed, and never logged.

## Deploy

Deployed 2026-12-10 via the Supabase Management API deploy endpoint
(`POST /v1/projects/{ref}/functions/deploy?slug=public-share`,
multipart/form-data with the source file and a metadata part
`{entrypoint_path: "index.ts", name: "public-share", verify_jwt: false}`),
verified ACTIVE version 1. The file part is named `file` and its
filename is the entrypoint path (see photo-upload/README.md).
Redeploy after every change to `index.ts`.
