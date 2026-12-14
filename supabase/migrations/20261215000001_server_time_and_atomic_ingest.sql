-- Paradise-Flutter migration 20261215000001: server reference
-- time for last-write-wins + atomic sync-ingest (R-357, audit
-- Batch 2 items 1-2). APPLIED to the live Paradise-Flutter
-- project 2026-12-15 on the owner's ship order, BEFORE deploying
-- the matching sync-ingest/sync-pull Edge Functions for the full
-- effect; the new sync-ingest also works before this migration
-- (it falls back to sequential writes when the RPC is missing),
-- and v1.9.11 clients keep working either way (additive column,
-- whole-row pull returns it, old clients ignore it).
--
-- 1. server_updated_at: stamped by the server (sync-ingest) on
--    every ingested row, so conflict resolution compares server
--    time, not a possibly skewed device clock. The Edge Function
--    also clamps client conflict timestamps that lie in the
--    future (updated_at / metadata_updated_at /
--    identifiers_updated_at) down to server time, so a device
--    with its clock set ahead cannot win every future edit.
--    Backfill: the best server-side approximation of when the
--    row last changed (its stored updated_at, else created_at).
--
-- 2. sync_ingest_apply(p_plan jsonb): applies one whole
--    sync-ingest batch in ONE transaction — all-or-nothing. The
--    Edge Function still does all validation and merge reads
--    first and hands this RPC the final write plan:
--      { "upserts": { "<table>": [row, ...], ... },
--        "deletes": [{ "table": "<table>", "id": "<uuid>" }],
--        "tx_metadata_updates": [{ "id": "<uuid>",
--                                  "fields": { ... } }],
--        "tx_inserts": [row, ...] }
--    Rows in the plan are complete (the function fills column
--    defaults and server stamps), because a missing key would
--    populate as NULL. created_at is never overwritten on
--    conflict. Transaction inserts keep the sms_hash
--    ignore-duplicates rule. Returns
--    { "applied": <rows written>, "tx_inserted": <new tx rows> }
--    so the function can report honest applied/skipped counts.
--    Any error aborts the whole batch: nothing is half-applied,
--    and the client retries the batch safely (upserts by id,
--    transaction id/sms_hash uniqueness).
--
-- Security: SECURITY DEFINER with a pinned search_path,
-- service_role-only EXECUTE (same pattern as sync_pull_page,
-- migration 20261213000002). Table and column names in the
-- dynamic SQL come only from the allowlists below and from
-- information_schema, always quoted with %I — never from raw
-- plan text.

alter table public.bank_accounts
  add column if not exists server_updated_at timestamptz;
alter table public.transactions
  add column if not exists server_updated_at timestamptz;
alter table public.properties
  add column if not exists server_updated_at timestamptz;
alter table public.deals
  add column if not exists server_updated_at timestamptz;
alter table public.obligations
  add column if not exists server_updated_at timestamptz;
alter table public.personal_assets
  add column if not exists server_updated_at timestamptz;
alter table public.reminders
  add column if not exists server_updated_at timestamptz;

update public.bank_accounts
  set server_updated_at = coalesce(updated_at, created_at)
  where server_updated_at is null;
update public.transactions
  set server_updated_at = coalesce(metadata_updated_at, created_at)
  where server_updated_at is null;
update public.properties
  set server_updated_at = coalesce(updated_at, created_at)
  where server_updated_at is null;
update public.deals
  set server_updated_at = coalesce(updated_at, created_at)
  where server_updated_at is null;
update public.obligations
  set server_updated_at = coalesce(updated_at, created_at)
  where server_updated_at is null;
update public.personal_assets
  set server_updated_at = coalesce(updated_at, created_at)
  where server_updated_at is null;
update public.reminders
  set server_updated_at = coalesce(updated_at, created_at)
  where server_updated_at is null;

create or replace function public.sync_ingest_apply(p_plan jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  -- Dependency order: a deal's property, an obligation's or
  -- journal entry's deal, and a transaction's bank account must
  -- exist before the row that references them.
  v_upsert_order text[] := array[
    'properties', 'deals', 'obligations', 'personal_assets',
    'journal_entries', 'phase5_trash', 'reminders', 'bank_accounts'
  ];
  v_delete_tables text[] := array[
    'properties', 'deals', 'obligations', 'personal_assets',
    'journal_entries', 'phase5_trash', 'reminders'
  ];
  v_metadata_columns text[] := array[
    'reason', 'reason_kind', 'reason_person_name',
    'related_transaction_id', 'property_id', 'deal_id', 'due_id',
    'is_own_transfer', 'rejected', 'source', 'description',
    'metadata_updated_at', 'server_updated_at'
  ];
  v_table text;
  v_rows jsonb;
  v_set_clause text;
  v_count integer;
  v_applied integer := 0;
  v_tx_inserted integer := 0;
  v_delete jsonb;
  v_update jsonb;
  v_key text;
begin
  -- Upserts, in dependency order. Only allowlisted tables are
  -- read from the plan; anything else in the plan is ignored
  -- here (the Edge Function validates the plan it builds).
  foreach v_table in array v_upsert_order loop
    v_rows := p_plan -> 'upserts' -> v_table;
    if v_rows is null or jsonb_typeof(v_rows) <> 'array'
        or jsonb_array_length(v_rows) = 0 then
      continue;
    end if;
    -- Update every column except the id and created_at (a
    -- re-sent row must never rewrite its creation time).
    select string_agg(
             format('%I = excluded.%I', column_name, column_name),
             ', ')
      into v_set_clause
      from information_schema.columns
      where table_schema = 'public'
        and table_name = v_table
        and column_name not in ('id', 'created_at');
    execute format(
      'insert into public.%I '
      || 'select * from jsonb_populate_recordset(null::public.%I, $1) '
      || 'on conflict (id) do update set %s',
      v_table, v_table, v_set_clause)
      using v_rows;
    get diagnostics v_count = row_count;
    v_applied := v_applied + v_count;
  end loop;

  -- Deletes after upserts: a batch that upserts and then
  -- deletes the same row ends deleted, never resurrected.
  for v_delete in
    select * from jsonb_array_elements(
      coalesce(p_plan -> 'deletes', '[]'::jsonb))
  loop
    v_table := v_delete ->> 'table';
    if not (v_table = any (v_delete_tables)) then
      raise exception 'sync_ingest_apply: delete table not allowed: %',
        v_table;
    end if;
    execute format('delete from public.%I where id = $1', v_table)
      using (v_delete ->> 'id')::uuid;
    -- Deleting a missing row is not an error (already gone);
    -- it still counts as applied, matching the Edge Function's
    -- previous accounting.
    v_applied := v_applied + 1;
  end loop;

  -- Transaction reason-metadata updates (money columns never
  -- change). Field names are allowlist-checked one by one.
  for v_update in
    select * from jsonb_array_elements(
      coalesce(p_plan -> 'tx_metadata_updates', '[]'::jsonb))
  loop
    v_set_clause := '';
    for v_key in select jsonb_object_keys(v_update -> 'fields') loop
      if not (v_key = any (v_metadata_columns)) then
        raise exception
          'sync_ingest_apply: metadata field not allowed: %', v_key;
      end if;
      v_set_clause := v_set_clause
        || format('%I = ($1 -> ''fields'' ->> %L)::%s, ',
             v_key, v_key,
             case when v_key in ('is_own_transfer', 'rejected')
                    then 'boolean'
                  when v_key in ('metadata_updated_at',
                                 'server_updated_at')
                    then 'timestamptz'
                  else 'text' end);
    end loop;
    if v_set_clause = '' then
      continue;
    end if;
    v_set_clause := rtrim(v_set_clause, ', ');
    execute format(
      'update public.transactions set %s where id = $2', v_set_clause)
      using v_update, (v_update ->> 'id')::uuid;
    get diagnostics v_count = row_count;
    v_applied := v_applied + v_count;
  end loop;

  -- New transactions: sms_hash duplicates are skipped, never
  -- duplicated (a re-sent SMS). A primary-key clash aborts the
  -- whole batch; the Edge Function pre-checks existing ids, so
  -- that only happens on a genuine race, and the client retry
  -- then skips the row honestly.
  v_rows := p_plan -> 'tx_inserts';
  if v_rows is not null and jsonb_typeof(v_rows) = 'array'
      and jsonb_array_length(v_rows) > 0 then
    insert into public.transactions
      select * from jsonb_populate_recordset(
        null::public.transactions, v_rows)
      on conflict (sms_hash) do nothing;
    get diagnostics v_tx_inserted = row_count;
    v_applied := v_applied + v_tx_inserted;
  end if;

  return jsonb_build_object(
    'applied', v_applied,
    'tx_inserted', v_tx_inserted);
end;
$$;

revoke all on function public.sync_ingest_apply(jsonb)
  from anon, authenticated, public;
grant execute on function public.sync_ingest_apply(jsonb)
  to service_role;
