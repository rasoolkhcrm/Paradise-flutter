-- Recreate wipe_all_tables with an explicit WHERE clause on every
-- DELETE (D-108).
--
-- The live Paradise-Flutter database rejects a DELETE without a
-- WHERE clause: the first live wipe attempt (2026-12-13, a
-- correctly proved wipe-data call made during the R-335 diagnosis)
-- failed with "failed to delete tables: DELETE requires a WHERE
-- clause" and deleted nothing — the transaction rolled back, as
-- designed. That error is the database's DELETE-guard (the
-- pg_safeupdate extension's message), which was never mentioned in
-- the repo migrations: it must have been enabled on the live
-- project outside the repo. The guard is a good thing to keep; the
-- fix is to ask for the wipe explicitly, with `where true`, which
-- the guard accepts — the intent (delete every row) stays in the
-- function, now in a form the database can see.
--
-- Everything else is unchanged from migration 20261211000002:
-- same table order (children first, device_auth last), same
-- per-table deleted counts in the returned JSON, same deliberate
-- exclusions (device_nonces, wipe_operations, proof_failures are
-- bookkeeping, not user data). CREATE OR REPLACE keeps the
-- existing grants (service_role only, 20261211000003); they are
-- repeated below so the file states the access rule on its own.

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

  delete from public.device_auth where true;
  get diagnostics v_n = row_count;
  v_counts := v_counts || jsonb_build_object('device_auth', v_n);

  return v_counts;
end;
$$;

-- Keep the hardening from migration 20261211000003 after the
-- replace: SECURITY DEFINER with the search path pinned, so the
-- function runs with the owner's rights (the service_role caller
-- deletes through it without depending on RLS).
alter function public.wipe_all_tables()
  security definer;
alter function public.wipe_all_tables()
  set search_path = public;

-- RPC access: service_role only (unchanged). The wipe-data Edge
-- Function calls this with the service_role key; the anon and
-- authenticated roles must not be able to call it.
revoke all on function public.wipe_all_tables() from public;
grant execute on function public.wipe_all_tables() to service_role;
