-- 0135: HR's review of v2.2, the rest (26 Nov).
--
--   * One pipeline: the Short and Technical role templates go. Every job runs
--     the full pipeline; the optional stages stay optional.
--   * "Rejected at offer" goes: an offer is never rejected, only declined.
--   * Reject reasons Salary and Team fit go (archived; nothing used them).
--   * Nobody is told of a stage change, and the Hiring Manager is not told
--     when a candidate reaches the offer: they follow the board.
--   * An answered offer tells its author (the Recruiter) only.
--   * "No reply yet" goes to the job's Recruiters, else to the owner, else
--     the company's HR contact.
--   * Whoever may request a hire may type its location (a new place becomes
--     one of the company's locations).

begin;

delete from public.pipeline_templates
 where company_id is null and name in ('Short: no test, no final interview', 'Technical role: no HR interview');

update public.application_sub_statuses set archived_at = now()
 where key = 'rejected_at_offer' and archived_at is null;

update public.rejection_reasons set archived_at = now()
 where key in ('salary', 'culture') and archived_at is null;

drop trigger t9_notify_stage on public.applications;
drop trigger t9_notify_hm_offer on public.applications;

-- An answered offer tells its author; only an offer with no author falls back to the approvers.
CREATE OR REPLACE FUNCTION public.answer_offer_by_token(p_token text, p_answer text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_offer public.offers;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
  v_title text;
  v_to uuid;
begin
  if p_answer not in ('accepted', 'declined') then
    raise exception 'Accept or decline the offer.' using errcode = '22023';
  end if;
  select * into v_offer from public.offers
   where p_token is not null and length(p_token) = 64 and candidate_token = p_token for update;
  if not found then
    raise exception 'This offer link is not valid.' using errcode = 'P0002';
  end if;
  if v_offer.status <> 'extended' then
    raise exception 'This offer has already been answered or withdrawn.' using errcode = '22023';
  end if;
  if v_offer.expires_on is not null and v_offer.expires_on < current_date then
    raise exception 'This offer expired on %. Please contact us.', to_char(v_offer.expires_on, 'DD Mon YYYY') using errcode = '22023';
  end if;
  if p_answer = 'declined' and v_reason is null then
    raise exception 'Tell us why you are declining — it helps us.' using errcode = '22023';
  end if;
  if length(coalesce(v_reason, '')) > 2000 then
    raise exception 'Keep the reason to 2,000 characters or fewer.' using errcode = '22023';
  end if;
  update public.offers
     set status = p_answer, answered_by_candidate_at = now(),
         accepted_at = case when p_answer = 'accepted' then now() else accepted_at end,
         decline_reason = case when p_answer = 'declined' then v_reason else decline_reason end
   where id = v_offer.id;
  update public.approval_tasks set status = 'superseded'
   where subject_type = 'offer' and subject_id = v_offer.id and status = 'open';

  select c.full_name || coalesce(' · ' || j.title, '') into v_title
    from public.applications a join public.candidates c on c.id = a.candidate_id
    left join public.jobs j on j.id = a.job_id where a.id = v_offer.application_id;
  for v_to in
    select x from (select v_offer.created_by as x
                   union select h from app.approvers_or_contacts(v_offer.company_id, 'offer.approve') h
                    where v_offer.created_by is null) s
     where x is not null
  loop
    perform app.notify(v_to, v_offer.company_id, 'offer.answered',
      case when p_answer = 'accepted' then 'Offer accepted: ' else 'Offer declined: ' end || coalesce(v_title, 'candidate'),
      case when p_answer = 'accepted'
           then 'Confirm the hire. Add the signed contract to the offer when you have it.'
           else 'Reason: ' || v_reason || ' · consider the next-ranked candidate.' end,
      '/hiring/applications/' || v_offer.application_id, 'offer', v_offer.id,
      'offer.answered:' || v_offer.id, true);
  end loop;
  return jsonb_build_object('status', p_answer);
end $function$;

-- Whoever may request a hire may type its location.
CREATE OR REPLACE FUNCTION public.ensure_location(p_company_id uuid, p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text := regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g');
  v_id uuid;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if not (app.has_capability(p_company_id, 'employment.edit') or app.has_capability(p_company_id, 'candidates.review')
          or app.has_capability(p_company_id, 'jobs.request')) then
    raise exception 'You need "Edit employment information" in this company.' using errcode = '42501';
  end if;
  if length(v_name) < 2 or length(v_name) > 80 then
    raise exception 'Type where they work, e.g. Skopje, Struga or Vilnius, Lithuania.' using errcode = '22023';
  end if;
  select id into v_id from public.locations
   where archived_at is null and (company_id = p_company_id or company_id is null)
     and lower(name) = lower(v_name)
   order by (company_id is null), name
   limit 1;
  if v_id is null then
    insert into public.locations (company_id, name) values (p_company_id, v_name)
    on conflict (company_id, name) do update set archived_at = null
    returning id into v_id;
  end if;
  return v_id;
end $function$;

-- No reply yet: the job's Recruiters, else the owner, else the HR contact.
CREATE OR REPLACE FUNCTION public.run_hiring_clocks()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v record;
  v_offers int := 0;
  v_first int := 0;
  v_feedback int := 0;
  v_holds int := 0;
  v_overdue int := 0;
  v_to uuid;
begin
  -- 6.4 / 8.7: offers waiting on the candidate.
  for v in
    select o.id, o.company_id, o.expires_on, o.created_by, a.id as application_id,
           c.full_name, j.title, (o.expires_on < current_date) as expired
      from public.offers o
      join public.applications a on a.id = o.application_id
      join public.candidates c on c.id = a.candidate_id
      left join public.jobs j on j.id = a.job_id
     where o.status = 'extended' and o.expires_on is not null
       and o.expires_on - app.hiring_setting(o.company_id, 'offer_warn_days') <= current_date
  loop
    if not v.expired and v.created_by is not null then
      perform app.queue_offer_email(v.id, 'offer_reminder');
    end if;
    if v.created_by is not null then
      perform app.notify(v.created_by, v.company_id,
        case when v.expired then 'offer.expired' else 'offer.expiring' end,
        case when v.expired then 'Offer expired: ' else 'Offer expires soon: ' end || coalesce(v.full_name, 'Candidate'),
        coalesce(v.title, 'Role') || ' · ' || case when v.expired then 'expired ' else 'expires ' end
          || to_char(v.expires_on, 'DD Mon YYYY') || ' · no answer recorded',
        '/hiring/applications/' || v.application_id, 'offer', v.id,
        case when v.expired then 'offer.expired:' else 'offer.expiring:' end || v.id || ':' || v.expires_on);
    end if;
    v_offers := v_offers + 1;
  end loop;

  -- 8.5: first response.
  for v in
    select a.id, a.company_id, a.job_id, a.owner_id, a.received_at, c.full_name, j.title, co.hr_contact_person_id
      from public.applications a
      join public.candidates c on c.id = a.candidate_id
      join public.companies co on co.id = a.company_id
      left join public.jobs j on j.id = a.job_id
     where a.source_key = 'careers_page'
       and a.provider_ref is null
       and a.stage_key = 'screening' and a.sub_status_key in ('applied', 'sourced')
       and a.in_play and a.closed_at is null
       and a.received_at < now() - make_interval(days => app.hiring_setting(a.company_id, 'first_response_days'))
       and a.received_at > now() - interval '30 days'
  loop
    for v_to in
      select distinct x from (
        select jt.person_id as x from public.job_team jt where jt.job_id = v.job_id and jt.role = 'recruiter'
        union all
        select coalesce(v.owner_id, v.hr_contact_person_id)
         where not exists (select 1 from public.job_team jt where jt.job_id = v.job_id and jt.role = 'recruiter')
      ) s where x is not null
    loop
      perform app.notify(v_to, v.company_id, 'application.first_response',
        'No reply yet: ' || coalesce(v.full_name, 'Candidate'),
        coalesce(v.title, 'Role') || ' · applied ' || to_char(v.received_at, 'DD Mon') || ' · nobody has reached out',
        '/hiring/applications/' || v.id, 'application', v.id,
        'application.first_response:' || v.id);
    end loop;
    v_first := v_first + 1;
  end loop;

  -- 8.6: interview feedback.
  for v in
    select i.id, i.company_id, i.application_id, p.person_id, c.full_name, j.title, j.hiring_manager_id,
           i.scheduled_at + make_interval(mins => i.duration_minutes) as ended_at
      from public.interviews i
      join public.interview_panel p on p.interview_id = i.id
      join public.applications a on a.id = i.application_id
      join public.candidates c on c.id = a.candidate_id
      left join public.jobs j on j.id = a.job_id
     where i.status <> 'cancelled' and i.provider is null
       and i.scheduled_at + make_interval(mins => i.duration_minutes)
           < now() - make_interval(hours => app.hiring_setting(i.company_id, 'feedback_remind_hours'))
       and i.scheduled_at > now() - interval '30 days'
       and not exists (select 1 from public.scorecards s where s.interview_id = i.id and s.author_id = p.person_id)
  loop
    perform app.notify(v.person_id, v.company_id, 'interview.feedback_due',
      'Scorecard due: ' || coalesce(v.full_name, 'candidate'),
      coalesce(v.title, 'Role') || ' · the interview ended ' || to_char(v.ended_at, 'DD Mon HH24:MI'),
      '/hiring/applications/' || v.application_id, 'interview', v.id,
      'interview.feedback_due:' || v.id || ':' || v.person_id);
    if v.ended_at < now() - make_interval(hours => app.hiring_setting(v.company_id, 'feedback_escalate_hours'))
       and v.hiring_manager_id is not null and v.hiring_manager_id <> v.person_id then
      perform app.notify(v.hiring_manager_id, v.company_id, 'interview.feedback_missing',
        'Feedback missing: ' || coalesce(v.full_name, 'candidate'),
        app.person_name(v.person_id) || ' has not scored the interview of ' || to_char(v.ended_at, 'DD Mon'),
        '/hiring/applications/' || v.application_id, 'interview', v.id,
        'interview.feedback_missing:' || v.id || ':' || v.person_id);
    end if;
    v_feedback := v_feedback + 1;
  end loop;

  -- 8.1: a request on hold comes up for review.
  for v in
    select r.id, r.company_id, r.title, r.requested_by, r.hold_review_on, co.hr_contact_person_id
      from public.hiring_requests r join public.companies co on co.id = r.company_id
     where r.status = 'on_hold' and r.hold_review_on is not null and r.hold_review_on <= current_date
  loop
    for v_to in select x from (select v.requested_by as x union select v.hr_contact_person_id) s where x is not null loop
      perform app.notify(v_to, v.company_id, 'hiring.review_hold', 'Review the hold: ' || v.title,
        'On hold since before ' || to_char(v.hold_review_on, 'DD Mon YYYY') || ' · resume or cancel it',
        '/hiring', 'hiring_request', v.id, 'hiring.review_hold:' || v.id || ':' || v.hold_review_on);
    end loop;
    v_holds := v_holds + 1;
  end loop;

  -- 10.8: approval steps waiting too long.
  for v in
    select t as task, t.id, t.company_id, t.label, t.position, t.approver_id, t.capability,
           coalesce((select max(p.acted_at) from public.approval_tasks p
                      where p.subject_type = t.subject_type and p.subject_id = t.subject_id
                        and p.round = t.round and p.position < t.position), t.created_at) as waiting_since,
           co.hr_contact_person_id
      from public.approval_tasks t join public.companies co on co.id = t.company_id
     where t.status = 'open' and t.id = (app.current_task(t.subject_type, t.subject_id)).id
  loop
    if v.waiting_since < now() - make_interval(days => app.hiring_setting(v.company_id, 'approval_overdue_days')) then
      for v_to in
        select x from (select v.approver_id as x where v.approver_id is not null
                       union select h from app.approvers_or_contacts(v.company_id, v.capability) h where v.capability is not null) s
         where x is not null
      loop
        perform app.notify(v_to, v.company_id, 'approval.overdue',
          'Still waiting for your approval: ' || coalesce(app.task_subject_title(v.task), 'approval'),
          v.label || ' · waiting since ' || to_char(v.waiting_since, 'DD Mon'), '/hiring?tab=approvals',
          'approval_task', v.id, 'approval.overdue:' || v.id, true);
      end loop;
      v_overdue := v_overdue + 1;
    end if;
    if v.waiting_since < now() - make_interval(days => app.hiring_setting(v.company_id, 'approval_escalate_days'))
       and v.hr_contact_person_id is not null then
      perform app.notify(v.hr_contact_person_id, v.company_id, 'approval.escalated',
        'Approval stuck: ' || coalesce(app.task_subject_title(v.task), 'approval'),
        v.label || ' · step ' || v.position || ' · waiting since ' || to_char(v.waiting_since, 'DD Mon'),
        '/hiring?tab=approvals', 'approval_task', v.id, 'approval.escalated:' || v.id, true);
    end if;
  end loop;

  return jsonb_build_object('offers', v_offers, 'first_response', v_first, 'feedback', v_feedback,
                            'holds', v_holds, 'overdue_approvals', v_overdue);
end $function$;

commit;
