-- 0143 — the platform admin can do everything (2 Dec).
--
-- "Platform admin needs to be able to do ALL: all HR things, all General
-- administrator things, all IT things." has_capability already lets the admin
-- through; these are the checks that asked for one particular person instead
-- (the job's hiring manager, a step's named approver, a handover's other
-- side, the author of a scorecard, the owner of a task) or kept someone from
-- deciding their own item. Each now lets app.is_admin() through as well.
-- Every function below is production's definition with only that change.

begin;

-- Hiring-manager-only statuses: the admin may set them too.
CREATE OR REPLACE FUNCTION public.hm_set_status(p_application_id uuid, p_sub_status_key text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_note text := trim(coalesce(p_note, ''));
  v_status record;
  v_app record;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if length(v_note) > 2000 then
    raise exception 'Keep the note to 2,000 characters or fewer.' using errcode = '22023';
  end if;
  select s.key, s.label, s.stage_key, s.outcome, s.hm_only, s.archived_at into v_status
    from public.application_sub_statuses s where s.key = nullif(trim(coalesce(p_sub_status_key, '')), '');
  if not found or not v_status.hm_only or v_status.archived_at is not null then
    raise exception 'A hiring manager picks one of the hiring manager''s statuses.' using errcode = '22023';
  end if;

  select a.id, a.stage_key, a.sub_status_key, a.closed_at, a.withdrawn_reason, a.rejected_reason,
         j.hiring_manager_id, j.company_id, j.status as job_status, c.full_name,
         os.label as old_label, os.outcome as old_outcome, os.hm_only as old_hm_only
    into v_app
    from public.applications a
    join public.jobs j on j.id = a.job_id
    join public.candidates c on c.id = a.candidate_id
    left join public.application_sub_statuses os on os.key = a.sub_status_key
   where a.id = p_application_id;
  if not found then
    raise exception 'That application no longer exists.' using errcode = '22023';
  end if;
  if not app.is_admin() and (v_app.hiring_manager_id is distinct from v_me
     or not (app.has_capability(v_app.company_id, 'candidates.assigned')
             or app.has_capability(v_app.company_id, 'candidates.review'))) then
    raise exception 'Only the job''s hiring manager sets this.' using errcode = '42501';
  end if;
  if v_app.closed_at is not null or v_app.job_status in ('closed', 'filled') then
    raise exception 'This job is closed. Nothing more to decide here.' using errcode = '22023';
  end if;
  if v_app.stage_key <> 'screening' then
    raise exception '% is past screening — HR takes it from here.', v_app.full_name using errcode = '22023';
  end if;
  -- An HR outcome (rejected, withdrawn) is HR's; the HM changes only an open
  -- status or their own earlier call.
  if v_app.old_outcome <> 'open' and not coalesce(v_app.old_hm_only, false) then
    raise exception '% is closed at screening ("%"). HR reopens it first.', v_app.full_name, v_app.old_label
      using errcode = '22023';
  end if;
  if v_app.sub_status_key = v_status.key then
    return jsonb_build_object('set', 0);
  end if;

  insert into public.application_events
    (application_id, actor_id, kind, body, from_stage_key, to_stage_key, from_sub_status_key, to_sub_status_key)
  values (v_app.id, v_me, 'outreach', nullif(v_note, ''), v_app.stage_key, 'screening', v_app.sub_status_key, v_status.key);
  begin
    update public.applications
       set sub_status_key = v_status.key,
           withdrawn_reason = case
             when v_status.outcome = 'withdrew'
              and (btrim(coalesce(v_app.withdrawn_reason, '')) = ''
                   or lower(btrim(v_app.withdrawn_reason)) = lower(btrim(coalesce(v_app.old_label, ''))))
             then v_status.label
             when v_status.outcome = 'open'
              and lower(btrim(coalesce(v_app.withdrawn_reason, ''))) = lower(btrim(coalesce(v_app.old_label, '')))
             then null
             else withdrawn_reason end
     where id = v_app.id;
  exception when unique_violation then
    raise exception '% already has an open application for this job.', v_app.full_name using errcode = '22023';
  end;
  return jsonb_build_object('set', 1);
end $function$;

-- My approvals: the admin sees every open step, their own requests included (they may decide them: can_act_on_task).
CREATE OR REPLACE FUNCTION public.my_approvals()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
       and (app.is_admin()
            or t.approver_id = app.current_person_id()
            or (t.approver_id is not null and app.is_absent(t.approver_id)
                and exists (select 1 from public.approval_delegates d
                             where d.person_id = t.approver_id and d.delegate_id = app.current_person_id()))
            or (t.capability is not null and app.has_capability(t.company_id, t.capability)))
       and not (t.subject_type = 'request' and not app.is_admin() and exists (select 1 from public.hiring_requests r
                                                       where r.id = t.subject_id and r.requested_by = app.current_person_id()))
       and not (t.subject_type = 'job_status' and not app.is_admin()
                and exists (select 1 from public.job_status_requests q
                             where q.id = t.subject_id and q.requested_by = app.current_person_id()))
  ) x
$function$;

-- Equipment handovers: the admin may withdraw, sign or decline any of them.
CREATE OR REPLACE FUNCTION public.cancel_asset_handover(p_handover_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare h public.asset_handovers;
begin
  select * into h from public.asset_handovers where id = p_handover_id for update;
  if not found then raise exception 'Handover not found.'; end if;
  if not (app.is_self(h.started_by) or app.is_admin()) then
    raise exception 'Only whoever started this handover may withdraw it.' using errcode = '42501';
  end if;
  if h.status <> 'awaiting' then
    raise exception 'This handover is already %.', h.status;
  end if;
  update public.asset_handovers set status = 'cancelled' where id = p_handover_id;
  return jsonb_build_object('status', 'cancelled');
end $function$;

CREATE OR REPLACE FUNCTION public.accept_asset_handover(p_handover_id uuid, p_sign_name text, p_sign_method signature_method DEFAULT 'typed'::signature_method, p_sign_image text DEFAULT NULL::text, p_condition text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  h public.asset_handovers;
  v_company_name text;
  v_tag text;
  v_condition text;
  v_side text;
begin
  select * into h from public.asset_handovers where id = p_handover_id for update;
  if not found then raise exception 'Handover not found.'; end if;
  if h.status <> 'awaiting' then
    raise exception 'This handover is already %.', h.status;
  end if;
  if h.started_by = v_me then
    raise exception 'You started this handover — the other side has to sign for it.';
  end if;
  if not (app.is_self(h.counterparty_id) or app.is_admin()
          or (h.to_person_id is null and app.can_work_asset(h.company_id, 'it.assign'))) then
    raise exception 'Only % may sign this handover.', app.person_name(h.counterparty_id)
      using errcode = '42501';
  end if;
  select name into v_company_name from public.companies where id = h.company_id;
  select asset_tag into v_tag from public.assets where id = h.asset_id;
  v_condition := coalesce(nullif(trim(coalesce(p_condition, '')), ''), h.condition);
  v_side := app.handover_side(h, v_me);

  perform app.record_signature('asset_handover', h.id, v_me, p_sign_name,
    app.handover_capacity(v_side, v_company_name),
    app.handover_statement(v_side, v_company_name),
    p_sign_method, p_sign_image);

  -- Close whoever held it, then open the new holder. In that order: one open
  -- assignment per asset is a unique index, not a wish.
  update public.asset_assignments
    set returned_at = now(), return_condition = v_condition
    where asset_id = h.asset_id and returned_at is null;

  if h.to_person_id is null then
    perform app.set_asset_status(h.asset_id, 'available');
  else
    insert into public.asset_assignments (asset_id, person_id, issued_at, issued_by, note)
      values (h.asset_id, h.to_person_id, now(), h.started_by, h.reason);
    perform app.set_asset_status(h.asset_id, 'assigned');
    -- The books named a holder we could never match; a real one now supersedes it.
    update public.assets set holder_note = null where id = h.asset_id and holder_note is not null;
  end if;

  update public.asset_handovers
    set status = 'accepted', signed_by_counterparty_at = now(), signed_by_counterparty = v_me,
        condition = v_condition
    where id = p_handover_id;

  if h.to_person_id is null then
    -- Back in magacin. Tell the person whose name came off it, and the HR side,
    -- which routes to the company's HR inbox when one is set.
    perform app.notify(h.from_person_id, h.company_id, 'equipment.return_accepted',
      coalesce(v_tag, 'The equipment') || ' is back in magacin', '', '/me',
      'asset_handover', h.id, 'equipment.return_accepted:' || h.id);
    perform app.notify(h.started_by, h.company_id, 'equipment.return_settled',
      coalesce(v_tag, 'Equipment') || ' came back from ' || app.person_name(h.from_person_id),
      '', '/equipment', 'asset_handover', h.id, 'equipment.settled:' || h.id, true);
  else
    -- Now that they hold it, their handover form lists it.
    perform app.queue_generated_document('equipment_handover', h.to_person_id, null, 'handover:' || h.id || ':in');
    perform app.notify(h.started_by, h.company_id, 'equipment.handover_accepted',
      app.person_name(h.to_person_id) || ' signed for ' || coalesce(v_tag, 'the equipment'),
      '', '/equipment', 'asset_handover', h.id, 'equipment.accepted:' || h.id, true);
  end if;
  return jsonb_build_object('status', 'accepted');
end $function$;

CREATE OR REPLACE FUNCTION public.decline_asset_handover(p_handover_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  h public.asset_handovers;
begin
  select * into h from public.asset_handovers where id = p_handover_id for update;
  if not found then raise exception 'Handover not found.'; end if;
  if h.status <> 'awaiting' then
    raise exception 'This handover is already %.', h.status;
  end if;
  if not (app.is_self(h.counterparty_id) or app.is_admin()
          or (h.kind = 'return' and app.can_work_asset(h.company_id, 'it.assign'))) then
    raise exception 'Only %s may decline this handover.', app.person_name(h.counterparty_id)
      using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'Give the reason, so the other side knows what to do next.';
  end if;

  -- The asset never moved, so declining only closes the request.
  update public.asset_handovers
    set status = 'declined', decline_reason = trim(p_reason),
        signed_by_counterparty = v_me, signed_by_counterparty_at = now()
    where id = p_handover_id;

  perform app.notify(h.started_by, h.company_id, 'equipment.handover_declined',
    case when h.kind = 'return' then 'Your equipment return was not accepted'
         else app.person_name(v_me) || ' did not accept the equipment' end,
    trim(p_reason), '/me', 'asset_handover', h.id, 'equipment.declined:' || h.id);
  return jsonb_build_object('status', 'declined');
end $function$;

-- An admin can be the HR person an equipment return goes to.
CREATE OR REPLACE FUNCTION public.hr_people(p_company_id uuid)
 RETURNS TABLE(id uuid, full_name text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select x.id, x.full_name from (
    select p.id, p.full_name
      from public.people p
      join public.access_grants g on g.person_id = p.id and g.company_id = p_company_id
      join public.grant_capabilities gc on gc.grant_id = g.id
     where gc.capability_key in ('people.view', 'tasks.assign')
    union
    select p.id, p.full_name
      from public.platform_admins a join public.people p on p.id = a.person_id
     where p.archived_at is null
  ) x
  order by x.full_name
$function$;

-- Deciding one's own leave, compensation, payroll and promotion copy: allowed to the admin.
CREATE OR REPLACE FUNCTION public.decide_leave(p_request_id uuid, p_decision text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_r record;
  v_b record;
  v_country char(2);
  v_year int;
  v_co_used int := 0;
  v_left numeric;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception 'Unknown decision: %', p_decision;
  end if;
  select * into v_r from public.leave_requests where id = p_request_id for update;
  if not found then
    raise exception 'Leave request not found.';
  end if;
  if not app.has_capability(v_r.company_id, 'leave.approve') then
    raise exception 'Deciding leave needs leave.approve in this company.' using errcode = '42501';
  end if;
  if v_r.person_id = v_me and not app.is_admin() then
    raise exception 'You cannot decide your own leave.' using errcode = '42501';
  end if;
  if v_r.status <> 'pending' then
    raise exception 'Only a pending request can be decided.';
  end if;
  if p_decision = 'approved' and exists (select 1 from public.leave_requests x where x.person_id = v_r.person_id and x.id <> v_r.id
        and x.status = 'approved' and x.start_date <= v_r.end_date and x.end_date >= v_r.start_date) then
    raise exception 'Approved leave already covers some of those dates.';
  end if;
  if p_decision = 'rejected' then
    update public.leave_requests set status = 'rejected', decided_by = v_me, decided_at = now(),
      decision_note = nullif(trim(coalesce(p_note, '')), '') where id = p_request_id;
    return jsonb_build_object('status', 'rejected');
  end if;
  if v_r.deducts_balance then
    v_year := extract(year from v_r.start_date);
    -- Lock the balance so two approvals cannot both pass the check.
    select * into v_b from public.leave_balances
      where person_id = v_r.person_id and company_id = v_r.company_id and year = v_year for update;
    if not found then
      raise exception 'No leave balance exists for % yet; set the entitlement first.', v_year;
    end if;
    v_country := app.employment_country(v_r.employment_period_id);
    -- Carry-over first, for the days inside its window; the rest from the year.
    -- Carry-over first, limited by the window the requested dates fall in
    -- (never by today), in whole days.
    v_co_used := floor(least(
      greatest(0, v_b.carry_over_days - (select coalesce(sum(carry_over_days_used), 0) from public.leave_requests x
                 where x.person_id = v_r.person_id and x.company_id = v_r.company_id and x.status = 'approved' and x.deducts_balance
                   and extract(year from x.start_date) = v_year)),
      app.carry_over_eligible_days(v_r.start_date, v_r.end_date, v_country, v_r.company_id, v_year),
      v_r.working_days))::int;
    v_left := v_b.entitlement_days
      + (select coalesce(sum(days), 0) from public.leave_adjustments a where a.balance_id = v_b.id)
      - (select coalesce(sum(working_days - carry_over_days_used), 0) from public.leave_requests x
           where x.person_id = v_r.person_id and x.company_id = v_r.company_id and x.status = 'approved' and x.deducts_balance
             and extract(year from x.start_date) = v_year);
    if v_r.working_days - v_co_used > v_left then
      raise exception 'Not enough annual leave left: % day(s) remain, this request needs % from the year.', v_left, v_r.working_days - v_co_used;
    end if;
  end if;
  update public.leave_requests
    set status = 'approved', decided_by = v_me, decided_at = now(), carry_over_days_used = v_co_used,
        decision_note = nullif(trim(coalesce(p_note, '')), '')
    where id = p_request_id;
  return jsonb_build_object('status', 'approved', 'carry_over_days_used', v_co_used);
end $function$;

CREATE OR REPLACE FUNCTION public.decide_compensation(p_record_id uuid, p_decision text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_record record;
  v_period record;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_record from public.compensation_records where id = p_record_id for update;
  if not found then
    raise exception 'Compensation record not found.';
  end if;
  select * into v_period from public.employment_periods where id = v_record.employment_period_id;
  if not app.has_capability(v_period.company_id, 'salary.approve') then
    raise exception 'Deciding compensation requires salary.approve in this company.' using errcode = '42501';
  end if;
  if v_record.status <> 'proposed' then
    raise exception 'This proposal has already been decided.';
  end if;
  if v_record.proposed_by is not distinct from v_me and not app.is_admin() then
    raise exception 'The person who proposed a change cannot approve it.' using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception 'Unknown decision: %', p_decision;
  end if;

  if p_decision = 'rejected' then
    update public.compensation_records
      set status = 'rejected', approved_by = v_me,
          note = case when nullif(trim(coalesce(p_note, '')), '') is null then note
                      else concat_ws(' — ', note, trim(p_note)) end
      where id = p_record_id;
    return jsonb_build_object('status', 'rejected');
  end if;
  -- A proposal left open across a departure can be rejected, never approved.
  if v_period.status = 'former' then
    raise exception 'This employment has ended; the proposal can only be rejected.';
  end if;
  if v_period.end_date is not null and v_record.effective_date > v_period.end_date then
    raise exception 'The effective date (%) is after the employment ends (%); reject and propose again.',
      v_record.effective_date, v_period.end_date;
  end if;
  -- Only the RPC creates approved records and it keeps the newest effective
  -- date last; anything else (a later record written outside it) is refused
  -- rather than left overlapping.
  if exists (select 1 from public.compensation_records
             where employment_period_id = v_record.employment_period_id
               and status = 'approved' and effective_date >= v_record.effective_date) then
    raise exception 'An approved record already starts on or after %.', v_record.effective_date;
  end if;

  -- The record in force stays approved and keeps paying until the day before
  -- the new one starts; only its end date changes.
  update public.compensation_records
    set end_date = v_record.effective_date - 1
    where employment_period_id = v_record.employment_period_id
      and status = 'approved'
      and (end_date is null or end_date >= v_record.effective_date);
  update public.compensation_records
    set status = 'approved', approved_by = v_me,
        note = case when nullif(trim(coalesce(p_note, '')), '') is null then note
                    else concat_ws(' — ', note, trim(p_note)) end
    where id = p_record_id;
  return jsonb_build_object('status', 'approved');
end $function$;

CREATE OR REPLACE FUNCTION public.approve_payroll_period(p_period_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_period record;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_period from public.payroll_periods where id = p_period_id for update;
  if not found then
    raise exception 'Payroll period not found.';
  end if;
  if not app.has_capability(v_period.company_id, 'payroll.approve') then
    raise exception 'Approving payroll needs payroll.approve in this company.' using errcode = '42501';
  end if;
  if v_period.status <> 'in_review' then
    raise exception 'Only a prepared period can be approved.';
  end if;
  if v_period.reopened_at is not null then
    raise exception 'This period was reopened and its bonuses went back to pending; prepare it again first.';
  end if;
  if v_period.prepared_by is not distinct from v_me and not app.is_admin() then
    raise exception 'The person who prepared a period cannot approve it.' using errcode = '42501';
  end if;
  perform set_config('app.payroll_transition', 'on', true);
  update public.payroll_periods set status = 'approved', approved_by = v_me where id = p_period_id;
  perform set_config('app.payroll_transition', 'off', true);
  return jsonb_build_object('status', 'approved');
end $function$;

CREATE OR REPLACE FUNCTION public.advance_promotion(p_promotion_id uuid, p_to_status text, p_copy text DEFAULT NULL::text, p_publication_url text DEFAULT NULL::text, p_brief jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_promo record;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;

  select * into v_promo from public.promotions where id = p_promotion_id for update;
  if not found then
    raise exception 'Promotion not found.';
  end if;
  if v_promo.status = 'published' or (v_promo.status = 'cancelled' and p_to_status <> 'requested') then
    raise exception 'This promotion is already %.', replace(v_promo.status, '_', ' ');
  end if;

  case p_to_status
    when 'draft' then
      if v_promo.status not in ('requested', 'changes_requested', 'draft') then
        raise exception 'A draft can only follow a request or a change request.';
      end if;
      if not app.has_capability(v_promo.company_id, 'marketing.draft') then
        raise exception 'Drafting requires marketing.draft in this company.' using errcode = '42501';
      end if;
      if p_copy is null or length(trim(p_copy)) = 0 then
        raise exception 'Write the copy before saving a draft.';
      end if;
      update public.promotions
        set status = 'draft', copy = p_copy, drafted_by = v_me
        where id = p_promotion_id;

    when 'in_review' then
      if v_promo.status <> 'draft' then
        raise exception 'Only a draft can be submitted for review.';
      end if;
      if not app.has_capability(v_promo.company_id, 'marketing.draft') then
        raise exception 'Submitting for review requires marketing.draft in this company.'
          using errcode = '42501';
      end if;
      -- Rewriting the copy on submit makes the submitter the drafter, so the
      -- separation of duties below cannot be sidestepped.
      update public.promotions
        set status = 'in_review',
            copy = coalesce(nullif(trim(p_copy), ''), copy),
            drafted_by = case
              when nullif(trim(p_copy), '') is not null and p_copy is distinct from copy then v_me
              else drafted_by end
        where id = p_promotion_id;

    when 'approved', 'changes_requested' then
      if v_promo.status <> 'in_review' then
        raise exception 'Only content in review can be approved or sent back.';
      end if;
      if not app.has_capability(v_promo.company_id, 'marketing.approve') then
        raise exception 'Reviewing requires marketing.approve in this company.' using errcode = '42501';
      end if;
      if v_promo.drafted_by is not distinct from v_me and not app.is_admin() then
        raise exception 'The person who drafted the content cannot review it.' using errcode = '42501';
      end if;
      update public.promotions
        set status = p_to_status, reviewed_by = v_me
        where id = p_promotion_id;

    when 'published' then
      if v_promo.status <> 'approved' then
        raise exception 'Only approved content can be published.';
      end if;
      if not app.has_capability(v_promo.company_id, 'marketing.publish') then
        raise exception 'Publishing requires marketing.publish in this company.' using errcode = '42501';
      end if;
      if p_publication_url is null or p_publication_url !~ '^https?://' then
        raise exception 'Record the published post''s URL (https://…).';
      end if;
      update public.promotions
        set status = 'published', publication_url = p_publication_url, published_by = v_me
        where id = p_promotion_id;

    when 'cancelled' then
      if not app.has_capability(v_promo.company_id, 'jobs.edit') then
        raise exception 'Cancelling a promotion requires jobs.edit in this company.'
          using errcode = '42501';
      end if;
      update public.promotions set status = 'cancelled' where id = p_promotion_id;

    when 'requested' then
      if v_promo.status <> 'cancelled' then
        raise exception 'Only a cancelled promotion can be requested again.';
      end if;
      if not app.has_capability(v_promo.company_id, 'jobs.edit') then
        raise exception 'Requesting a promotion requires jobs.edit in this company.'
          using errcode = '42501';
      end if;
      update public.promotions
        set status = 'requested', brief = coalesce(p_brief, brief), copy = null,
            drafted_by = null, reviewed_by = null, published_by = null,
            publication_url = null, requested_by = v_me
        where id = p_promotion_id;

    else
      raise exception 'Unknown promotion status: %', p_to_status;
  end case;

  return jsonb_build_object('status', p_to_status);
end $function$;

-- Personal tasks: the admin sees and edits everyone's.
CREATE OR REPLACE FUNCTION app.may_edit_task(p_task uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select app.is_admin() or exists (
    select 1 from public.tasks t
     where t.id = p_task
       and (t.person_id = app.current_person_id() or t.created_by = app.current_person_id()))
$function$;

CREATE OR REPLACE FUNCTION app.on_task(p_task uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select app.is_admin() or exists (
      select 1 from public.tasks t
       where t.id = p_task
         and (t.person_id = app.current_person_id() or t.created_by = app.current_person_id()))
    or exists (
      select 1 from public.task_people tp
       where tp.task_id = p_task and tp.person_id = app.current_person_id())
$function$;

-- Scorecards: the admin may edit any, and is never blinded as a panelist.
drop policy if exists "upd" on public.scorecards;
create policy "upd" on public.scorecards for update to authenticated
  using (author_id = app.current_person_id() or app.is_admin())
  with check (author_id = app.current_person_id() or app.is_admin());
drop policy if exists "sel" on public.scorecards;
create policy "sel" on public.scorecards for select to authenticated
  using (author_id = app.current_person_id() or app.is_admin()
         or (app.has_capability(company_id, 'candidates.view')
             and (not app.is_on_panel(interview_id) or app.has_scored(interview_id))));

commit;
