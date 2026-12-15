-- Paradise-Flutter migration 20261215000004: person identity,
-- needs-reason stamp, rent-schedule/journal links (deep-audit
-- batch 6: F-19, F-28). NOT YET APPLIED when written; the
-- coordinator applies it on the owner's order.
--
-- DEPLOY ORDER: apply migrations 20261215000001..00003 first,
-- then this migration, then deploy the matching sync-ingest
-- Edge Function, then release the client.
-- - Migration first, old functions live: columns are additive
--   with defaults; the replaced sync_ingest_apply keeps the
--   same plan shape, defaults the new keys for old plans, and
--   v1.9.12 clients keep syncing unchanged.
-- - Function first (not recommended): the new sync-ingest
--   sends the new optional fields; jsonb_populate_record
--   ignores unknown keys against the old RPC, and the
--   sequential fallback strips new fields on 42703. The
--   reason_requested stamp simply does not land until this
--   migration applies. Migration-first has no gap.
--
-- What changes:
-- 1. transactions gains reason_person_id (stable counterparty
--    identity across renames) and reason_requested (nullable
--    needs-reason judgement stamped when the SMS landed, so
--    Windows/restores count the phone's pendings; null =
--    legacy, never overwrites a stamp).
-- 2. properties.owner_person_id, deals.buyer_person_id /
--    seller_person_id, obligations.person_id: the same stable
--    identity on every record naming a person.
-- 3. obligations gains property_id (rent schedule -> file)
--    and source_transaction_id (the transaction that created
--    it, for exact unlink reversal / no duplicates).
-- 4. journal_entries gains transaction_id (the bank
--    transaction the entry books, for reconciliation).
-- 5. sync_ingest_apply: metadata allowlist gains the two
--    transaction columns (reason_requested cast boolean);
--    obligation property links null out when their target is
--    gone; old-client payloads default the new text columns.
--
-- Security: SECURITY DEFINER with pinned search_path,
-- service_role-only EXECUTE, same as before. RLS unchanged.
-- Nothing is dropped.

alter table public.transactions
  add column if not exists reason_person_id text not null default '',
  add column if not exists reason_requested boolean;

alter table public.properties
  add column if not exists owner_person_id text not null default '';

alter table public.deals
  add column if not exists buyer_person_id text not null default '',
  add column if not exists seller_person_id text not null default '';

alter table public.obligations
  add column if not exists person_id text not null default '',
  add column if not exists property_id uuid
    references public.properties(id) on delete set null,
  add column if not exists source_transaction_id text not null default '';

alter table public.journal_entries
  add column if not exists transaction_id text not null default '';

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
    'journal_entries', 'updated_at',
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
    'metadata_updated_at', 'server_updated_at',
    -- Person identity + needs-reason stamp (audit F-19/F-28).
    'reason_person_id', 'reason_requested',
    -- Opening/adjustment documents (audit F-17): kind, and the
    -- amount correction a newer metadata clock may carry for
    -- those kinds only (the Edge Function enforces that;
    -- transaction money columns still never change).
    'kind', 'amount_rial', 'direction'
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
        -- Old-function plans carry none of the new keys:
        -- jsonb_populate_record would fill NULL over the
        -- column defaults, so default them explicitly.
        foreach v_key in array array[
          'account_clue', 'sender', 'ledger_account_id'
        ] loop
          if (v_row -> v_key) is null
              or v_row -> v_key = 'null'::jsonb then
            v_row := jsonb_set(v_row, array[v_key], '""'::jsonb);
          end if;
        end loop;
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
        -- Details clock (audit F-17): details_updated_at when
        -- the client sends it, else the identifiers clock
        -- (v1.9.12 payloads). Only a payload WITH a details
        -- clock may deliberately clear a stored value; a
        -- clockless wipe-shaped upload still cannot.
        v_in_clock := coalesce(
          (v_row ->> 'details_updated_at')::timestamptz,
          (v_row ->> 'identifiers_updated_at')::timestamptz);
        v_stored_clock := least(
          coalesce(
            (v_stored ->> 'details_updated_at')::timestamptz,
            (v_stored ->> 'identifiers_updated_at')::timestamptz),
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
          if v_sent = ''
              and (v_row ->> 'details_updated_at') is not null
              and v_clock_wins then
            -- Deliberate clear by a current client with a
            -- winning details clock (audit F-17).
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(''::text));
            v_ident_landed := true;
          elsif length(regexp_replace(v_sent, '\D', '', 'g')) <= 4 then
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
        -- The details clock advances whenever a current
        -- client's details win, even when no identifier landed
        -- (a rename alone must not leave the stored clock old
        -- enough for a stale snapshot to revert it).
        if (v_row ->> 'details_updated_at') is not null
            and v_clock_wins then
          v_merged := jsonb_set(v_merged,
            array['details_updated_at'],
            v_row -> 'details_updated_at');
        else
          v_merged := jsonb_set(v_merged,
            array['details_updated_at'],
            coalesce(v_stored -> 'details_updated_at', 'null'::jsonb));
        end if;
        -- Routing identity (audit F-17/F-18): clue/sender/
        -- ledger id follow the details clock; empty clears
        -- only with a winning details clock present.
        foreach v_key in array array[
          'account_clue', 'sender', 'ledger_account_id'
        ] loop
          v_sent := coalesce(v_row ->> v_key, '');
          v_kept := coalesce(v_stored ->> v_key, '');
          if v_sent = '' and v_kept <> ''
              and not ((v_row ->> 'details_updated_at') is not null
                       and v_clock_wins) then
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_kept));
          elsif v_kept <> '' and v_sent <> v_kept
              and not v_clock_wins then
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_kept));
          end if;
        end loop;
        -- Newest applied SMS only ever advances.
        v_merged := jsonb_set(v_merged, array['last_sms_at'],
          to_jsonb(greatest(
            (v_row ->> 'last_sms_at')::timestamptz,
            (v_stored ->> 'last_sms_at')::timestamptz)));
        -- Holder / expiry: empty never clobbers (audit F-02);
        -- a non-empty value lands only on a winning clock or
        -- over an empty stored value, so a stale snapshot
        -- cannot revert a newer rename.
        foreach v_key in array array['holder_name', 'expiry'] loop
          v_sent := coalesce(v_row ->> v_key, '');
          v_kept := coalesce(v_stored ->> v_key, '');
          if (v_sent = ''
                and not ((v_row ->> 'details_updated_at') is not null
                         and v_clock_wins))
              or (v_kept <> '' and v_sent <> v_kept
                  and not v_clock_wins) then
            v_merged := jsonb_set(v_merged, array[v_key],
              to_jsonb(v_kept));
          end if;
        end loop;
        -- Low-balance threshold: null never clobbers.
        if ((v_row -> 'low_balance_threshold_rial') is null
            or v_row -> 'low_balance_threshold_rial' = 'null'::jsonb)
            and not ((v_row ->> 'details_updated_at') is not null
                     and v_clock_wins)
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
                 details_updated_at, account_clue, sender,
                 ledger_account_id, last_sms_at,
                 updated_at, server_updated_at)
              = (select r.bank_name, r.account_number_last4,
                        r.balance_rial, r.holder_name, r.expiry,
                        r.low_balance_threshold_rial,
                        r.card_number, r.account_number, r.sheba,
                        r.identifiers_updated_at,
                        r.balance_updated_at,
                        r.details_updated_at, r.account_clue,
                        r.sender, r.ledger_account_id, r.last_sms_at,
                        r.updated_at,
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
    elsif v_table = 'obligations' then
      -- Deal AND property links (rent schedules, audit F-28)
      -- null out when their target is gone, never FK-abort.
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
    elsif v_table = 'journal_entries' then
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

    -- New text columns (audit F-19/F-28): payloads from older
    -- clients carry none of these keys; jsonb_populate would
    -- fill NULL over the column defaults and abort on the
    -- NOT NULL constraint, so default them explicitly.
    if v_table in ('properties', 'deals', 'obligations',
                   'journal_entries') then
      if v_table = 'properties' then
        select coalesce(jsonb_agg(
          case when (r -> 'owner_person_id') is null
                    or r -> 'owner_person_id' = 'null'::jsonb
               then jsonb_set(r, array['owner_person_id'], '""'::jsonb)
               else r end), '[]'::jsonb)
          into v_rows from jsonb_array_elements(v_rows) r;
      end if;
      if v_table = 'deals' then
        select coalesce(jsonb_agg(
          jsonb_set(
            case when (r -> 'buyer_person_id') is null
                      or r -> 'buyer_person_id' = 'null'::jsonb
                 then jsonb_set(r, array['buyer_person_id'], '""'::jsonb)
                 else r end,
            array['seller_person_id'],
            case when (r -> 'seller_person_id') is null
                      or r -> 'seller_person_id' = 'null'::jsonb
                 then '""'::jsonb
                 else r -> 'seller_person_id' end)),
          '[]'::jsonb)
          into v_rows from jsonb_array_elements(v_rows) r;
      end if;
      if v_table = 'obligations' then
        select coalesce(jsonb_agg(
          jsonb_set(
            case when (r -> 'person_id') is null
                      or r -> 'person_id' = 'null'::jsonb
                 then jsonb_set(r, array['person_id'], '""'::jsonb)
                 else r end,
            array['source_transaction_id'],
            case when (r -> 'source_transaction_id') is null
                      or r -> 'source_transaction_id' = 'null'::jsonb
                 then '""'::jsonb
                 else r -> 'source_transaction_id' end)),
          '[]'::jsonb)
          into v_rows from jsonb_array_elements(v_rows) r;
      end if;
      if v_table = 'journal_entries' then
        select coalesce(jsonb_agg(
          case when (r -> 'transaction_id') is null
                  or r -> 'transaction_id' = 'null'::jsonb
             then jsonb_set(r, array['transaction_id'], '""'::jsonb)
             else r end), '[]'::jsonb)
          into v_rows from jsonb_array_elements(v_rows) r;
      end if;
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
             case when v_key in ('is_own_transfer', 'rejected',
                                  'reason_requested')
                    then 'boolean'
                  when v_key = 'amount_rial'
                    then 'bigint'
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
        null::public.transactions,
        (select coalesce(jsonb_agg(
           case when (e -> 'reason_person_id') is null
                     or e -> 'reason_person_id' = 'null'::jsonb
                then jsonb_set(
                       case when (e -> 'kind') is null
                                 or e -> 'kind' = 'null'::jsonb
                            then jsonb_set(e, array['kind'],
                                   '"transaction"'::jsonb)
                            else e end,
                       array['reason_person_id'], '""'::jsonb)
                when (e -> 'kind') is null
                     or e -> 'kind' = 'null'::jsonb
                then jsonb_set(e, array['kind'],
                       '"transaction"'::jsonb)
                else e end), '[]'::jsonb)
         from jsonb_array_elements(v_rows) e)) r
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

