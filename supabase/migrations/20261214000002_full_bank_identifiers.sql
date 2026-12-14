-- Paradise-Flutter migration 20261214000002: full bank
-- identifiers sync (R-353, D-118). Additive only: four new
-- columns on bank_accounts. Nothing is dropped, no row is
-- deleted, RLS is unchanged (enabled, no permissive policies;
-- the signed Edge Functions remain the only read/write path).
--
-- Why: the owner explicitly superseded the last-4-only rule on
-- 2026-12-14 («شمارهٔ کامل هم همگام شود», «حتی روی کارت هم کامل
-- نشان داده شود», «مخفی نباشد») to complete R-352 parity:
-- everything visible on the phone must be visible on Windows,
-- including the complete card number, account number and Sheba,
-- displayed unmasked in the app. Notifications and public share
-- links remain number-free.
--
-- account_number_last4 stays for older clients. The full
-- identifier columns store canonical values only (Latin digits;
-- Sheba as IR + 24 digits); a last-four tail is never stored as
-- a full identifier. identifiers_updated_at is the account
-- details-edit clock sync-ingest compares during its merge, so
-- an older client (which sends no identifier fields) or a
-- device that only knows a tail can never clobber a known full
-- number. sync_pull_page already returns whole rows, so the new
-- columns ride the existing pull RPC with no function change.

alter table public.bank_accounts
  add column if not exists card_number text not null default '',
  add column if not exists account_number text not null default '',
  add column if not exists sheba text not null default '',
  add column if not exists identifiers_updated_at timestamptz;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'bank_accounts_card_number_format'
  ) then
    alter table public.bank_accounts
      add constraint bank_accounts_card_number_format
      check (card_number = '' or card_number ~ '^[0-9]{5,19}$');
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'bank_accounts_account_number_format'
  ) then
    alter table public.bank_accounts
      add constraint bank_accounts_account_number_format
      check (account_number = '' or account_number ~ '^[0-9]{5,34}$');
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'bank_accounts_sheba_format'
  ) then
    alter table public.bank_accounts
      add constraint bank_accounts_sheba_format
      check (sheba = '' or sheba ~ '^IR[0-9]{24}$');
  end if;
end $$;
