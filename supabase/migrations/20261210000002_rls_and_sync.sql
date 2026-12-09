-- Paradise-Flutter migration 20261210000002: RLS stays closed,
-- sync-ingest Edge Function is the only write path.
-- Applied to the NEW Supabase project Paradise-Flutter only
-- (ref rswkfachflzbpzzhhesg, eu-central-1). The old Paradise project
-- (kzdiaytylivfpuhdmueh) is untouched.
--
-- Anon read/write stays CLOSED on bank_accounts, transactions and
-- sync_outbox: RLS is enabled on all three tables and there are
-- deliberately NO permissive policies. Do NOT add a public policy to
-- make a client upload work. The Edge Function
-- supabase/functions/sync-ingest (service_role key, bypasses RLS)
-- is the only write path into the financial tables.
--
-- Owner PIN / authenticated access is a later phase; until then the
-- function trusts any caller presenting a valid anon-key JWT (the
-- Supabase gateway verifies the JWT before the function runs).
--
-- Money rule (binding): all money is stored as whole Rial, bigint.
-- 1 Toman = 10 Rial. Display is Toman, truncated toward zero, never
-- rounded.
--
-- This migration is re-runnable: the new check constraints are added
-- inside DO blocks that skip them when they already exist.

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'bank_accounts_balance_rial_non_negative'
  ) then
    alter table public.bank_accounts
      add constraint bank_accounts_balance_rial_non_negative
      check (balance_rial >= 0);
  end if;
end $$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'transactions_amount_rial_non_zero'
  ) then
    alter table public.transactions
      add constraint transactions_amount_rial_non_zero
      check (amount_rial <> 0);
  end if;
end $$;
