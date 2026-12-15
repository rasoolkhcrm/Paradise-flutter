-- Paradise-Flutter migration 20261215000005: wipe epoch, phase
-- resume and bookkeeping pruning (audit F-24, client F-14).
--
-- Deploy order: apply this migration BEFORE deploying the new
-- wipe-data / sync-ingest / photo-upload / pin-register Edge
-- Functions. The v1.9.12 client wipe flow is unchanged on the
-- wire: same request, same response fields; a partial response
-- now carries a ROTATED resume token, which the old client
-- already reads and uses for its resume call.
--
-- What changes:
-- 1. wipe_operations records the wipe PHASE separately from its
--    state, so a resume after a post-database failure continues
--    at storage/verify and never re-runs the database wipe over
--    data created or re-registered since. It also records the
--    resume-token expiry and the resume failure window used for
--    rate limiting.
-- 2. A guard trigger rejects inserts/updates to every user-data
--    table (and device_auth / share_links) while a wipe is in
--    progress, so a concurrent ingest/photo/registration write
--    cannot land after wipe_all_tables and survive a completed
--    wipe. The Edge Functions also check the guard up front and
--    answer 409; the trigger is the transactional second layer
--    for a write that authenticated before the wipe started.
--    A guard whose operation has not been touched for 30
--    minutes is stale (crashed function) and stops blocking;
--    the final residual verify still catches its writes.
-- 3. wipe_delete_residuals(cutoff) is the table half of the
--    final verify: it deletes rows stamped at or before the
--    cutoff (writes that landed during the wipe window) and
--    preserves rows stamped after it (legitimate data created
--    after a failed wipe released the guard).
-- 4. wipe_all_tables now also deletes device_nonces and
--    proof_failures, and wipe_prune_bookkeeping() expires old
--    nonces, proof-failure rows and finished wipe operations,
--    so device ids, source IPs, deleted counts and raw error
--    detail are not retained indefinitely.

-- -----------------------------------------------------------------
-- 1. wipe_operations: phase, expiry, resume rate limit
-- -----------------------------------------------------------------
alter table public.wipe_operations
  add column if not exists phase text,
  add column if not exists db_done_at timestamptz,
  add column if not exists last_failed_at timestamptz,
  add column if not exists resume_expires_at timestamptz,
  add column if not exists resume_failures integer not null default 0,
  add column if not exists resume_window_start timestamptz,
  add column if not exists resume_locked_until timestamptz;

-- Backfill legacy rows: a database_done/completed operation, or a
-- failed one that already recorded deleted counts, finished the
-- database phase; anything else still owes it. Legacy resume
-- tokens expire 7 days after creation, like new ones.
update public.wipe_operations
set phase = case
      when state in ('database_done', 'completed') then 'storage'
      when state = 'failed'
        and deleted is not null
        and deleted <> '{}'::jsonb then 'storage'
      else 'database'
    end
where phase is null;

update public.wipe_operations
set resume_expires_at = created_at + interval '7 days'
where resume_expires_at is null;

-- -----------------------------------------------------------------
-- 2. Wipe guard trigger
-- -----------------------------------------------------------------
create or replace function public.wipe_guard_check()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if exists (
    select 1
    from public.wipe_operations
    where state in ('pending', 'database_done')
      and updated_at > now() - interval '30 minutes'
  ) then
    raise exception 'wipe_in_progress'
      using errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke all on function public.wipe_guard_check()
  from anon, authenticated, public;

do $$
declare
  t text;
begin
  foreach t in array array[
    'bank_accounts', 'transactions', 'sync_outbox', 'properties',
    'deals', 'obligations', 'personal_assets', 'journal_entries',
    'phase5_trash', 'share_links', 'reminders', 'device_auth'
  ]
  loop
    execute format(
      'drop trigger if exists wipe_guard on public.%I', t);
    execute format(
      'create trigger wipe_guard before insert or update on public.%I '
      'for each row execute function public.wipe_guard_check()', t);
  end loop;
end;
$$;

-- -----------------------------------------------------------------
-- 3. wipe_all_tables: also device_nonces + proof_failures
-- -----------------------------------------------------------------
create or replace function public.wipe_all_tables()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
begin
  -- Each DELETE carries `where true` so the database's
  -- no-WHERE DELETE guard (D-108) accepts it: the wipe is the one
  -- place in the system that means "every row". Deletes are not
  -- blocked by the wipe guard trigger (insert/update only).
  delete from public.transactions where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('transactions', v_n);

  delete from public.sync_outbox where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('sync_outbox', v_n);

  delete from public.journal_entries where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('journal_entries', v_n);

  delete from public.obligations where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('obligations', v_n);

  delete from public.deals where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('deals', v_n);

  delete from public.share_links where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('share_links', v_n);

  delete from public.properties where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('properties', v_n);

  delete from public.personal_assets where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('personal_assets', v_n);

  delete from public.phase5_trash where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('phase5_trash', v_n);

  delete from public.bank_accounts where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('bank_accounts', v_n);

  delete from public.reminders where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('reminders', v_n);

  -- Bookkeeping (F-24): device ids in nonces and source IPs in
  -- proof failures are user data too; a completed wipe must not
  -- leave them behind. The resume path needs neither.
  delete from public.device_nonces where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_nonces', v_n);

  delete from public.proof_failures where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('proof_failures', v_n);

  delete from public.device_auth where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_auth', v_n);

  return v_counts;
end;
$$;

revoke all on function public.wipe_all_tables()
  from anon, authenticated, public;
grant execute on function public.wipe_all_tables() to service_role;

-- -----------------------------------------------------------------
-- 4. Final-verify residual delete
-- -----------------------------------------------------------------
-- Deletes rows whose server stamp is at or before p_cutoff and
-- returns the per-table counts. The stamp is the server-side
-- write time (server_updated_at where the table has one), never
-- a client clock. Rows stamped after the cutoff are legitimate
-- post-failure data and are preserved.
create or replace function public.wipe_delete_residuals(
  p_cutoff timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
begin
  delete from public.transactions
    where coalesce(server_updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('transactions', v_n);

  delete from public.sync_outbox
    where coalesce(updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('sync_outbox', v_n);

  delete from public.journal_entries
    where coalesce(server_updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('journal_entries', v_n);

  delete from public.obligations
    where coalesce(server_updated_at, updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('obligations', v_n);

  delete from public.deals
    where coalesce(server_updated_at, updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('deals', v_n);

  delete from public.share_links
    where coalesce(updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('share_links', v_n);

  delete from public.properties
    where coalesce(server_updated_at, updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('properties', v_n);

  delete from public.personal_assets
    where coalesce(server_updated_at, updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('personal_assets', v_n);

  delete from public.phase5_trash
    where coalesce(server_updated_at, deleted_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('phase5_trash', v_n);

  delete from public.bank_accounts
    where coalesce(server_updated_at, updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('bank_accounts', v_n);

  delete from public.reminders
    where coalesce(server_updated_at, updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('reminders', v_n);

  delete from public.device_auth
    where coalesce(updated_at, created_at) <= p_cutoff;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_auth', v_n);

  return v_counts;
end;
$$;

revoke all on function public.wipe_delete_residuals(timestamptz)
  from anon, authenticated, public;
grant execute on function public.wipe_delete_residuals(timestamptz)
  to service_role;

-- -----------------------------------------------------------------
-- 5. Bookkeeping pruning
-- -----------------------------------------------------------------
-- Expires replay nonces (the proof window is 300 seconds; one
-- hour is generous), stale proof-failure rows (source IPs), and
-- finished/expired wipe operations (device id, deleted counts,
-- raw error detail, resume-token hash). Called best-effort by
-- wipe-data on every request; safe to call any time.
create or replace function public.wipe_prune_bookkeeping()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
begin
  delete from public.device_nonces
    where used_at < now() - interval '1 hour';
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_nonces', v_n);

  delete from public.proof_failures
    where updated_at < now() - interval '1 hour'
      and (locked_until is null or locked_until < now());
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('proof_failures', v_n);

  delete from public.wipe_operations
    where state in ('completed', 'failed')
      and coalesce(resume_expires_at, created_at + interval '7 days')
        < now();
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('wipe_operations', v_n);

  return v_counts;
end;
$$;

revoke all on function public.wipe_prune_bookkeeping()
  from anon, authenticated, public;
grant execute on function public.wipe_prune_bookkeeping()
  to service_role;
