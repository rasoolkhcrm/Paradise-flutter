-- Paradise-Flutter migration 20261210000004: Phase 6 share links.
-- Applied to the NEW Supabase project Paradise-Flutter only
-- (ref rswkfachflzbpzzhhesg, eu-central-1). The old Paradise project
-- (kzdiaytylivfpuhdmueh) is untouched.
--
-- A share link opens one property file to the public without an
-- account (old R-046): the customer sees only public information
-- and chosen photos. The link carries a random token (the token is
-- the secret; the property id alone opens nothing), can be
-- disabled, can expire, and can be revoked. Location is shown only
-- when allow_location is true. photo_paths holds the chosen photos
-- as Storage references (property-photos/<property uuid>/<file>).
--
-- Row Level Security is enabled with deliberately NO permissive
-- policies: the anon key cannot read or write this table directly.
-- The write/read paths are the share-links and public-share Edge
-- Functions (service_role key, strict validation). Single manager
-- only (D-018): no owner/manager columns, no roles.

create table if not exists public.share_links (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties (id) on delete cascade,
  token text not null unique,
  enabled boolean not null default true,
  expires_at timestamptz,
  allow_location boolean not null default false,
  photo_paths text[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists share_links_token_idx on public.share_links (token);
create index if not exists share_links_property_id_idx on public.share_links (property_id);

alter table public.share_links enable row level security;
