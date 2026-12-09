-- Paradise-Flutter core schema (migration 20261210000001).
-- Applied to the NEW Supabase project Paradise-Flutter only
-- (ref rswkfachflzbpzzhhesg, eu-central-1). The old Paradise project
-- (kzdiaytylivfpuhdmueh) is untouched.
--
-- Money rule (binding): all money is stored as whole Rial, bigint.
-- 1 Toman = 10 Rial. Display is Toman, truncated toward zero, never
-- rounded. Display values never feed back into calculations.
--
-- Row Level Security is enabled on every table. There are deliberately
-- NO permissive policies yet: the anon key cannot read or write these
-- tables until authenticated policies (or an Edge Function write path)
-- are added in a later phase. This is the secure default, matching the
-- old Paradise approach of no direct client writes to financial data.

create table if not exists public.bank_accounts (
  id uuid primary key default gen_random_uuid(),
  bank_name text not null,
  account_number_last4 text,
  balance_rial bigint not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.transactions (
  id uuid primary key default gen_random_uuid(),
  bank_account_id uuid not null references public.bank_accounts (id) on delete cascade,
  amount_rial bigint not null,
  balance_rial bigint,
  direction text not null check (direction in ('in', 'out')),
  sms_hash text unique,
  occurred_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists transactions_bank_account_id_idx
  on public.transactions (bank_account_id);
create index if not exists transactions_occurred_at_idx
  on public.transactions (occurred_at desc);

create table if not exists public.sync_outbox (
  id uuid primary key default gen_random_uuid(),
  entity text not null,
  entity_id text,
  payload jsonb not null,
  status text not null default 'pending'
    check (status in ('pending', 'uploaded', 'failed')),
  attempts integer not null default 0,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists sync_outbox_status_idx
  on public.sync_outbox (status, created_at);

alter table public.bank_accounts enable row level security;
alter table public.transactions enable row level security;
alter table public.sync_outbox enable row level security;
