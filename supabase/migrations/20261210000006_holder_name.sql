-- Account holder name (old R-072): the name shown on the bank
-- card and in the account details. Synced from the app; empty
-- when the owner never entered one.
alter table public.bank_accounts
  add column if not exists holder_name text not null default '';
