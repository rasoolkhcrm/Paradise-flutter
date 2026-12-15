-- Public-share rate limiting + finite-expiry cap (audit Low,
-- batch 11, R-364).
--
-- Deploy order: apply this migration BEFORE deploying the
-- public-share / share-links functions that use it. The
-- functions tolerate a missing RPC (log + allow) so the
-- reverse order degrades to no rate limit instead of an
-- outage, but migration-first is the intended order.
--
-- 1. rate_events kind 'public_share': the unauthenticated
--    public-share endpoint caps token guessing / scraping at
--    120 requests/minute/source through check_and_record_rate
--    (migration 20261215000006). The kind check constraint
--    from that migration must learn the new kind or every
--    insert is rejected.
alter table public.rate_events
  drop constraint if exists rate_events_kind_known;
alter table public.rate_events
  add constraint rate_events_kind_known
  check (kind in ('register', 'register_global', 'call', 'public_share'))
  not valid;

-- 2. Finite share expiry cap: at most one year after creation.
--    Explicit never-expiring (expires_at null) stays allowed —
--    it is the owner's deliberate choice (R-357). Legacy
--    never-expiring rows are deliberately NOT backfilled:
--    they cannot be told apart from an explicit owner choice,
--    and silently expiring a link the owner chose to keep
--    forever would break that choice; the owner can revoke
--    any of them from the app. NOT VALID so a pre-existing
--    far-future row cannot block the migration; the
--    constraint still governs every new/updated row, and the
--    share-links function enforces the same cap.
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'share_links_expiry_within_year') then
    alter table public.share_links
      add constraint share_links_expiry_within_year
      check (expires_at is null
             or expires_at <= created_at + interval '365 days')
      not valid;
  end if;
end $$;
