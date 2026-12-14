-- Sync-pull NULL cursor fix + SECURITY DEFINER regression fix
-- (R-341, audit findings verified against main 22254a79).
--
-- APPLIED to the live Paradise-Flutter project on 2026-12-13
-- (owner order, v1.9.3 round), together with the redeploy of all
-- eight Edge Functions. (Header corrected 2026-12-15: the old
-- "NOT APPLIED" text was stale and misled external audits.)
--
-- Applies on the Paradise-Flutter project ONLY
-- (rswkfachflzbpzzhhesg). Never run this on the old Paradise
-- project.
--
-- Two fixes:
--
-- 1. sync_pull_page cursor lock. Rows with a NULL order value
--    (a transaction with no occurred_at) sort first through
--    coalesce(..., '-infinity'), but the page cursor was built
--    from the raw column, so a full page of NULL-occurred_at
--    transactions returned next_cursor { value: null, id: ... }
--    and the next page then raised 'cursor value and cursor id
--    must be given together' — HTTP 500, and the pull locked
--    forever once more than one page (500) of such transactions
--    existed. The recreated function (a) emits '-infinity' as
--    the cursor value for a NULL order value, so the cursor is
--    self-describing, and (b) accepts an incoming null value
--    with an id as '-infinity', so a cursor minted by the old
--    function still pages correctly. Everything else — table
--    allowlist, keyset ordering, limit+1 has_more probe,
--    bank_accounts id-only cursor — is unchanged from migration
--    20261211000002. (The sync-pull Edge Function also translates
--    a null cursor value to '-infinity' before calling, so the
--    lock is fixed by either side alone; both together keep
--    every client/server combination working.)
--
-- 2. SECURITY DEFINER / search_path regression.
--    record_proof_failure was recreated by migration
--    20261211000004 (per-source failure window) WITHOUT the
--    SECURITY DEFINER + pinned search_path hardening that
--    migration 20261211000003 had applied, and that migration
--    revoked EXECUTE from public only, not from anon and
--    authenticated. This migration re-applies the hardening to
--    record_proof_failure and restates it for the other three
--    RPCs (reset_proof_failures, wipe_all_tables,
--    sync_pull_page), so every RPC is service_role-only,
--    SECURITY DEFINER, with search_path pinned to public —
--    stated in one place, whatever earlier replaces preserved.

-- -----------------------------------------------------------------
-- 1. sync_pull_page with a NULL-safe cursor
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

-- -----------------------------------------------------------------
-- 2. SECURITY DEFINER + pinned search_path + service_role-only
--    EXECUTE for all four RPCs (the record_proof_failure
--    regression from 20261211000004, restated for the rest).
-- -----------------------------------------------------------------
alter function public.record_proof_failure(text, text)
  security definer;
alter function public.record_proof_failure(text, text)
  set search_path = public;
alter function public.reset_proof_failures(text, text)
  security definer;
alter function public.reset_proof_failures(text, text)
  set search_path = public;
alter function public.wipe_all_tables()
  security definer;
alter function public.wipe_all_tables()
  set search_path = public;
alter function public.sync_pull_page(text, timestamptz, uuid, integer)
  security definer;
alter function public.sync_pull_page(text, timestamptz, uuid, integer)
  set search_path = public;

revoke all on function public.record_proof_failure(text, text)
  from anon, authenticated, public;
revoke all on function public.reset_proof_failures(text, text)
  from anon, authenticated, public;
revoke all on function public.wipe_all_tables()
  from anon, authenticated, public;
revoke all on function public.sync_pull_page(text, timestamptz, uuid, integer)
  from anon, authenticated, public;

grant execute on function public.record_proof_failure(text, text)
  to service_role;
grant execute on function public.reset_proof_failures(text, text)
  to service_role;
grant execute on function public.wipe_all_tables()
  to service_role;
grant execute on function public.sync_pull_page(text, timestamptz, uuid, integer)
  to service_role;
