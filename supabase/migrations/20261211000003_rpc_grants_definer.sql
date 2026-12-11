-- Phase 2 follow-up: close the RPC execute grants (F-01/F-06
-- hardening).
--
-- The 20261211000002 migration revoked EXECUTE from PUBLIC, but
-- the anon and authenticated roles still held an explicit EXECUTE
-- grant on the four Phase 2 RPCs, so the anon key could call
-- sync_pull_page directly through PostgREST (verified live:
-- HTTP 200). Nothing leaked — the functions run as the invoker
-- and RLS returns no rows to anon — but the device proof was
-- bypassable as a gate, which defeats the point of F-01. This
-- migration revokes EXECUTE from anon, authenticated and public,
-- and makes the four functions SECURITY DEFINER with the
-- search_path pinned to public, so only the service_role key
-- (used by the Edge Functions) can run them, and they run with
-- the owner's rights instead of depending on RLS filtering.
-- Applies on the Paradise-Flutter project ONLY
-- (rswkfachflzbpzzhhesg).

revoke all on function public.record_proof_failure(text, text)
  from anon, authenticated, public;
revoke all on function public.reset_proof_failures(text, text)
  from anon, authenticated, public;
revoke all on function public.wipe_all_tables()
  from anon, authenticated, public;
revoke all on function public.sync_pull_page(text, timestamptz, uuid, integer)
  from anon, authenticated, public;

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

grant execute on function public.record_proof_failure(text, text)
  to service_role;
grant execute on function public.reset_proof_failures(text, text)
  to service_role;
grant execute on function public.wipe_all_tables()
  to service_role;
grant execute on function public.sync_pull_page(text, timestamptz, uuid, integer)
  to service_role;
