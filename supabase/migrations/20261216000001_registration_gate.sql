-- Code-word device registration gate (R-369, D-121).
--
-- Supersedes open first registration (D-106): pin-register now
-- requires the owner's one code word before it inserts a NEW
-- device_auth row. Existing devices are untouched: rotation and
-- sync proofs are unchanged, and the code word alone can never
-- rotate or take over an existing device row.
--
-- This migration creates ONLY the locked-down table that holds
-- the salted PBKDF2-HMAC-SHA256 hash of the code word. The hash
-- row itself is seeded server-side, out of band: neither the
-- code word nor its hash is ever committed to this public repo,
-- printed, or logged. Until the row is seeded, pin-register
-- fails closed (generic 401) for every new registration, while
-- already-registered devices keep working.
--
-- Owner reset/change path (server-side only): compute a fresh
-- salted PBKDF2-HMAC-SHA256 hash of the new code word offline
-- (600,000 iterations, 16-byte random salt, 32-byte key, base64
-- salt/hash), then update the single row below in the Supabase
-- SQL editor. Already-registered devices are unaffected.
--
-- The wipe deliberately does NOT delete this table: it is not
-- user data, and deleting it would lock the owner out of
-- re-registering after a wipe (wipe_all_tables deletes an
-- explicit table list that does not include registration_gate).

create table if not exists public.registration_gate (
  -- Single-row table: id is pinned to 1 so a second gate row
  -- can never be inserted by accident.
  id integer primary key check (id = 1),
  kdf text not null check (kdf = 'PBKDF2-HMAC-SHA256'),
  iterations integer not null check (iterations >= 100000),
  salt_b64 text not null,
  hash_b64 text not null,
  dklen integer not null check (dklen = 32),
  updated_at timestamptz not null default now()
);

alter table public.registration_gate enable row level security;
alter table public.registration_gate force row level security;
-- No policies at all: anon/authenticated can neither read nor
-- write the hash. Only the service_role Edge Function reads it.
revoke all on table public.registration_gate
  from public, anon, authenticated;
grant select, insert, update on table public.registration_gate
  to service_role;

-- -----------------------------------------------------------------
-- Audit 2026-12-16 hardening folded into this migration for
-- reproducibility (A-03/A-07/A-09). The live project was fixed
-- first; every statement below is idempotent, so applying this
-- migration over the already-fixed server is a no-op, and a
-- fresh project built from the repo reaches the same state.
-- -----------------------------------------------------------------

-- A-03: default privileges for objects the postgres role creates
-- in public must not hand anon/authenticated/public anything.
-- (The supabase_admin role's defaults cannot be changed from
-- here — permission denied; known residual, recorded in
-- STATUS.md. New tables still get explicit revokes like
-- registration_gate above.)
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated, public;
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated, public;
alter default privileges for role postgres in schema public
  revoke execute on functions from anon, authenticated, public;
alter default privileges for role postgres in schema public
  grant all on tables to service_role;
alter default privileges for role postgres in schema public
  grant all on sequences to service_role;
alter default privileges for role postgres in schema public
  grant execute on functions to service_role;

-- A-03 residual: the one sequence that still carried public
-- grants from before the default-privilege fix.
do $$
begin
  if to_regclass('public.rate_events_id_seq') is not null then
    execute 'revoke all on sequence public.rate_events_id_seq '
      || 'from anon, authenticated, public';
  end if;
end;
$$;

-- A-07: rate_events must not grow forever. A daily pg_cron job
-- deletes rows older than 7 days (every rate window is at most
-- a day, so nothing live is ever pruned). Guarded so a local
-- database without pg_cron still applies the migration.
do $$
begin
  begin
    create extension if not exists pg_cron;
  exception when others then
    raise notice 'pg_cron unavailable, skipping rate_events cleanup job';
    return;
  end;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    if exists (
      select 1 from cron.job
      where jobname = 'paradise-rate-events-cleanup'
    ) then
      perform cron.unschedule('paradise-rate-events-cleanup');
    end if;
    perform cron.schedule(
      'paradise-rate-events-cleanup',
      '17 3 * * *',
      $job$delete from public.rate_events
        where created_at < now() - interval '7 days'$job$
    );
  end if;
end;
$$;

-- The code-word attempt quotas are two new rate_events kinds;
-- the kind allowlist must learn them or every quota insert is
-- rejected (same lesson as migration 20261215000007).
alter table public.rate_events
  drop constraint if exists rate_events_kind_known;
alter table public.rate_events
  add constraint rate_events_kind_known
  check (kind in (
    'register', 'register_global', 'call', 'public_share',
    'code_word_attempt', 'code_word_attempt_global'
  ));

-- A-09: validate the six CHECK constraints that were added
-- NOT VALID. Each is guarded: a database where a constraint is
-- absent (or already validated) applies cleanly.
do $$
declare
  v record;
begin
  for v in
    select * from (values
      ('device_auth', 'device_auth_failed_attempts_nonneg'),
      ('device_auth', 'device_auth_sync_key_hex'),
      ('proof_failures', 'proof_failures_failures_nonneg'),
      ('rate_events', 'rate_events_kind_known'),
      ('share_links', 'share_links_expiry_within_year'),
      ('share_links', 'share_links_token_hash_hex')
    ) as t(table_name, constraint_name)
  loop
    if exists (
      select 1 from pg_constraint
      where conname = v.constraint_name
        and conrelid = ('public.' || v.table_name)::regclass
        and not convalidated
    ) then
      execute format(
        'alter table public.%I validate constraint %I',
        v.table_name, v.constraint_name
      );
    end if;
  end loop;
end;
$$;
