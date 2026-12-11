-- Phase 2 server security (F-01, F-04, F-05, F-06, F-08, F-13).
--
-- Applies on the Paradise-Flutter project ONLY
-- (rswkfachflzbpzzhhesg). Never run this on the old Paradise
-- project. All tables are empty at apply time (device_auth 0
-- rows), so this is a clean break: every device re-registers
-- fresh with a bootstrap code and a random per-device key.
--
-- New tables:
--   device_nonces     one-time nonces for the v2 proof protocol
--                     (F-01): a (device_id, nonce) pair is
--                     accepted exactly once, bound to the
--                     endpoint that first claimed it.
--   bootstrap_codes   single-use first-registration codes (F-04):
--                     only the SHA-256 hash is stored; the owner
--                     creates a code with one INSERT in the
--                     Dashboard SQL editor and enters the same
--                     code once in the app.
--   wipe_operations   resumable wipe state (F-05): one row per
--                     wipe, with the deleted counts, the storage
--                     progress and a resume-token hash.
--   proof_failures    per-source failure counters for the
--                     lockout (F-04): 5 failures from one source
--                     lock that source for 5 minutes.
-- Plus a rolling-window column on device_auth for the per-device
-- lockout backstop (20 failures in 1 hour lock the device for
-- 15 minutes), and four RPCs. Every RPC is revoked from PUBLIC
-- and granted to service_role only: the Edge Functions call them
-- with the service_role key, and no other caller may. (A
-- follow-up migration, 20261211000003, also revokes the explicit
-- anon/authenticated grants and makes the functions
-- SECURITY DEFINER.)
--
-- Lockout behaviour, recorded honestly: the per-source counter
-- has NO time window — it resets only when a proof from that
-- source succeeds (reset_proof_failures). Once a source reaches
-- 5 failures, every further failure re-locks it for 5 minutes
-- until a successful proof clears it. The per-device backstop
-- DOES have a rolling 1-hour window (failed_window_start).

-- -----------------------------------------------------------------
-- device_nonces (F-01)
-- -----------------------------------------------------------------
create table if not exists public.device_nonces (
  device_id text not null,
  nonce text not null,
  endpoint text not null,
  used_at timestamptz not null default now(),
  primary key (device_id, nonce)
);
create index if not exists device_nonces_used_at_idx
  on public.device_nonces (used_at);
alter table public.device_nonces enable row level security;

-- -----------------------------------------------------------------
-- bootstrap_codes (F-04)
-- -----------------------------------------------------------------
create table if not exists public.bootstrap_codes (
  id uuid primary key default gen_random_uuid(),
  code_hash text not null unique,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '7 days'),
  used_at timestamptz,
  used_for text
);
alter table public.bootstrap_codes enable row level security;

-- -----------------------------------------------------------------
-- wipe_operations (F-05)
-- -----------------------------------------------------------------
create table if not exists public.wipe_operations (
  id uuid primary key default gen_random_uuid(),
  device_id text not null default 'primary',
  state text not null default 'pending',
  deleted jsonb not null default '{}'::jsonb,
  storage_total integer not null default 0,
  storage_deleted integer not null default 0,
  storage_remaining jsonb not null default '[]'::jsonb,
  storage_done boolean not null default false,
  resume_token_hash text,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.wipe_operations enable row level security;

-- -----------------------------------------------------------------
-- proof_failures (F-04)
-- -----------------------------------------------------------------
create table if not exists public.proof_failures (
  source_key text primary key,
  failures integer not null default 0,
  locked_until timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.proof_failures enable row level security;

-- -----------------------------------------------------------------
-- device_auth: rolling-window start for the per-device backstop
-- -----------------------------------------------------------------
alter table public.device_auth
  add column if not exists failed_window_start timestamptz;

-- -----------------------------------------------------------------
-- record_proof_failure (F-04): atomic per-source + per-device
-- failure counting. The source (first x-forwarded-for entry)
-- locks for 5 minutes after 5 failures; a device locks for 15
-- minutes after 20 failures in a rolling 1-hour window. The
-- device row is locked FOR UPDATE while counting, so concurrent
-- failures cannot lose a count. Returns the new counters and
-- lock states as JSON. Never throws on a missing device row.
-- -----------------------------------------------------------------
create or replace function public.record_proof_failure(
  p_source text,
  p_device_id text
) returns jsonb
language plpgsql
as $$
declare
  v_src_failures integer;
  v_src_locked boolean := false;
  v_dev_failures integer := 0;
  v_dev_window timestamptz;
  v_dev_locked boolean := false;
begin
  insert into public.proof_failures (source_key, failures, updated_at)
  values (p_source, 1, now())
  on conflict (source_key) do update
    set failures = public.proof_failures.failures + 1,
        updated_at = now()
  returning failures into v_src_failures;

  if v_src_failures >= 5 then
    update public.proof_failures
      set locked_until = now() + interval '5 minutes'
      where source_key = p_source;
    v_src_locked := true;
  end if;

  if p_device_id is not null then
    select failed_attempts, failed_window_start
      into v_dev_failures, v_dev_window
      from public.device_auth
      where id = p_device_id
      for update;
    if found then
      if v_dev_window is null
        or v_dev_window < now() - interval '1 hour'
      then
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
      if v_dev_failures >= 20 then
        update public.device_auth
          set locked_until = now() + interval '15 minutes'
          where id = p_device_id;
        v_dev_locked := true;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'source_failures', v_src_failures,
    'source_locked', v_src_locked,
    'device_failures', v_dev_failures,
    'device_locked', v_dev_locked
  );
end;
$$;

-- -----------------------------------------------------------------
-- reset_proof_failures (F-04): clears the source counter and the
-- device counter after a successful proof. Called by the Edge
-- Functions, never by the app.
-- -----------------------------------------------------------------
create or replace function public.reset_proof_failures(
  p_source text,
  p_device_id text
) returns void
language sql
as $$
  delete from public.proof_failures where source_key = p_source;
  update public.device_auth
    set failed_attempts = 0,
        locked_until = null,
        failed_window_start = null,
        updated_at = now()
    where id = p_device_id;
$$;

-- -----------------------------------------------------------------
-- wipe_all_tables (F-05): deletes every user-data row from every
-- table in ONE transaction, children first, device_auth last.
-- The bookkeeping tables (device_nonces, bootstrap_codes,
-- wipe_operations, proof_failures) are deliberately NOT deleted:
-- the wipe operation itself is tracked in wipe_operations, and
-- bootstrap codes are owner-issued (a used code is already
-- consumed; an unused one stays valid for the next device).
-- Returns the per-table deleted counts as JSON.
-- -----------------------------------------------------------------
create or replace function public.wipe_all_tables()
returns jsonb
language plpgsql
as $$
declare
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
begin
  delete from public.transactions;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('transactions', v_n);

  delete from public.sync_outbox;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('sync_outbox', v_n);

  delete from public.journal_entries;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('journal_entries', v_n);

  delete from public.obligations;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('obligations', v_n);

  delete from public.deals;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('deals', v_n);

  delete from public.share_links;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('share_links', v_n);

  delete from public.properties;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('properties', v_n);

  delete from public.personal_assets;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('personal_assets', v_n);

  delete from public.phase5_trash;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('phase5_trash', v_n);

  delete from public.bank_accounts;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('bank_accounts', v_n);

  delete from public.device_auth;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_auth', v_n);

  return v_counts;
end;
$$;

-- -----------------------------------------------------------------
-- sync_pull_page (F-06): one keyset page of one table. The cursor
-- is (order value, id); the next page starts strictly after the
-- last row of this page, so rows are never skipped or repeated
-- even when many rows share the same timestamp. Returns
-- { rows, has_more, next_cursor } where next_cursor is
-- { value, id } or null on the last page. A limit+1 probe row
-- decides has_more without a separate count query. NULL order
-- values (a transaction with no occurred_at) sort first via
-- '-infinity' and are never dropped. bank_accounts orders by id
-- alone and carries an id-only cursor.
-- -----------------------------------------------------------------
create or replace function public.sync_pull_page(
  p_table text,
  p_cursor_value timestamptz default null,
  p_cursor_id uuid default null,
  p_limit integer default 1000
) returns jsonb
language plpgsql
as $$
declare
  v_order_col text;
  v_sql text;
  v_rows jsonb;
  v_count integer;
  v_has_more boolean := false;
  v_next jsonb := null;
  v_last_value text;
  v_last_id text;
begin
  if p_limit is null or p_limit < 1 or p_limit > 2000 then
    raise exception 'p_limit must be between 1 and 2000';
  end if;

  if p_table not in (
    'bank_accounts', 'transactions', 'properties', 'deals',
    'obligations', 'personal_assets', 'journal_entries',
    'phase5_trash'
  ) then
    raise exception 'unknown table %', p_table;
  end if;

  v_order_col := case p_table
    when 'transactions' then 'occurred_at'
    when 'properties' then 'updated_at'
    when 'deals' then 'updated_at'
    when 'obligations' then 'updated_at'
    when 'personal_assets' then 'updated_at'
    when 'journal_entries' then 'date'
    when 'phase5_trash' then 'deleted_at'
    else null
  end;

  if p_table = 'bank_accounts' then
    if p_cursor_value is not null then
      raise exception 'bank_accounts pages carry an id cursor only';
    end if;
    execute
      'select coalesce(jsonb_agg(t), ''[]''::jsonb) '
      'from (select * from public.bank_accounts '
      'where ($1 is null or id > $1) '
      'order by id asc limit $2) t'
      into v_rows
      using p_cursor_id, p_limit + 1;
  else
    if (p_cursor_value is null) <> (p_cursor_id is null) then
      raise exception 'cursor value and cursor id must be given together';
    end if;
    -- coalesce(..., '-infinity') keeps NULL order values (a
    -- transaction with no occurred_at) inside the keyset instead
    -- of dropping the row from every page.
    v_sql := format(
      'select coalesce(jsonb_agg(t), ''[]''::jsonb) '
      'from (select * from public.%I '
      'where ($1 is null or '
      '(coalesce(%I, ''-infinity''::timestamptz), id) > ($1, $2)) '
      'order by coalesce(%I, ''-infinity''::timestamptz) asc, id asc '
      'limit $3) t',
      p_table, v_order_col, v_order_col
    );
    execute v_sql into v_rows
      using p_cursor_value, p_cursor_id, p_limit + 1;
  end if;

  v_count := jsonb_array_length(v_rows);
  if v_count > p_limit then
    -- Drop the probe row; the page is full and more follows.
    v_rows := v_rows - (v_count - 1);
    v_count := p_limit;
    v_has_more := true;
  end if;

  if v_has_more then
    if p_table = 'bank_accounts' then
      v_last_id := v_rows -> (v_count - 1) ->> 'id';
      v_next := jsonb_build_object('value', null, 'id', v_last_id);
    else
      v_last_value := v_rows -> (v_count - 1) ->> v_order_col;
      v_last_id := v_rows -> (v_count - 1) ->> 'id';
      v_next := jsonb_build_object('value', v_last_value, 'id', v_last_id);
    end if;
  end if;

  return jsonb_build_object(
    'rows', v_rows,
    'has_more', v_has_more,
    'next_cursor', v_next
  );
end;
$$;

-- -----------------------------------------------------------------
-- RPC access: service_role only. The Edge Functions call these
-- with the service_role key; the anon/authenticated roles (and
-- the read-only SQL helper) must not be able to call them.
-- -----------------------------------------------------------------
revoke all on function public.record_proof_failure(text, text) from public;
revoke all on function public.reset_proof_failures(text, text) from public;
revoke all on function public.wipe_all_tables() from public;
revoke all on function public.sync_pull_page(text, timestamptz, uuid, integer) from public;
grant execute on function public.record_proof_failure(text, text) to service_role;
grant execute on function public.reset_proof_failures(text, text) to service_role;
grant execute on function public.wipe_all_tables() to service_role;
grant execute on function public.sync_pull_page(text, timestamptz, uuid, integer) to service_role;
