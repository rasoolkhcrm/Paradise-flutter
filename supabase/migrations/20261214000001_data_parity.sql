-- Paradise-Flutter migration 20261214000001: full cross-device
-- data parity (R-352). Additive only: new columns with defaults,
-- one new table (reminders), and the pull/wipe RPC table lists
-- extended. Nothing is dropped, no row is deleted, RLS is
-- unchanged (enabled everywhere, no permissive policies; the
-- Edge Functions with the service_role key remain the only
-- read/write path).
--
-- Why: the owner requires everything visible on the phone to be
-- visible on Windows. Transaction reason metadata (R-351),
-- obligation cheque/installment/settlement fields, the
-- personal-asset property kind, reminders, and bank-account
-- expiry / low-balance threshold were local-only.
--
-- Link ids on transactions (property_id, deal_id, due_id) store
-- the SERVER uuid of the linked entity (the client maps its
-- local id through syncUuidForLocalId, D-019, and maps back on
-- pull); they are plain text, not foreign keys, because a link
-- may legitimately point at an entity that has not uploaded yet
-- and must never block the transaction write. related_transaction_id
-- stores the ledger document id, which is the same on every
-- device (it is also the sms_hash).
--
-- metadata_updated_at is the last-write-wins clock for the
-- metadata columns only: the money columns of a transaction
-- stay immutable once posted, and sync-ingest updates metadata
-- on an existing row only when the incoming clock is at least
-- the stored one.

alter table public.transactions
  add column if not exists reason text not null default '',
  add column if not exists reason_kind text not null default '',
  add column if not exists reason_person_name text not null default '',
  add column if not exists related_transaction_id text not null default '',
  add column if not exists property_id text not null default '',
  add column if not exists deal_id text not null default '',
  add column if not exists due_id text not null default '',
  add column if not exists is_own_transfer boolean not null default false,
  add column if not exists rejected boolean not null default false,
  add column if not exists source text not null default 'sms',
  add column if not exists description text not null default '',
  add column if not exists metadata_updated_at timestamptz;

alter table public.obligations
  add column if not exists cheque_number text not null default '',
  add column if not exists bank_name text not null default '',
  add column if not exists installment_count integer not null default 0,
  add column if not exists settlements jsonb not null default '[]'::jsonb,
  add column if not exists direction text not null default 'payable';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'obligations_direction_known'
  ) then
    alter table public.obligations
      add constraint obligations_direction_known
      check (direction in ('payable', 'receivable'));
  end if;
end $$;

-- Receivable direction rode the notes column with a machine
-- marker (R-351 interim). Promote it to the real column and
-- strip the marker so the stored notes are the owner's words.
update public.obligations
set direction = 'receivable',
    notes = case
      when notes = '[paradise:receivable]' then ''
      else substring(notes from length('[paradise:receivable]') + 2)
    end
where notes = '[paradise:receivable]'
   or notes like '[paradise:receivable]' || chr(10) || '%';

alter table public.personal_assets
  add column if not exists property_kind text not null default '';

alter table public.bank_accounts
  add column if not exists expiry text not null default '',
  add column if not exists low_balance_threshold_rial bigint;

create table if not exists public.reminders (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  due_date timestamptz not null,
  done boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists reminders_due_date_idx
  on public.reminders (due_date);

alter table public.reminders enable row level security;

-- sync_pull_page: same function as migration 20261213000002,
-- with 'reminders' added to the table list (ordered by
-- updated_at). New columns on existing tables ride along
-- automatically because the RPC returns whole rows.
create or replace function public.sync_pull_page(
  p_table text,
  p_cursor_value timestamptz default null,
  p_cursor_id uuid default null,
  p_limit integer default 1000
) returns jsonb
language plpgsql
security definer
set search_path = public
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
    'phase5_trash', 'reminders'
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
    when 'reminders' then 'updated_at'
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
    if p_cursor_value is not null and p_cursor_id is null then
      raise exception 'cursor value and cursor id must be given together';
    end if;
    -- A null cursor value with an id is a cursor minted from a
    -- NULL order value (a transaction with no occurred_at): it
    -- means '-infinity', the value those rows sort by. Accept
    -- it instead of raising, so old cursors page correctly.
    if p_cursor_value is null and p_cursor_id is not null then
      p_cursor_value := '-infinity'::timestamptz;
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
      -- Never emit a null cursor value: a NULL order value is
      -- '-infinity' in the keyset, so the cursor says so. The
      -- old null value is what locked page 2 (see header).
      v_next := jsonb_build_object(
        'value', coalesce(v_last_value, '-infinity'),
        'id', v_last_id
      );
    end if;
  end if;

  return jsonb_build_object(
    'rows', v_rows,
    'has_more', v_has_more,
    'next_cursor', v_next
  );
end;
$$;

alter function public.sync_pull_page(text, timestamptz, uuid, integer)
  security definer;
alter function public.sync_pull_page(text, timestamptz, uuid, integer)
  set search_path = public;
revoke all on function public.sync_pull_page(text, timestamptz, uuid, integer)
  from anon, authenticated, public;
grant execute on function public.sync_pull_page(text, timestamptz, uuid, integer)
  to service_role;

-- wipe_all_tables: same function as migration 20261213000001,
-- with reminders included so the single full wipe (phone +
-- server) also removes synced reminders.
create or replace function public.wipe_all_tables()
returns jsonb
language plpgsql
as $$
declare
  v_counts jsonb := '{}'::jsonb;
  v_n integer;
begin
  -- Each DELETE carries `where true` so the database's
  -- no-WHERE DELETE guard (D-108) accepts it: the wipe is the one
  -- place in the system that means "every row".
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

  delete from public.device_auth where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_auth', v_n);

  return v_counts;
end;
$$;

alter function public.wipe_all_tables() security definer;
alter function public.wipe_all_tables() set search_path = public;
revoke all on function public.wipe_all_tables()
  from anon, authenticated, public;
grant execute on function public.wipe_all_tables() to service_role;
