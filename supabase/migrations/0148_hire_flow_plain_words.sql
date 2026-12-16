-- 0148 — the hire flow in plain words (16 Dec).
--
-- A recruiter who clicked Approve on a step that was not theirs was told
-- "This step is Someone's to decide." app.person_name answers 'Someone' for a
-- null approver, so a step routed to a role (a capability, no named person)
-- never fell through to anything better. Now the refusal names who can decide:
--   * a step named to a person: that person ("Only Bea HR can decide this step.");
--   * a step for a role: who holds it in the company, up to three names, then
--     "or N others" (the same people app.notify_task tells);
--   * nobody to name: the step's label ("Only the Hiring approver can …").
--
-- app.decide_task is 0138's definition with only that message changed.
-- It lives in the app schema with the default execute grant, kept as is.

begin;

create or replace function app.task_deciders(t public.approval_tasks) returns text
language plpgsql stable security definer set search_path = public as $$
declare
  v_names text[];
  v_shown text;
begin
  if t.approver_id is not null then
    return coalesce((select full_name from public.people where id = t.approver_id), 'the ' || t.label);
  end if;
  if t.capability is not null then
    select array_agg(p.full_name order by p.full_name) into v_names
      from app.approvers_or_contacts(t.company_id, t.capability) h
      join public.people p on p.id = h;
  end if;
  if coalesce(array_length(v_names, 1), 0) = 0 then
    return 'the ' || t.label;
  end if;
  if array_length(v_names, 1) <= 3 then
    return array_to_string(v_names[1:array_length(v_names, 1) - 1], ', ')
        || case when array_length(v_names, 1) > 1 then ' or ' else '' end
        || v_names[array_length(v_names, 1)];
  end if;
  v_shown := array_to_string(v_names[1:3], ', ');
  return v_shown || ' or ' || (array_length(v_names, 1) - 3)
      || case when array_length(v_names, 1) - 3 = 1 then ' other' else ' others' end;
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
    raise exception 'Only % can decide this step.', app.task_deciders(v_task)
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

commit;
