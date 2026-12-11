-- Device authentication for Edge Functions (D-033, replaces D-012).
--
-- One row per registered device: the single-manager app has one
-- owner, who may register several of their own devices (D-018).
-- Each row holds a random 32-byte sync key (F-08 — the key is NOT
-- derived from the owner's PIN anymore; the PIN only unlocks the
-- app on the device). Edge Functions verify an HMAC proof on every
-- call; the anon key alone is no longer enough.
--
-- Row Level Security is on with deliberately NO policies: the anon
-- key can neither read nor write this table. Only the service_role
-- key (inside Edge Functions) touches it.
create table if not exists public.device_auth (
  id text primary key,
  sync_key text not null,
  failed_attempts integer not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.device_auth enable row level security;
