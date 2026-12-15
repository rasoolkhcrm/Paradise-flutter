-- Paradise-Flutter migration 20261215000006: security lifecycle,
-- auth hardening and reproducible schema (deep-audit batch 9:
-- F-37, F-38, F-39). NOT YET APPLIED when written; the
-- coordinator applies it on the owner's order. Idempotent:
-- applying it over the existing live configuration is safe
-- (every statement is guarded or an upsert of the intended
-- state), and it is additive/backward-compatible for the
-- v1.9.12 client.
--
-- DEPLOY ORDER: apply this migration FIRST, then deploy the
-- Edge Functions (device_auth shared code, pin-register,
-- share-links, public-share, devices (new), and every handler
-- for the Authorization check), then ship the client.
-- - Migration first, old functions live: new columns are
--   nullable/defaulted, share_links.token becomes nullable only
--   after token_hash is backfilled (old functions still read
--   and write token; a link created by the old function in the
--   window has token set and token_hash null, and the new
--   functions accept that legacy row and hash it on revoke).
--   record_proof_failure keeps its signature; its new
--   pair-keyed counting also serves the old functions (their
--   source-lock read simply finds no row under the bare source
--   key, while the per-device backstop still locks).
-- - Functions first (not recommended): the new code tolerates
--   missing columns/RPC by failing closed on auth reads it
--   cannot verify and logging; registration quota degrades to
--   unlimited until the RPC exists. Nothing silently weakens
--   proof verification either way.
--
-- Residuals documented, not hidden:
-- - device_auth.sync_key stays usable plaintext server-side:
--   HMAC verification needs the key itself, so it cannot be
--   hashed at rest without changing the protocol to an
--   asymmetric one. A database compromise is still total for
--   device auth; revocation + rotation bound the window.
-- - public.sync_outbox is NOT dropped: wipe_all_tables and
--   wipe_delete_residuals still reference it, so it is not
--   proven dead and may hold rows. It is locked down below
--   (grants revoked, FORCE RLS) and left for a later,
--   separately-verified removal.
-- - Source-IP trust: the Edge code now trusts only
--   cf-connecting-ip (set by the gateway edge, stripped from
--   client requests there). Live gateway behaviour is
--   unverified from the repo; if the header is absent the
--   source is the shared key 'unknown' and the pair/device
--   counters still apply. x-forwarded-for / x-real-ip are
--   honoured only with PARADISE_TRUST_PROXY_HEADERS=1.

-- -----------------------------------------------------------------
-- 1. Drift detection: create-table-if-not-exists guards in the
--    old migrations silently no-op against a drifted schema.
--    Assert the columns this batch (and the functions) rely on
--    actually exist, and fail loudly instead of drifting on.
-- -----------------------------------------------------------------
do $$
declare
  v_missing text;
begin
  select string_agg(t || '.' || c, ', ')
    into v_missing
    from (values
      ('bank_accounts', 'id'), ('bank_accounts', 'server_updated_at'),
      ('transactions', 'id'), ('transactions', 'bank_account_id'),
      ('transactions', 'server_updated_at'),
      ('properties', 'id'), ('properties', 'server_updated_at'),
      ('deals', 'id'), ('deals', 'server_updated_at'),
      ('obligations', 'id'), ('obligations', 'server_updated_at'),
      ('personal_assets', 'id'), ('personal_assets', 'server_updated_at'),
      ('journal_entries', 'id'), ('journal_entries', 'server_updated_at'),
      ('phase5_trash', 'id'), ('phase5_trash', 'server_updated_at'),
      ('reminders', 'id'), ('reminders', 'server_updated_at'),
      ('share_links', 'id'), ('share_links', 'token'),
      ('share_links', 'property_id'),
      ('device_auth', 'id'), ('device_auth', 'sync_key'),
      ('device_auth', 'locked_until'),
      ('device_auth', 'failed_attempts'),
      ('device_auth', 'failed_window_start'),
      ('device_nonces', 'device_id'), ('device_nonces', 'nonce'),
      ('proof_failures', 'source_key'), ('proof_failures', 'failures'),
      ('wipe_operations', 'id'), ('wipe_operations', 'state')
    ) as expected(t, c)
   where not exists (
     select 1 from information_schema.columns
      where table_schema = 'public'
        and table_name = expected.t
        and column_name = expected.c
   );
  if v_missing is not null then
    raise exception 'schema drift: missing columns %', v_missing;
  end if;
end $$;

-- -----------------------------------------------------------------
-- 2. Device lifecycle (F-37): revocation, key expiry/rotation
--    bookkeeping, human label for the in-app device list.
-- -----------------------------------------------------------------
alter table public.device_auth
  add column if not exists revoked_at timestamptz,
  add column if not exists key_created_at timestamptz,
  add column if not exists key_expires_at timestamptz,
  add column if not exists last_seen_at timestamptz,
  add column if not exists label text not null default '',
  add column if not exists platform text not null default '';

-- Existing keys: creation time is the row creation; expiry is
-- at least 180 days out so no live device is surprised, and
-- the client auto-rotates at 180 days of key age when online.
-- An expired key is refused for normal calls but may still
-- prove a rotation in pin-register, so a device that was
-- offline past expiry renews itself instead of locking out.
update public.device_auth
   set key_created_at = coalesce(key_created_at, created_at),
       key_expires_at = coalesce(
         key_expires_at,
         greatest(created_at + interval '365 days',
                  now() + interval '180 days'))
 where key_created_at is null or key_expires_at is null;

-- -----------------------------------------------------------------
-- 3. Share tokens hashed at rest (F-37): token_hash is the
--    SHA-256 hex of the presented token; the plaintext token
--    column is nulled after backfill and kept only so old
--    functions in the deploy window do not break. New code
--    never writes it.
-- -----------------------------------------------------------------
alter table public.share_links
  add column if not exists token_hash text;

update public.share_links
   set token_hash = encode(sha256(convert_to(token, 'UTF8')), 'hex')
 where token_hash is null and token is not null;

update public.share_links set token = null where token_hash is not null;

alter table public.share_links alter column token drop not null;

create unique index if not exists share_links_token_hash_uidx
  on public.share_links (token_hash) where token_hash is not null;

-- -----------------------------------------------------------------
-- 4. Rate events (F-37/F-38): successful-registration and
--    successful-call quotas, counted atomically. One row per
--    admitted event; the RPC prunes its own window.
-- -----------------------------------------------------------------
create table if not exists public.rate_events (
  id bigint generated always as identity primary key,
  kind text not null,
  rate_key text not null,
  created_at timestamptz not null default now()
);
create index if not exists rate_events_kind_key_time_idx
  on public.rate_events (kind, rate_key, created_at desc);
alter table public.rate_events enable row level security;

create or replace function public.check_and_record_rate(
  p_kind text,
  p_key text,
  p_limit integer,
  p_window_seconds integer
) returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_count integer;
begin
  -- Bounded pruning of this bucket only.
  delete from public.rate_events
   where kind = p_kind and rate_key = left(p_key, 128)
     and created_at < now() - make_interval(secs => p_window_seconds);
  select count(*) into v_count
    from public.rate_events
   where kind = p_kind and rate_key = left(p_key, 128)
     and created_at >= now() - make_interval(secs => p_window_seconds);
  if v_count >= p_limit then
    return false;
  end if;
  insert into public.rate_events (kind, rate_key)
  values (p_kind, left(p_key, 128));
  return true;
end;
$$;
revoke all on function public.check_and_record_rate(text, text, integer, integer)
  from public, anon, authenticated;
grant execute on function public.check_and_record_rate(text, text, integer, integer)
  to service_role;

-- -----------------------------------------------------------------
-- 5. Lockout counting (F-38): pair-keyed source+device lock,
--    higher source-only and device-only backstops, so knowing
--    a device id is no longer a cheap remote DoS lever and a
--    shared carrier-NAT address does not lock every device
--    behind it. Success resets only the pair counter (see
--    reset_proof_failures below), never the shared counters.
--    proof_failures rows: 'pair|<source>|<device>' locks at 5
--    failures/hour for 5 minutes; 'src|<source>' locks at 50
--    failures/hour for 5 minutes; the device row locks at 100
--    failures/hour for 15 minutes.
-- -----------------------------------------------------------------
create or replace function public.record_proof_failure(
  p_source text,
  p_device_id text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_source text := left(coalesce(p_source, 'unknown'), 64);
  v_pair text;
  v_failures integer;
  v_pair_locked boolean := false;
  v_src_locked boolean := false;
  v_dev_failures integer := 0;
  v_dev_window timestamptz;
  v_dev_locked boolean := false;
begin
  -- Source-only counter (high threshold: NAT fairness).
  insert into public.proof_failures (source_key, failures, updated_at)
  values ('src|' || v_source, 1, now())
  on conflict (source_key) do update
    set failures = case
          when public.proof_failures.updated_at < now() - interval '1 hour'
            then 1
          else public.proof_failures.failures + 1 end,
        updated_at = now()
  returning failures into v_failures;
  if v_failures >= 50 then
    update public.proof_failures
       set locked_until = now() + interval '5 minutes'
     where source_key = 'src|' || v_source;
    v_src_locked := true;
  end if;

  if p_device_id is not null then
    v_pair := 'pair|' || v_source || '|' || left(p_device_id, 64);
    insert into public.proof_failures (source_key, failures, updated_at)
    values (v_pair, 1, now())
    on conflict (source_key) do update
      set failures = case
            when public.proof_failures.updated_at < now() - interval '1 hour'
              then 1
            else public.proof_failures.failures + 1 end,
          updated_at = now()
    returning failures into v_failures;
    if v_failures >= 5 then
      update public.proof_failures
         set locked_until = now() + interval '5 minutes'
       where source_key = v_pair;
      v_pair_locked := true;
    end if;

    select failed_attempts, failed_window_start
      into v_dev_failures, v_dev_window
      from public.device_auth
     where id = p_device_id
       for update;
    if found then
      if v_dev_window is null
         or v_dev_window < now() - interval '1 hour' then
        update public.device_auth
           set failed_attempts = 1,
               failed_window_start = now(),
               updated_at = now()
         where id = p_device_id;
        v_dev_failures := 1;
      else
        update public.device_auth
           set failed_attempts = failed_attempts + 1,
               updated_at = now()
         where id = p_device_id
        returning failed_attempts into v_dev_failures;
      end if;
      if v_dev_failures >= 100 then
        update public.device_auth
           set locked_until = now() + interval '15 minutes'
         where id = p_device_id;
        v_dev_locked := true;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'pair_locked', v_pair_locked,
    'source_locked', v_src_locked,
    'device_failures', v_dev_failures,
    'device_locked', v_dev_locked
  );
end;
$$;
revoke all on function public.record_proof_failure(text, text)
  from public, anon, authenticated;
grant execute on function public.record_proof_failure(text, text)
  to service_role;

-- Success clears ONLY the pair counter for that source+device:
-- one good proof must not wipe the shared source/device
-- evidence other attackers are accumulating.
create or replace function public.reset_proof_failures(
  p_source text,
  p_device_id text
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.proof_failures
   where source_key = 'pair|' || left(coalesce(p_source, 'unknown'), 64)
                      || '|' || left(coalesce(p_device_id, ''), 64);
end;
$$;
revoke all on function public.reset_proof_failures(text, text)
  from public, anon, authenticated;
grant execute on function public.reset_proof_failures(text, text)
  to service_role;

-- -----------------------------------------------------------------
-- 6. Storage bucket reproducible (F-39): private, 5 MiB limit
--    and the image mime allowlist photo-upload enforces. No
--    storage.objects policies are created: anon/authenticated
--    get nothing, service_role (Edge Functions) bypasses, and
--    display goes through short-lived signed URLs.
-- -----------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit,
                             allowed_mime_types)
values ('property-photos', 'property-photos', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = false,
      file_size_limit = 5242880,
      allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];

-- -----------------------------------------------------------------
-- 7. Grants + FORCE RLS (F-39): safety must not rest on unknown
--    default grants (TRUNCATE is not governed by RLS). The
--    anon/authenticated roles get nothing on any app table;
--    service_role keeps its bypass. FORCE makes even the table
--    owner subject to RLS (no permissive policies exist).
-- -----------------------------------------------------------------
do $$
declare
  v_table text;
begin
  foreach v_table in array array[
    'bank_accounts', 'transactions', 'sync_outbox', 'properties',
    'deals', 'obligations', 'personal_assets', 'journal_entries',
    'phase5_trash', 'reminders', 'share_links', 'device_auth',
    'device_nonces', 'proof_failures', 'wipe_operations',
    'rate_events'
  ] loop
    if to_regclass('public.' || v_table) is not null then
      execute format(
        'revoke all on table public.%I from public, anon, authenticated',
        v_table);
      execute format(
        'alter table public.%I enable row level security', v_table);
      execute format(
        'alter table public.%I force row level security', v_table);
    end if;
  end loop;
end $$;

-- -----------------------------------------------------------------
-- 8. Constraints (NOT VALID: enforced on new writes at once,
--    existing rows are not re-scanned so the migration cannot
--    fail on historical data; validate later in a quiet window
--    with ALTER TABLE ... VALIDATE CONSTRAINT) and the missing
--    pull-order / FK indexes.
-- -----------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'device_auth_sync_key_hex') then
    alter table public.device_auth
      add constraint device_auth_sync_key_hex
      check (sync_key ~ '^[0-9a-f]{64}$') not valid;
  end if;
  if not exists (select 1 from pg_constraint
                  where conname = 'device_auth_failed_attempts_nonneg') then
    alter table public.device_auth
      add constraint device_auth_failed_attempts_nonneg
      check (failed_attempts >= 0) not valid;
  end if;
  if not exists (select 1 from pg_constraint
                  where conname = 'share_links_token_hash_hex') then
    alter table public.share_links
      add constraint share_links_token_hash_hex
      check (token_hash is null or token_hash ~ '^[0-9a-f]{64}$')
      not valid;
  end if;
  if not exists (select 1 from pg_constraint
                  where conname = 'proof_failures_failures_nonneg') then
    alter table public.proof_failures
      add constraint proof_failures_failures_nonneg
      check (failures >= 0) not valid;
  end if;
  if not exists (select 1 from pg_constraint
                  where conname = 'rate_events_kind_known') then
    alter table public.rate_events
      add constraint rate_events_kind_known
      check (kind in ('register', 'register_global', 'call'))
      not valid;
  end if;
end $$;

-- Pull order is (server_updated_at, id) per table.
create index if not exists bank_accounts_pull_idx
  on public.bank_accounts (server_updated_at, id);
create index if not exists transactions_pull_idx
  on public.transactions (server_updated_at, id);
create index if not exists properties_pull_idx
  on public.properties (server_updated_at, id);
create index if not exists deals_pull_idx
  on public.deals (server_updated_at, id);
create index if not exists obligations_pull_idx
  on public.obligations (server_updated_at, id);
create index if not exists personal_assets_pull_idx
  on public.personal_assets (server_updated_at, id);
create index if not exists journal_entries_pull_idx
  on public.journal_entries (server_updated_at, id);
create index if not exists phase5_trash_pull_idx
  on public.phase5_trash (server_updated_at, id);
create index if not exists reminders_pull_idx
  on public.reminders (server_updated_at, id);
-- FK columns without an index.
create index if not exists obligations_deal_id_idx
  on public.obligations (deal_id);
create index if not exists journal_entries_deal_id_idx
  on public.journal_entries (deal_id);
create index if not exists deals_property_id_pull_idx
  on public.deals (property_id);
create index if not exists device_auth_revoked_idx
  on public.device_auth (revoked_at) where revoked_at is not null;
