-- 0142 — a cancelled hiring request can be reopened (2 Dec).
--
-- HR cancelled a request and then needed it back; there was no way to. Now
-- the requester or HR (the same people who may cancel) can reopen it:
--   * only a request that had been approved — one that never was is simply
--     requested again, through approval;
--   * it returns to Approved, the cancel reason cleared;
--   * the jobs the cancel closed come back: Open if they had ever opened,
--     Ready otherwise. Their candidates return with them (0096's
--     reopen_job_applications trigger), and a job closed for another reason
--     stays closed;
--   * the history says "reopened".
--
-- And app.may_steer_request answers false, not null, for a request with no
-- requester: null slipped past request_for_lifecycle's `if not …` and let
-- anyone hold, resume, cancel or reopen such a request.

begin;

create or replace function app.may_steer_request(p_request public.hiring_requests) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(p_request.requested_by = app.current_person_id(), false)
      or app.has_capability(p_request.company_id, 'jobs.approve')
      or app.has_capability(p_request.company_id, 'jobs.edit')
$$;

create or replace function public.reopen_hiring_request(p_request_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_req public.hiring_requests := app.request_for_lifecycle(p_request_id);
  v_jobs int;
begin
  if v_req.status <> 'cancelled' then
    raise exception 'Only a cancelled request can be reopened.' using errcode = '22023';
  end if;
  if not exists (select 1 from public.hiring_request_history where request_id = v_req.id and kind = 'approved') then
    raise exception 'This request was never approved, so it cannot be reopened. Request the hire again instead.' using errcode = '22023';
  end if;
  perform set_config('app.request_lifecycle', 'on', true);
  update public.hiring_requests set status = 'approved', cancel_reason = null where id = v_req.id;
  perform set_config('app.job_lifecycle', 'on', true);
  update public.jobs
     set status = case when opened_at is not null then 'open' else 'ready' end
   where hiring_request_id = v_req.id and status = 'closed' and closed_reason like 'Request cancelled:%';
  get diagnostics v_jobs = row_count;
  perform set_config('app.job_lifecycle', 'off', true);
  perform set_config('app.request_lifecycle', 'off', true);
  return jsonb_build_object('status', 'approved', 'jobs_reopened', v_jobs);
end $$;

revoke all on function public.reopen_hiring_request(uuid) from public, anon;
grant execute on function public.reopen_hiring_request(uuid) to authenticated;

-- The history: cancelled -> approved is a reopen, as filled -> approved is.
create or replace function app.log_hiring_request_history() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_kind text;
begin
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then return new; end if;
  v_kind := case
    when tg_op = 'UPDATE' and new.status = 'submitted' and old.status = 'changes_requested' then 'resubmitted'
    when tg_op = 'UPDATE' and old.status = 'on_hold' and new.status in ('submitted', 'approved') then 'resumed'
    when tg_op = 'UPDATE' and old.status in ('filled', 'cancelled') and new.status = 'approved' then 'reopened'
    else new.status end;
  insert into public.hiring_request_history (request_id, company_id, kind, reason, snapshot, actor_id)
  values (new.id, new.company_id, v_kind,
          case when v_kind in ('changes_requested', 'rejected') then new.change_reason
               when v_kind = 'on_hold' then new.hold_reason
               when v_kind = 'cancelled' then new.cancel_reason
               else null end,
          jsonb_build_object('title', new.title, 'reason', new.reason, 'headcount', new.headcount,
                             'target_start_date', new.target_start_date, 'hiring_manager_id', new.hiring_manager_id),
          app.current_person_id());
  return new;
end $$;

commit;
