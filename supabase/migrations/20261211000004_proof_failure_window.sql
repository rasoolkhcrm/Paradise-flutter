-- Per-source failure window (P-07).
--
-- Applies on the Paradise-Flutter project ONLY
-- (rswkfachflzbpzzhhesg). Never run this on the old Paradise
-- project. Replaces public.record_proof_failure from migration
-- 20261211000002, which admitted the per-source counter had NO
-- time window: 5 failures spread over months locked the source
-- again on the next failure, until a successful proof cleared
-- it. The new version gives the per-source counter the same
-- rolling 1-hour window the per-device backstop already has:
-- a failure more than an hour after the previous one starts a
-- fresh count of 1 instead of adding to a stale total. The
-- lock itself is unchanged (5 failures in the window lock the
-- source for 5 minutes). The source key is also capped at 64
-- characters here (defence in depth: the Edge Functions cap it
-- too), so a crafted header cannot grow the proof_failures
-- table with long keys. Stale rows are pruned by the Edge
-- Functions (pruneProofFailures, next to pruneNonces), so no
-- schema change is needed for pruning.
--
-- CREATE OR REPLACE keeps the existing grants (service_role
-- only, from 20261211000002/20261211000003); they are repeated
-- below so the file states the access rule on its own.

create or replace function public.record_proof_failure(
  p_source text,
  p_device_id text
) returns jsonb
language plpgsql
as $$
declare
  v_source text := left(p_source, 64);
  v_src_failures integer;
  v_src_locked boolean := false;
  v_dev_failures integer := 0;
  v_dev_window timestamptz;
  v_dev_locked boolean := false;
begin
  insert into public.proof_failures (source_key, failures, updated_at)
  values (v_source, 1, now())
  on conflict (source_key) do update
    set failures = case
          -- A failure more than an hour after the previous one
          -- starts a fresh window instead of adding to a stale
          -- count (P-07).
          when public.proof_failures.updated_at < now() - interval '1 hour' then 1
          else public.proof_failures.failures + 1 end,
        updated_at = now()
  returning failures into v_src_failures;

  if v_src_failures >= 5 then
    update public.proof_failures
      set locked_until = now() + interval '5 minutes'
      where source_key = v_source;
    v_src_locked := true;
  end if;

  if p_device_id is not null then
    select failed_attempts, failed_window_start
      into v_dev_failures, v_dev_window
      from public.device_auth
      where id = p_device_id
      for update;
    if found then
      if v_dev_window is null
        or v_dev_window < now() - interval '1 hour'
      then
        update public.device_auth
          set failed_attempts = 1,
              failed_window_start = now(),
              updated_at = now()
          where id = p_device_id;
        v_dev_failures := 1;
      else
        update public.device_auth
          set failed_attempts = failed_attempts + 1,
              updated_at = now()
          where id = p_device_id
          returning failed_attempts into v_dev_failures;
      end if;
      if v_dev_failures >= 20 then
        update public.device_auth
          set locked_until = now() + interval '15 minutes'
          where id = p_device_id;
        v_dev_locked := true;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'source_failures', v_src_failures,
    'source_locked', v_src_locked,
    'device_failures', v_dev_failures,
    'device_locked', v_dev_locked
  );
end;
$$;

-- RPC access: service_role only. The Edge Functions call this
-- with the service_role key; the anon/authenticated roles must
-- not be able to call it.
revoke all on function public.record_proof_failure(text, text) from public;
grant execute on function public.record_proof_failure(text, text) to service_role;
