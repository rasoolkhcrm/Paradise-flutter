-- Paradise-Flutter migration 20261210000003: Phase 5 tables
-- (properties, people, deals, obligations, personal assets,
-- journal entries, trash records).
-- Applied to the NEW Supabase project Paradise-Flutter only
-- (ref rswkfachflzbpzzhhesg, eu-central-1). The old Paradise project
-- (kzdiaytylivfpuhdmueh) is untouched.
--
-- Money rule (binding): all money is stored as whole Rial, bigint.
-- 1 Toman = 10 Rial. Display is Toman, truncated toward zero, never
-- rounded.
--
-- Row Level Security is enabled on every table with deliberately NO
-- permissive policies: the anon key cannot read or write these
-- tables directly. The write path is the sync-ingest Edge Function
-- (service_role key, strict validation), extended in Phase 5 for
-- these entities. Single manager only (D-018): no owner/manager
-- columns, no roles.

create table if not exists public.properties (
  id uuid primary key default gen_random_uuid(),
  code text not null,
  type text not null check (type in ('apartment', 'house', 'land', 'shop', 'office', 'garden', 'other')),
  purpose text not null check (purpose in ('sale', 'rent')),
  title text not null default '',
  province text not null default 'اردبیل',
  city text not null default 'سرعین',
  address text not null default '',
  area_sqm double precision,
  rooms integer,
  floor integer,
  total_floors integer,
  units_per_floor integer,
  year_built integer,
  deed_status text not null default '',
  land_kind text not null default '',
  apartment_scope text not null default '',
  price_per_metre_rial bigint,
  total_price_rial bigint,
  rent_deposit_rial bigint,
  monthly_rent_rial bigint,
  latitude double precision,
  longitude double precision,
  owner_name text not null default '',
  owner_phone text not null default '',
  description text not null default '',
  status text not null default 'available' check (status in ('available', 'sold', 'rented', 'archived')),
  photo_urls text[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists properties_code_idx on public.properties (code);
create index if not exists properties_status_idx on public.properties (status);

create table if not exists public.people (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text not null default '',
  role text not null default '',
  notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.deals (
  id uuid primary key default gen_random_uuid(),
  property_id uuid references public.properties (id) on delete set null,
  property_code text not null default '',
  kind text not null check (kind in ('buy', 'sell', 'rent')),
  final_price_rial bigint not null check (final_price_rial >= 0),
  total_commission_rial bigint not null check (total_commission_rial >= 0),
  buyer_name text not null default '',
  seller_name text not null default '',
  notes text not null default '',
  status text not null default 'active' check (status in ('draft', 'active', 'completed', 'cancelled')),
  receipts jsonb not null default '[]'::jsonb,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists deals_property_id_idx on public.deals (property_id);
create index if not exists deals_status_idx on public.deals (status);

create table if not exists public.obligations (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('cheque', 'installment', 'debt')),
  title text not null,
  amount_rial bigint not null check (amount_rial > 0),
  paid_rial bigint not null default 0 check (paid_rial >= 0),
  due_date timestamptz not null,
  person_name text not null default '',
  deal_id uuid references public.deals (id) on delete set null,
  status text not null default 'pending' check (status in ('pending', 'partial', 'settled', 'bounced')),
  notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists obligations_due_date_idx on public.obligations (due_date);
create index if not exists obligations_kind_idx on public.obligations (kind);

create table if not exists public.personal_assets (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('gold', 'coin', 'dollar', 'cash', 'other')),
  name text not null,
  amount double precision not null,
  unit text not null default '',
  purchase_price_rial bigint,
  purchase_at timestamptz,
  rate_key text not null default '',
  description text not null default '',
  last_quantity_change_reason text not null default '',
  estimated_sale_price_rial bigint,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.journal_entries (
  id uuid primary key default gen_random_uuid(),
  date timestamptz not null,
  description text not null default '',
  kind text not null check (kind in ('income', 'expense', 'transfer')),
  lines jsonb not null default '[]'::jsonb,
  deal_id uuid references public.deals (id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists journal_entries_date_idx on public.journal_entries (date desc);

create table if not exists public.phase5_trash (
  id uuid primary key default gen_random_uuid(),
  kind text not null,
  entity_id text not null,
  data jsonb not null,
  deleted_at timestamptz not null default now(),
  reason text not null default ''
);
create index if not exists phase5_trash_deleted_at_idx on public.phase5_trash (deleted_at);

alter table public.properties enable row level security;
alter table public.people enable row level security;
alter table public.deals enable row level security;
alter table public.obligations enable row level security;
alter table public.personal_assets enable row level security;
alter table public.journal_entries enable row level security;
alter table public.phase5_trash enable row level security;
