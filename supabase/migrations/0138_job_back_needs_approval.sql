-- 0138: a job goes back to Draft or Ready only through an approval.
--
-- The maintainer's ruling (30 Nov 2026): a job past Ready (open, on hold,
-- filled, closed) may step back to Draft or Ready, but only once somebody
-- approves it, routed to the same approvers as the hiring request and decided
-- from My approvals. Ready -> Draft stays a direct move.
--
-- * public.job_status_requests: one row per ask, with its reason. One
--   pending ask per job at a time.
-- * public.request_job_back(job, to, reason): needs jobs.edit; starts the
--   approval on the engine of 0104 (subject_type 'job_status', route kind
--   'request').
-- * public.cancel_job_back(request): the requester, or anyone with jobs.edit
--   on the job's company, withdraws a pending ask ('cancelled'); its open
--   steps are superseded.
-- * app.decide_task gains the 'job_status' branch: approved -> the job takes
--   the asked status and forgets any hold memory (status_before_hold), so a
--   later resume of its hiring request cannot restore a stale status; changes requested or rejected both count as rejected
--   (like offers) and the requester reads why. As with hiring requests, the
--   requester does not decide their own ask (admins excepted).
-- * A trigger on jobs refuses open|on_hold|filled|closed -> draft|ready unless
--   the setting app.job_lifecycle is 'on'. The decision sets it; so does
--   resume_hiring_request (0101), which puts held jobs back where they were,
--   draft and ready included.
--
-- app.task_subject_title, app.notify_task, app.decide_task and
-- public.my_approvals are redefined from 0104 (their only definition), every
-- other branch unchanged, except that my_approvals now lets an admin see their
-- own ask (as decide_task lets them decide it).
--
-- offers_application_id_idx: the only index on offers.application_id so far
-- is 0003's partial unique one (live offers only), which a plain lookup by
-- application (the Candidates tab's embedded offers) cannot use.

begin;

-- ----------------------------------------------------------- the requests
create table public.job_status_requests (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs(id) on delete cascade,
  company_id uuid not null references public.companies(id) on delete cascade,
  to_status text not null check (to_status in ('draft', 'ready')),
  reason text not null check (length(trim(reason)) between 1 and 2000),
  requested_by uuid references public.people(id),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  decided_by uuid references public.people(id),
  decided_at timestamptz,
  decision_comment text,
  created_at timestamptz not null default now()
);
create unique index job_status_requests_one_pending on public.job_status_requests (job_id) where status = 'pending';
create index job_status_requests_job_idx on public.job_status_requests (job_id, created_at desc);

alter table public.job_status_requests enable row level security;
create policy sel on public.job_status_requests for select to authenticated
  using (app.has_capability(company_id, 'jobs.view'));
grant select on public.job_status_requests to authenticated;
grant all on public.job_status_requests to service_role;
create trigger audit after insert or update or delete on public.job_status_requests
  for each row execute function app.audit();

-- A job deleted while its ask waits takes the ask along; its steps stop waiting.
create or replace function app.job_status_request_gone() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.approval_tasks set status = 'superseded'
   where subject_type = 'job_status' and subject_id = old.id and status = 'open';
  return old;
end $$;
create trigger t9_supersede_steps after delete on public.job_status_requests
  for each row execute function app.job_status_request_gone();

alter table public.approval_tasks drop constraint approval_tasks_subject_type_check;
alter table public.approval_tasks add constraint approval_tasks_subject_type_check
  check (subject_type in ('request', 'offer', 'job_status'));

-- ------------------------------------------------------------ the guard
-- Not security definer: it only reads a setting.
create or replace function app.guard_job_back() returns trigger
language plpgsql set search_path = public as $$
begin
  if old.status in ('open', 'on_hold', 'filled', 'closed') and new.status in ('draft', 'ready')
     and coalesce(current_setting('app.job_lifecycle', true), '') <> 'on' then
    raise exception 'Moving a job back to Draft or Ready needs approval.' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger t1_job_back_needs_approval before update of status on public.jobs
  for each row execute function app.guard_job_back();

-- -------------------------------------------------------------- the ask
create or replace function public.request_job_back(p_job_id uuid, p_to text, p_reason text)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := app.current_person_id();
  v_job public.jobs;
  v_reason text := trim(coalesce(p_reason, ''));
  v_id uuid;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = p_job_id for update;
  if not found then
    raise exception 'That job no longer exists.' using errcode = '22023';
  end if;
  if not app.has_capability(v_job.company_id, 'jobs.edit') then
    raise exception 'Moving a job back needs jobs.edit in this company.' using errcode = '42501';
  end if;
  if p_to is null or p_to not in ('draft', 'ready') then
    raise exception 'A job goes back to Draft or Ready.' using errcode = '22023';
  end if;
  if v_job.status in ('draft', 'ready') then
    raise exception 'This job is already %; change it directly.', v_job.status using errcode = '22023';
  end if;
  if v_reason = '' then
    raise exception 'Say why the job goes back.' using errcode = '22023';
  end if;
  if length(v_reason) > 2000 then
    raise exception 'Keep the reason to 2,000 characters or fewer.' using errcode = '22023';
  end if;
  if exists (select 1 from public.job_status_requests where job_id = v_job.id and status = 'pending') then
    raise exception 'This job already has a request waiting for approval.' using errcode = '22023';
  end if;
  insert into public.job_status_requests (job_id, company_id, to_status, reason, requested_by)
  values (v_job.id, v_job.company_id, p_to, v_reason, v_me)
  returning id into v_id;
  perform app.start_approval('job_status', v_id, v_job.company_id, 'request');
  return v_id;
end $$;
grant execute on function public.request_job_back(uuid, text, text) to authenticated;

-- ---------------------------------------------------------- the withdrawal
create or replace function public.cancel_job_back(p_request_id uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := app.current_person_id();
  v_back public.job_status_requests;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_back from public.job_status_requests where id = p_request_id for update;
  if not found then
    raise exception 'That request no longer exists.' using errcode = '22023';
  end if;
  if v_back.requested_by is distinct from v_me and not app.has_capability(v_back.company_id, 'jobs.edit') then
    raise exception 'Only the person who asked, or someone who may edit this job, can withdraw this request.'
      using errcode = '42501';
  end if;
  if v_back.status <> 'pending' then
    raise exception 'This request is % — only a waiting request can be withdrawn.', v_back.status using errcode = '22023';
  end if;
  update public.approval_tasks set status = 'superseded'
   where subject_type = 'job_status' and subject_id = v_back.id and status = 'open';
  update public.job_status_requests set status = 'cancelled', decided_by = v_me, decided_at = now()
   where id = v_back.id;
end $$;
grant execute on function public.cancel_job_back(uuid) to authenticated;

-- ------------------------------------------------- 0104, redefined
create or replace function app.task_subject_title(t public.approval_tasks) returns text
language sql stable security definer set search_path = public as $$
  select case t.subject_type
    when 'request' then (select 'Hiring request: ' || r.title from public.hiring_requests r where r.id = t.subject_id)
    when 'job_status' then (select 'Job back to ' || initcap(q.to_status) || ': ' || j.title
            from public.job_status_requests q join public.jobs j on j.id = q.job_id where q.id = t.subject_id)
    else (select 'Offer: ' || c.full_name || coalesce(' · ' || j.title, '')
            from public.offers o join public.applications a on a.id = o.application_id
            join public.candidates c on c.id = a.candidate_id left join public.jobs j on j.id = a.job_id
           where o.id = t.subject_id) end
$$;

create or replace function app.notify_task(t public.approval_tasks) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_title text := coalesce(app.task_subject_title(t), 'Approval');
  v_to uuid;
  v_exclude uuid;
begin
  if t.subject_type = 'request' then
    select requested_by into v_exclude from public.hiring_requests where id = t.subject_id;
  elsif t.subject_type = 'job_status' then
    select requested_by into v_exclude from public.job_status_requests where id = t.subject_id;
  end if;
  for v_to in
    select x from (
      select t.approver_id as x where t.approver_id is not null
      union select d.delegate_id from public.approval_delegates d
             where t.approver_id is not null and d.person_id = t.approver_id and app.is_absent(t.approver_id)
      union select h from app.approvers_or_contacts(t.company_id, t.capability) h where t.capability is not null
    ) s where x is not null and x is distinct from v_exclude
  loop
    perform app.notify(v_to, t.company_id, 'approval.task', 'Approval needed: ' || v_title,
      t.label || ' · step ' || t.position, '/hiring?tab=approvals', 'approval_task', t.id,
      'approval.task:' || t.id, true);
  end loop;
end $$;

create or replace function app.decide_task(p_task_id uuid, p_decision text, p_comment text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := app.current_person_id();
  v_task public.approval_tasks;
  v_current public.approval_tasks;
  v_comment text := nullif(trim(coalesce(p_comment, '')), '');
  v_req public.hiring_requests;
  v_offer public.offers;
  v_back public.job_status_requests;
  v_next public.approval_tasks;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_task from public.approval_tasks where id = p_task_id for update;
  if not found then
    raise exception 'That approval no longer exists.' using errcode = '22023';
  end if;
  v_current := app.current_task(v_task.subject_type, v_task.subject_id);
  if v_task.status <> 'open' or v_current.id is distinct from v_task.id then
    raise exception 'This step is not waiting for a decision.' using errcode = '22023';
  end if;
  if not app.can_act_on_task(v_task) then
    raise exception 'This step is %''s to decide.', coalesce(app.person_name(v_task.approver_id), v_task.label)
      using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'changes_requested', 'rejected') then
    raise exception 'Approve, request changes or reject.' using errcode = '22023';
  end if;
  if p_decision <> 'approved' and v_comment is null then
    raise exception 'Say what needs to change, or why.' using errcode = '22023';
  end if;
  if length(coalesce(v_comment, '')) > 2000 then
    raise exception 'Keep the comment to 2,000 characters or fewer.' using errcode = '22023';
  end if;

  if v_task.subject_type = 'request' then
    select * into v_req from public.hiring_requests where id = v_task.subject_id for update;
    if v_req.status <> 'submitted' then
      raise exception 'This request is % — nothing to decide.', replace(v_req.status, '_', ' ') using errcode = '22023';
    end if;
    if v_req.requested_by = v_me and not app.is_admin() then
      raise exception 'Requesters cannot decide their own hiring request' using errcode = '42501';
    end if;
  elsif v_task.subject_type = 'job_status' then
    select * into v_back from public.job_status_requests where id = v_task.subject_id for update;
    if v_back.id is null then
      raise exception 'That request no longer exists.' using errcode = '22023';
    end if;
    if v_back.status <> 'pending' then
      raise exception 'This request is % — nothing to decide.', v_back.status using errcode = '22023';
    end if;
    if v_back.requested_by = v_me and not app.is_admin() then
      raise exception 'Requesters cannot decide their own request' using errcode = '42501';
    end if;
    if p_decision = 'changes_requested' then p_decision := 'rejected'; end if;
  else
    select * into v_offer from public.offers where id = v_task.subject_id for update;
    if v_offer.status <> 'in_approval' then
      raise exception 'This offer is not in approval.' using errcode = '22023';
    end if;
    if p_decision = 'changes_requested' then p_decision := 'rejected'; end if;
  end if;

  update public.approval_tasks
     set status = p_decision, comment = v_comment, acted_by = v_me, acted_at = now()
   where id = v_task.id;

  perform set_config('app.request_lifecycle', 'on', true);
  if p_decision = 'approved' then
    v_next := app.current_task(v_task.subject_type, v_task.subject_id);
    if v_next.id is not null then
      perform app.notify_task(v_next);
    elsif v_task.subject_type = 'request' then
      update public.hiring_requests set status = 'approved', decided_by = v_me, decided_at = now(), change_reason = null
       where id = v_req.id;
    elsif v_task.subject_type = 'job_status' then
      perform set_config('app.job_lifecycle', 'on', true);
      update public.jobs set status = v_back.to_status, status_before_hold = null where id = v_back.job_id;
      perform set_config('app.job_lifecycle', 'off', true);
      update public.job_status_requests set status = 'approved', decided_by = v_me, decided_at = now(), decision_comment = v_comment
       where id = v_back.id;
    else
      update public.offers set status = 'approved', approved_by = v_me, returned_reason = null where id = v_offer.id;
    end if;
  elsif v_task.subject_type = 'request' then
    if p_decision = 'rejected' then
      update public.approval_tasks set status = 'superseded'
       where subject_type = 'request' and subject_id = v_req.id and status = 'open';
    end if;
    update public.hiring_requests set status = p_decision, change_reason = v_comment, decided_by = v_me, decided_at = now()
     where id = v_req.id;
  elsif v_task.subject_type = 'job_status' then
    update public.approval_tasks set status = 'superseded'
     where subject_type = 'job_status' and subject_id = v_back.id and status = 'open';
    update public.job_status_requests set status = 'rejected', decided_by = v_me, decided_at = now(), decision_comment = v_comment
     where id = v_back.id;
    if v_back.requested_by is not null and v_back.requested_by <> v_me then
      perform app.notify(v_back.requested_by, v_back.company_id, 'job.back_returned',
        'Not approved: ' || coalesce(app.task_subject_title(v_task), 'job back'), v_comment,
        '/hiring/jobs/' || v_back.job_id, 'job', v_back.job_id, 'job.back_returned:' || v_task.id);
    end if;
  else
    update public.approval_tasks set status = 'superseded'
     where subject_type = 'offer' and subject_id = v_offer.id and status = 'open';
    update public.offers set status = 'draft', approved_by = null, returned_reason = v_comment where id = v_offer.id;
    if v_offer.created_by is not null and v_offer.created_by <> v_me then
      perform app.notify(v_offer.created_by, v_offer.company_id, 'offer.returned',
        'Offer sent back: ' || coalesce(app.task_subject_title(v_task), 'offer'), v_comment,
        '/hiring?tab=applicants', 'offer', v_offer.id, 'offer.returned:' || v_task.id);
    end if;
  end if;
  perform set_config('app.request_lifecycle', 'off', true);

  return jsonb_build_object('decision', p_decision,
    'subject_status', case when v_task.subject_type = 'request'
      then (select status from public.hiring_requests where id = v_task.subject_id)
      when v_task.subject_type = 'job_status'
      then (select status from public.job_status_requests where id = v_task.subject_id)
      else (select status from public.offers where id = v_task.subject_id) end);
end $$;

/** My approvals (9.4): the current steps I may decide, newest first. */
create or replace function public.my_approvals() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc), '[]'::jsonb) from (
    select t.id, t.subject_type, t.subject_id, t.company_id, co.name as company, t.round, t.position, t.label,
           t.created_at, app.task_subject_title(t) as title,
           (select count(*) from public.approval_tasks t2 where t2.subject_type = t.subject_type
              and t2.subject_id = t.subject_id and t2.round = t.round) as steps,
           case when t.subject_type = 'offer' then (select jsonb_build_object('terms', o.terms, 'in_band', o.in_band,
                  'band_note', o.band_note, 'application_id', o.application_id) from public.offers o where o.id = t.subject_id)
                when t.subject_type = 'job_status' then (select jsonb_build_object('to_status', q.to_status, 'reason', q.reason,
                  'job_id', q.job_id, 'job_title', j.title, 'requester', app.person_name(q.requested_by))
                  from public.job_status_requests q join public.jobs j on j.id = q.job_id where q.id = t.subject_id)
                else (select jsonb_build_object('headcount', r.headcount, 'reason', r.reason, 'budget', r.budget,
                  'requester', app.person_name(r.requested_by)) from public.hiring_requests r where r.id = t.subject_id) end as detail,
           t.approver_id is not null and t.approver_id <> app.current_person_id() as as_delegate
      from public.approval_tasks t
      join public.companies co on co.id = t.company_id
     where t.status = 'open'
       and t.id = (app.current_task(t.subject_type, t.subject_id)).id
       and (t.approver_id = app.current_person_id()
            or (t.approver_id is not null and app.is_absent(t.approver_id)
                and exists (select 1 from public.approval_delegates d
                             where d.person_id = t.approver_id and d.delegate_id = app.current_person_id()))
            or (t.capability is not null and app.has_capability(t.company_id, t.capability)))
       and not (t.subject_type = 'request' and exists (select 1 from public.hiring_requests r
                                                       where r.id = t.subject_id and r.requested_by = app.current_person_id()))
       and not (t.subject_type = 'job_status' and not app.is_admin()
                and exists (select 1 from public.job_status_requests q
                             where q.id = t.subject_id and q.requested_by = app.current_person_id()))
  ) x
$$;
grant execute on function public.my_approvals() to authenticated;

-- ------------------------------------------------- 0101, redefined
-- Resuming a request puts its held jobs back where they were; that may be
-- draft or ready, which is a restore, not a step back.
create or replace function public.resume_hiring_request(p_request_id uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_req public.hiring_requests := app.request_for_lifecycle(p_request_id);
  v_back text;
  v_jobs int;
begin
  if v_req.status <> 'on_hold' then
    raise exception 'This request is not on hold.' using errcode = '22023';
  end if;
  v_back := coalesce(v_req.status_before_hold, 'submitted');
  perform set_config('app.request_lifecycle', 'on', true);
  update public.hiring_requests
     set status = v_back, status_before_hold = null, hold_reason = null, hold_review_on = null
   where id = v_req.id;
  perform set_config('app.job_lifecycle', 'on', true);
  update public.jobs
     set status = status_before_hold, status_before_hold = null
   where hiring_request_id = v_req.id and status = 'on_hold' and status_before_hold is not null;
  get diagnostics v_jobs = row_count;
  perform set_config('app.job_lifecycle', 'off', true);
  perform set_config('app.request_lifecycle', 'off', true);
  return jsonb_build_object('status', v_back, 'jobs_resumed', v_jobs);
end $$;

-- ------------------------------------------------------------ offers index
create index if not exists offers_application_id_idx on public.offers (application_id);

commit;
