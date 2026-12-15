-- Paradise-Flutter migration 20261215000002: server-side
-- last-write-wins, atomic merge decisions, and stable pull
-- pagination (deep-audit batch 4: F-10, F-22, F-23, F-25,
-- F-26). NOT YET APPLIED when written; the coordinator applies
-- it on the owner's order.
--
-- DEPLOY ORDER: apply this migration FIRST, then deploy the
-- matching sync-ingest and sync-pull Edge Functions.
-- - Migration first, old functions still live: the new
--   sync_ingest_apply enforces LWW/CAS/merge on the OLD plan
--   shape too (same keys), and the new sync_pull_page keeps
--   the same cursor shape, so v1.9.12 clients and the old
--   functions keep working; they just gain the protections.
-- - Functions first (not recommended): the new sync-ingest
--   still sends the same plan shape, so the old RPC applies it
--   unconditionally exactly as today (edge-side pre-filtering
--   and bank merge still protect the common cases); the new
--   sync-pull falls back to per-table sync_pull_page calls
--   when sync_pull_pages is missing and says so with
--   fallback_used. Nothing breaks either way; migration-first
--   is the order that never has a protection gap.
-- - v1.9.12 clients: payloads are unchanged and accepted as
--   before. Their bank-account payload carries no
--   balance_updated_at, so balance keeps applying (details and
--   identifiers are clock-protected); the new columns ride the
--   whole-row pull and old clients ignore them.
--
-- What changes:
-- 1. journal_entries and phase5_trash gain server_updated_at
--    (the other tables got it in 20261215000001), backfilled
--    from created_at / deleted_at. bank_accounts gains
--    balance_updated_at, the balance-as-of clock a newer
--    client may send; NULL means "unknown" (every pre-existing
--    row, and every v1.9.12 upload).
-- 2. sync_ingest_apply now DECIDES inside the transaction
--    (F-10/F-22), instead of applying the Edge Function's
--    pre-read decisions unconditionally:
--    - Whole-row LWW: an upsert whose conflict clock
--      (updated_at; created_at for journal entries;
--      deleted_at for trash) is strictly older than the
--      stored clock is skipped and the stored row is NOT
--      re-stamped, so a stale upload can neither clobber a
--      newer row nor pose as newest on pull. Equal clocks
--      apply (idempotent re-send, journal deal-link clearing,
--      same-millisecond edits), but an identical row is not
--      rewritten or re-stamped. A stored clock in the future
--      (skewed device, pre-clamp era) is compared clamped to
--      the incoming server stamp + 300 s, mirroring the Edge
--      Function's future-clamp, so it cannot block every
--      later edit forever.
--    - Bank accounts merge field by field against the stored
--      row read FOR UPDATE in this transaction: identifiers,
--      holder/expiry/threshold and bank name follow the
--      identifiers (details-edit) clock with empty-never-
--      clobbers; a longer identifier no longer wins by length
--      alone, so a deliberate correction with a newer clock
--      wins and a stale longer number cannot resurrect.
--      Balance follows balance_updated_at when both sides
--      carry one. A merge that changes nothing writes nothing
--      and does not re-stamp.
--    - Transaction metadata updates are compare-and-swap on
--      metadata_updated_at inside the transaction; money
--      columns still never change.
--    - References are re-checked inside the transaction: a
--      deal/obligation/journal row whose property/deal was
--      deleted after the Edge Function's pre-check (or is
--      absent for any other reason) is stored with the link
--      nulled instead of aborting the whole batch on a
--      foreign key forever; a transaction whose bank account
--      is gone is skipped, not poison. Transaction inserts
--      ignore ANY unique conflict (id or sms_hash), so a race
--      can never abort the batch either.
--    - Deletes still apply after upserts within the plan.
--      Same-row delete+upsert ORDER inside one client batch
--      is resolved by the Edge Function before the plan is
--      built (last entry for a row wins; see sync-ingest), so
--      the plan never carries both for one row.
--    Returns per-category applied counts so the function can
--    report honest applied/skipped.
-- 3. sync_pull_page orders by the server stamp
--    (coalesce(server_updated_at, legacy clock, '-infinity'),
--    id) instead of the mutable client updated_at, aggregates
--    with ORDER BY inside jsonb_agg, and mints the cursor
--    from the ordered last row (F-26). A row updated mid-pull
--    moves to the end and may repeat (the client deduplicates
--    by id); it can no longer move backwards and be missed.
--    bank_accounts keeps its id-only cursor (immutable key).
-- 4. sync_pull_pages reads every requested table's page in
--    ONE transaction under SHARE table locks taken in the
--    ingest write order, so one pull response is a
--    cross-table snapshot: a concurrent ingest either lands
--    wholly before or wholly after the page set. (Pages of a
--    multi-page pull are still separate snapshots; a row
--    changed between pages repeats or arrives next pull,
--    never lost — the client merges LWW and deduplicates.)
--
-- Security: SECURITY DEFINER with pinned search_path,
-- service_role-only EXECUTE, same as before. RLS is unchanged
-- (enabled, no permissive policies). Nothing is dropped; no
-- user-data table or column is removed. Dynamic SQL table and
-- column names come only from the allowlists below and from
-- information_schema, always quoted with %I.

alter table public.journal_entries
  add column if not exists server_updated_at timestamptz;
alter table public.phase5_trash
  add column if not exists server_updated_at timestamptz;
alter table public.bank_accounts
  add column if not exists balance_updated_at timestamptz;

update public.journal_entries
  set server_updated_at = created_at
  where server_updated_at is null;
update public.phase5_trash
  set server_updated_at = deleted_at
  where server_updated_at is null;

-- Pull keyset indexes: (server stamp, id) per pulled table.
create index if not exists bank_accounts_pull_idx
  on public.bank_accounts (id);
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

-- -----------------------------------------------------------------
-- sync_ingest_apply v2: LWW + CAS + in-transaction merge (F-10/F-22)
-- -----------------------------------------------------------------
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
  -- The conflict clock each whole-row table is compared on.
  -- bank_accounts is absent: it merges field by field below.
  v_clock_columns jsonb := jsonb_build_object(
    'properties', 'updated_at',
    'deals', 'updated_at',
    'obligations', 'updated_at',
    'personal_assets', 'updated_at',
    'journal_entries', 'created_at',
    'phase5_trash', 'deleted_at',
    'reminders', 'updated_at'
  );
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
  v_clock text;
  v_rows jsonb;
  v_set_clause text;
  v_same_clause text;
  v_count integer;
  v_applied integer := 0;
  v_upserts_applied integer := 0;
  v_deletes_applied integer := 0;
  v_metadata_applied integer := 0;
  v_tx_inserted integer := 0;
  v_delete jsonb;
  v_update jsonb;
  v_key text;
  v_row jsonb;
  v_stored jsonb;
  v_merged jsonb;
  v_now timestamptz;
  v_in_clock timestamptz;
  v_stored_clock timestamptz;
  v_clock_wins boolean;
  v_ident_landed boolean;
  v_sent text;
  v_kept text;
  v_digits text;
begin
  foreach v_table in array v_upsert_order loop
    v_rows := p_plan -> 'upserts' -> v_table;
    if v_rows is null or jsonb_typeof(v_rows) <> 'array'
        or jsonb_array_length(v_rows) = 0 then
      continue;
    end if;

    if v_table = 'bank_accounts' then
      -- Field merge against the stored row, read FOR UPDATE in
      -- this transaction (F-22: two concurrent merges can no
      -- longer overwrite each other; the second re-reads the
      -- first's result). Mirrors mergeBankAccountRow in
      -- sync-ingest, which still runs first so the sequential
      -- fallback and a not-yet-migrated server stay protected.
      for v_row in select * from jsonb_array_elements(v_rows) loop
        select to_jsonb(t) into v_stored
          from public.bank_accounts t
          where t.id = (v_row ->> 'id')::uuid
          for update;
        if v_stored is null then
          insert into public.bank_accounts
            select * from jsonb_populate_record(
              null::public.bank_accounts, v_row)
            on conflict (id) do nothing;
          get diagnostics v_count = row_count;
          if v_count = 1 then
            v_upserts_applied := v_upserts_applied + 1;
            continue;
          end if;
          -- A concurrent first upload of the same account won
          -- the insert; merge against its row instead of
          -- aborting the batch on the primary key.
          select to_jsonb(t) into v_stored
            from public.bank_accounts t
            where t.id = (v_row ->> 'id')::uuid
            for update;
        end if;
        v_now := coalesce(
          (v_row ->> 'server_updated_at')::timestamptz, now());
        v_in_clock := (v_row ->> 'identifiers_updated_at')::timestamptz;
        v_stored_clock := least(
          (v_stored ->> 'identifiers_updated_at')::timestamptz,
          v_now + interval '300 seconds');
        -- The details clock wins ties; a missing incoming clock
        -- (older client) never overwrites a stored detail, but
        -- may fill an empty one (handled per field below).
        v_clock_wins := v_in_clock is not null
          and (v_stored_clock is null or v_in_clock >= v_stored_clock);
        v_merged := v_row;
        v_ident_landed := false;
        foreach v_key in array array[
          'card_number', 'account_number', 'sheba'
        ] loop
          v_sent := coalesce(v_row ->> v_key, '');
          v_kept := coalesce(v_stored ->> v_key, '');
          if length(regexp_replace(v_sent, '\D', '', 'g')) <= 4 then
            -- Absent, empty or a last-four tail: never clobbers.
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_kept));
          elsif length(regexp_replace(v_kept, '\D', '', 'g')) <= 4
              or v_clock_wins then
            -- Backfill over an unknown/tail value, or the newer
            -- details clock wins — including a deliberate
            -- correction to a SHORTER number. Length alone no
            -- longer wins (F-10 identifier bypass).
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_sent));
            v_ident_landed := true;
          else
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_kept));
          end if;
        end loop;
        if v_ident_landed and v_in_clock is not null
            and (v_stored_clock is null
                 or v_in_clock > v_stored_clock) then
          v_merged := jsonb_set(v_merged,
            array['identifiers_updated_at'],
            v_row -> 'identifiers_updated_at');
        else
          v_merged := jsonb_set(v_merged,
            array['identifiers_updated_at'],
            coalesce(v_stored -> 'identifiers_updated_at',
                     'null'::jsonb));
        end if;
        -- Holder / expiry: empty never clobbers (audit F-02);
        -- a non-empty value lands only on a winning clock or
        -- over an empty stored value, so a stale snapshot
        -- cannot revert a newer rename.
        foreach v_key in array array['holder_name', 'expiry'] loop
          v_sent := coalesce(v_row ->> v_key, '');
          v_kept := coalesce(v_stored ->> v_key, '');
          if v_sent = '' or (v_kept <> '' and not v_clock_wins) then
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_kept));
          end if;
        end loop;
        -- Low-balance threshold: null never clobbers.
        if (v_row -> 'low_balance_threshold_rial') is null
            or v_row -> 'low_balance_threshold_rial' = 'null'::jsonb
            or ((v_stored -> 'low_balance_threshold_rial')
                  is not null
                and v_stored -> 'low_balance_threshold_rial'
                    <> 'null'::jsonb
                and not v_clock_wins) then
          v_merged := jsonb_set(v_merged,
            array['low_balance_threshold_rial'],
            coalesce(v_stored -> 'low_balance_threshold_rial',
                     'null'::jsonb));
        end if;
        -- Bank name follows the details clock.
        if not v_clock_wins then
          v_merged := jsonb_set(v_merged, array['bank_name'],
            v_stored -> 'bank_name');
        end if;
        -- Balance follows its own clock when both sides carry
        -- one; a clockless upload (v1.9.12) still applies, and
        -- the stored clock only ever advances.
        if (v_row ->> 'balance_updated_at') is not null
            and (v_stored ->> 'balance_updated_at') is not null
            and (v_row ->> 'balance_updated_at')::timestamptz
                < least(
                    (v_stored ->> 'balance_updated_at')::timestamptz,
                    v_now + interval '300 seconds') then
          v_merged := jsonb_set(v_merged, array['balance_rial'],
            v_stored -> 'balance_rial');
          v_merged := jsonb_set(v_merged,
            array['balance_updated_at'],
            v_stored -> 'balance_updated_at');
        else
          v_merged := jsonb_set(v_merged,
            array['balance_updated_at'],
            to_jsonb(greatest(
              (v_row ->> 'balance_updated_at')::timestamptz,
              (v_stored ->> 'balance_updated_at')::timestamptz)));
        end if;
        -- last4 re-derived from the merged full number.
        v_digits := regexp_replace(
          coalesce(nullif(v_merged ->> 'card_number', ''),
                   v_merged ->> 'account_number', ''),
          '\D', '', 'g');
        if length(v_digits) > 4 then
          v_merged := jsonb_set(v_merged,
            array['account_number_last4'],
            to_jsonb(right(v_digits, 4)));
        elsif (v_merged -> 'account_number_last4') is null
            or v_merged -> 'account_number_last4' = 'null'::jsonb then
          v_merged := jsonb_set(v_merged,
            array['account_number_last4'],
            coalesce(v_stored -> 'account_number_last4',
                     'null'::jsonb));
        end if;
        v_merged := jsonb_set(v_merged, array['created_at'],
          v_stored -> 'created_at');
        -- A merge that changes nothing (stale echo) writes
        -- nothing and is not re-stamped as newest (F-10).
        if (v_merged - 'server_updated_at' - 'updated_at')
            is distinct from
            (v_stored - 'server_updated_at' - 'updated_at') then
          update public.bank_accounts t
            set (bank_name, account_number_last4, balance_rial,
                 holder_name, expiry, low_balance_threshold_rial,
                 card_number, account_number, sheba,
                 identifiers_updated_at, balance_updated_at,
                 updated_at, server_updated_at)
              = (select r.bank_name, r.account_number_last4,
                        r.balance_rial, r.holder_name, r.expiry,
                        r.low_balance_threshold_rial,
                        r.card_number, r.account_number, r.sheba,
                        r.identifiers_updated_at,
                        r.balance_updated_at, r.updated_at,
                        r.server_updated_at
                   from jsonb_populate_record(
                     null::public.bank_accounts, v_merged) r)
            where t.id = (v_row ->> 'id')::uuid;
          v_upserts_applied := v_upserts_applied + 1;
        end if;
      end loop;
      continue;
    end if;

    -- Reference re-check inside the transaction (F-22): a link
    -- whose target is gone (deleted after the Edge Function's
    -- pre-check, or never landed) is nulled, never an FK abort
    -- that poisons the batch on every retry. Targets created
    -- by this same plan count as existing.
    if v_table = 'deals' then
      select coalesce(jsonb_agg(
        case when (r ->> 'property_id') is not null
              and not exists (
                select 1 from public.properties p
                where p.id = (r ->> 'property_id')::uuid)
              and not exists (
                select 1 from jsonb_array_elements(
                  coalesce(p_plan -> 'upserts' -> 'properties',
                           '[]'::jsonb)) pr
                where pr ->> 'id' = r ->> 'property_id')
             then jsonb_set(r, array['property_id'], 'null'::jsonb)
             else r end), '[]'::jsonb)
        into v_rows
        from jsonb_array_elements(v_rows) r;
    elsif v_table in ('obligations', 'journal_entries') then
      select coalesce(jsonb_agg(
        case when (r ->> 'deal_id') is not null
              and not exists (
                select 1 from public.deals d
                where d.id = (r ->> 'deal_id')::uuid)
              and not exists (
                select 1 from jsonb_array_elements(
                  coalesce(p_plan -> 'upserts' -> 'deals',
                           '[]'::jsonb)) dr
                where dr ->> 'id' = r ->> 'deal_id')
             then jsonb_set(r, array['deal_id'], 'null'::jsonb)
             else r end), '[]'::jsonb)
        into v_rows
        from jsonb_array_elements(v_rows) r;
    end if;

    v_clock := v_clock_columns ->> v_table;
    select string_agg(
             format('%I = excluded.%I', column_name, column_name),
             ', ')
      into v_set_clause
      from information_schema.columns
      where table_schema = 'public'
        and table_name = v_table
        and column_name not in ('id', 'created_at');
    -- "Row actually changes" test, column by column (stamps
    -- and creation time excluded).
    select string_agg(
             format('%I.%I is not distinct from excluded.%I',
                    v_table, column_name, column_name),
             ' and ')
      into v_same_clause
      from information_schema.columns
      where table_schema = 'public'
        and table_name = v_table
        and column_name not in
          ('id', 'created_at', 'server_updated_at');
    -- LWW + no-op guard: update only when the incoming clock
    -- is not strictly older than the stored clock (stored
    -- future clocks compared clamped to the incoming server
    -- stamp + 300 s) AND the row actually changes, so a stale
    -- or identical re-send neither clobbers nor re-stamps.
    execute format(
      'insert into public.%I '
      || 'select * from jsonb_populate_recordset(null::public.%I, $1) '
      || 'on conflict (id) do update set %s '
      || 'where excluded.%I >= least('
      || 'coalesce(%I.%I, ''-infinity''::timestamptz), '
      || 'excluded.server_updated_at + interval ''300 seconds'') '
      || 'and not (%s)',
      v_table, v_table, v_set_clause,
      v_clock, v_table, v_clock, v_same_clause)
      using v_rows;
    get diagnostics v_count = row_count;
    v_upserts_applied := v_upserts_applied + v_count;
  end loop;

  -- Deletes after upserts (the plan never carries a delete and
  -- an upsert for the same row; the Edge Function resolves
  -- in-batch order last-entry-wins before building the plan).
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
    v_deletes_applied := v_deletes_applied + 1;
  end loop;

  -- Transaction reason-metadata updates, compare-and-swap on
  -- metadata_updated_at inside the transaction (F-22: a
  -- concurrent newer edit applying first can no longer be
  -- overwritten by an older clock applying second). Money
  -- columns never change; field names are allowlist-checked.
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
      'update public.transactions set %s where id = $2 '
      || 'and ($1 -> ''fields'' ->> ''metadata_updated_at'')'
      || '::timestamptz is not null '
      || 'and (metadata_updated_at is null '
      || 'or ($1 -> ''fields'' ->> ''metadata_updated_at'')'
      || '::timestamptz >= least(metadata_updated_at, '
      || '($1 -> ''fields'' ->> ''server_updated_at'')'
      || '::timestamptz + interval ''300 seconds''))',
      v_set_clause)
      using v_update, (v_update ->> 'id')::uuid;
    get diagnostics v_count = row_count;
    v_metadata_applied := v_metadata_applied + v_count;
  end loop;

  -- New transactions. A row whose bank account is gone is
  -- skipped (never an FK abort), and ANY unique conflict (id
  -- or sms_hash) is a skip, so a concurrent insert of the same
  -- SMS can never poison the batch.
  v_rows := p_plan -> 'tx_inserts';
  if v_rows is not null and jsonb_typeof(v_rows) = 'array'
      and jsonb_array_length(v_rows) > 0 then
    insert into public.transactions
      select r.* from jsonb_populate_recordset(
        null::public.transactions, v_rows) r
      where exists (
        select 1 from public.bank_accounts a
        where a.id = r.bank_account_id)
      on conflict do nothing;
    get diagnostics v_tx_inserted = row_count;
  end if;

  v_applied := v_upserts_applied + v_deletes_applied
    + v_metadata_applied + v_tx_inserted;
  return jsonb_build_object(
    'applied', v_applied,
    'tx_inserted', v_tx_inserted,
    'upserts_applied', v_upserts_applied,
    'deletes_applied', v_deletes_applied,
    'metadata_applied', v_metadata_applied);
end;
$$;

revoke all on function public.sync_ingest_apply(jsonb)
  from anon, authenticated, public;
grant execute on function public.sync_ingest_apply(jsonb)
  to service_role;

-- -----------------------------------------------------------------
-- sync_pull_page v2: server-stamp keyset, ordered aggregate (F-26)
-- -----------------------------------------------------------------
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
  v_legacy_col text;
  v_sql text;
  v_rows jsonb;
  v_count integer;
  v_has_more boolean := false;
  v_next jsonb := null;
  v_last jsonb;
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

  -- Fallback order value for a row with no server stamp yet
  -- (written before the stamp columns existed and never
  -- re-uploaded since the backfills).
  v_legacy_col := case p_table
    when 'transactions' then 'created_at'
    when 'journal_entries' then 'created_at'
    when 'phase5_trash' then 'deleted_at'
    else 'updated_at'
  end;

  if p_table = 'bank_accounts' then
    if p_cursor_value is not null then
      raise exception 'bank_accounts pages carry an id cursor only';
    end if;
    execute
      'select coalesce(jsonb_agg(to_jsonb(t) order by t.id), '
      || '''[]''::jsonb) from (select * from public.bank_accounts '
      || 'where ($1 is null or id > $1) '
      || 'order by id asc limit $2) t'
      into v_rows
      using p_cursor_id, p_limit + 1;
  else
    if p_cursor_value is not null and p_cursor_id is null then
      raise exception 'cursor value and cursor id must be given together';
    end if;
    -- A null cursor value with an id is a cursor minted from a
    -- NULL order value by an older function: it means
    -- '-infinity', the value those rows sort by.
    if p_cursor_value is null and p_cursor_id is not null then
      p_cursor_value := '-infinity'::timestamptz;
    end if;
    -- Order by the SERVER stamp, not the mutable client clock:
    -- a row updated mid-pull moves to the end (and may repeat,
    -- which the client deduplicates) instead of moving
    -- backwards past the cursor and being missed (F-26). The
    -- aggregate itself is ordered, and the cursor below is
    -- minted from the ordered last element.
    v_sql := format(
      'select coalesce(jsonb_agg(to_jsonb(t) - ''__ord'' '
      || 'order by t.__ord, t.id), ''[]''::jsonb) '
      || 'from (select *, coalesce(server_updated_at, %I, '
      || '''-infinity''::timestamptz) as __ord '
      || 'from public.%I '
      || 'where ($1 is null or '
      || '(coalesce(server_updated_at, %I, '
      || '''-infinity''::timestamptz), id) > ($1, $2)) '
      || 'order by coalesce(server_updated_at, %I, '
      || '''-infinity''::timestamptz) asc, id asc '
      || 'limit $3) t',
      v_legacy_col, p_table, v_legacy_col, v_legacy_col
    );
    execute v_sql into v_rows
      using p_cursor_value, p_cursor_id, p_limit + 1;
  end if;

  v_count := jsonb_array_length(v_rows);
  if v_count > p_limit then
    v_rows := v_rows - (v_count - 1);
    v_count := p_limit;
    v_has_more := true;
  end if;

  if v_has_more then
    v_last := v_rows -> (v_count - 1);
    if p_table = 'bank_accounts' then
      v_next := jsonb_build_object(
        'value', null, 'id', v_last ->> 'id');
    else
      v_next := jsonb_build_object(
        'value', coalesce(v_last ->> 'server_updated_at',
                          v_last ->> v_legacy_col,
                          '-infinity'),
        'id', v_last ->> 'id'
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

-- -----------------------------------------------------------------
-- sync_pull_pages: one cross-table snapshot per response (F-26)
-- -----------------------------------------------------------------
create or replace function public.sync_pull_pages(
  p_cursors jsonb,
  p_limit integer default 500
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  -- Lock order = the ingest write order (upserts in dependency
  -- order, then transactions), so a pull and an ingest queue
  -- behind each other instead of deadlocking in the common
  -- case; Postgres still detects the rare delete-order cycle
  -- and aborts one side, and both clients retry safely.
  v_lock_order text[] := array[
    'properties', 'deals', 'obligations', 'personal_assets',
    'journal_entries', 'phase5_trash', 'reminders',
    'bank_accounts', 'transactions'
  ];
  v_table text;
  v_cursor jsonb;
  v_result jsonb := '{}'::jsonb;
begin
  if p_limit is null or p_limit < 1 or p_limit > 2000 then
    raise exception 'p_limit must be between 1 and 2000';
  end if;
  if p_cursors is null or jsonb_typeof(p_cursors) <> 'object' then
    raise exception 'p_cursors must be an object';
  end if;
  foreach v_table in array v_lock_order loop
    execute format('lock table public.%I in share mode', v_table);
  end loop;
  for v_table in select jsonb_object_keys(p_cursors) loop
    if not (v_table = any (v_lock_order)) then
      raise exception 'unknown table %', v_table;
    end if;
    v_cursor := p_cursors -> v_table;
    v_result := v_result || jsonb_build_object(
      v_table,
      public.sync_pull_page(
        v_table,
        (v_cursor ->> 'value')::timestamptz,
        (v_cursor ->> 'id')::uuid,
        p_limit));
  end loop;
  return v_result;
end;
$$;

revoke all on function public.sync_pull_pages(jsonb, integer)
  from anon, authenticated, public;
grant execute on function public.sync_pull_pages(jsonb, integer)
  to service_role;
