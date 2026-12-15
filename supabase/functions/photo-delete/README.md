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
