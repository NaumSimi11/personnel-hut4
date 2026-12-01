-- 0140 — a candidate's close is on the record, and can be undone (1 Dec).
--
-- 1. "Candidate declined" on the offer card changed only the offer; the
--    application stayed at "Offer made", in play, so the job's Candidates tab
--    and the talent pool never showed the decline. advance_offer now closes
--    the application as Offer declined, and applications already stuck that
--    way are moved.
-- 2. A rejected or withdrawn application no longer leaves a live offer (or
--    its open approval) behind: the offer is withdrawn with it.
-- 3. reopen_application returns a rejected or withdrawn candidate to the step
--    before the close (a mistake, a change of heart), through
--    set_application_status, so every guard and the history apply.

begin;

create or replace function public.advance_offer(p_offer_id uuid, p_to_status text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_offer record;
  v_band jsonb;
  v_task public.approval_tasks;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_offer from public.offers where id = p_offer_id for update;
  if not found then
    raise exception 'Offer not found.';
  end if;
  if v_offer.status in ('accepted', 'declined', 'withdrawn') then
    raise exception 'This offer is already %.', v_offer.status;
  end if;

  case p_to_status
    when 'in_approval' then
      if v_offer.status <> 'draft' then
        raise exception 'Only a draft offer can be submitted for approval.';
      end if;
      if not app.has_capability(v_offer.company_id, 'candidates.review') then
        raise exception 'Submitting an offer requires candidates.review in this company.' using errcode = '42501';
      end if;
      v_band := app.offer_band(p_offer_id);
      update public.offers set status = 'in_approval', in_band = (v_band->>'in_band')::boolean,
             band_note = v_band->>'note', returned_reason = null
       where id = p_offer_id;
      perform app.start_approval('offer', p_offer_id, v_offer.company_id,
        case when (v_band->>'in_band')::boolean then 'offer_in_band' else 'offer_out_of_band' end, true);

    when 'approved' then
      if v_offer.status <> 'in_approval' then
        raise exception 'Only an offer in approval can be approved.';
      end if;
      v_task := app.current_task('offer', p_offer_id);
      if v_task.id is null then
        raise exception 'This offer has no approval step waiting.' using errcode = '22023';
      end if;
      perform app.decide_task(v_task.id, 'approved', p_reason);

    when 'draft' then
      if v_offer.status <> 'in_approval' then
        raise exception 'Only an offer in approval can be sent back to draft.';
      end if;
      v_task := app.current_task('offer', p_offer_id);
      if v_task.id is null then
        raise exception 'This offer has no approval step waiting.' using errcode = '22023';
      end if;
      perform app.decide_task(v_task.id, 'rejected', coalesce(nullif(trim(coalesce(p_reason, '')), ''), 'Sent back to draft'));

    when 'extended' then
      if v_offer.status <> 'approved' then
        raise exception 'Only an approved offer can be extended to the candidate.';
      end if;
      if not app.has_capability(v_offer.company_id, 'candidates.review') then
        raise exception 'Extending an offer requires candidates.review in this company.' using errcode = '42501';
      end if;
      update public.offers set status = 'extended', extended_at = now() where id = p_offer_id;

    when 'accepted', 'declined' then
      if v_offer.status <> 'extended' then
        raise exception 'Only an extended offer can be accepted or declined.';
      end if;
      if not app.has_capability(v_offer.company_id, 'candidates.review') then
        raise exception 'Recording the candidate''s answer requires candidates.review in this company.'
          using errcode = '42501';
      end if;
      if p_to_status = 'declined' and (p_reason is null or length(trim(p_reason)) = 0) then
        raise exception 'Record why the candidate declined.';
      end if;
      update public.offers
        set status = p_to_status,
            accepted_at = case when p_to_status = 'accepted' then now() else accepted_at end,
            decline_reason = case when p_to_status = 'declined' then trim(p_reason) else decline_reason end
        where id = p_offer_id;
      -- 0140: the decline closes the application too, so the job's Candidates
      -- tab and the talent pool say "Offer declined", with the reason in its history.
      if p_to_status = 'declined' then
        perform public.set_application_status(array[a.id], 'offer_declined', trim(p_reason))
           from public.applications a
          where a.id = v_offer.application_id and a.in_play and a.stage_key = 'offer';
      end if;

    when 'withdrawn' then
      if not app.has_capability(v_offer.company_id, 'candidates.review') then
        raise exception 'Withdrawing an offer requires candidates.review in this company.' using errcode = '42501';
      end if;
      update public.offers set status = 'withdrawn', decline_reason = nullif(trim(coalesce(p_reason, '')), '')
        where id = p_offer_id;
      update public.approval_tasks set status = 'superseded'
       where subject_type = 'offer' and subject_id = p_offer_id and status = 'open';

    else
      raise exception 'Unknown offer status: %', p_to_status;
  end case;

  return jsonb_build_object('status', (select status from public.offers where id = p_offer_id));
end $function$;

-- 2. A closed application takes its live offer with it. Hired (the accepted
-- offer) and a job's closure (closed_at) are not this.
create or replace function app.retire_live_offers() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.in_play and not new.in_play and new.closed_at is null and new.stage_key <> 'hired' then
    update public.approval_tasks t set status = 'superseded'
      from public.offers o
     where t.subject_type = 'offer' and t.subject_id = o.id and t.status = 'open'
       and o.application_id = new.id and o.status in ('draft', 'in_approval', 'approved', 'extended');
    update public.offers
       set status = 'withdrawn', decline_reason = coalesce(decline_reason, 'The application was closed.')
     where application_id = new.id and status in ('draft', 'in_approval', 'approved', 'extended');
  end if;
  return new;
end $$;

drop trigger if exists t5_retire_live_offers on public.applications;
-- in_play is derived in a BEFORE trigger (0095), never named in an UPDATE: hence WHEN, not "of in_play".
create trigger t5_retire_live_offers after update on public.applications
  for each row when (old.in_play and not new.in_play) execute function app.retire_live_offers();

-- 3. Back to the step before the close.
create or replace function public.reopen_application(p_application_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_app record;
  v_prev text;
  v_label text;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select a.id, a.company_id, a.in_play, a.sub_status_key, s.outcome into v_app
    from public.applications a
    left join public.application_sub_statuses s on s.key = a.sub_status_key
   where a.id = p_application_id;
  if not found then
    raise exception 'That application no longer exists.' using errcode = '22023';
  end if;
  if not app.has_capability(v_app.company_id, 'candidates.review') then
    raise exception 'You need "Record interview feedback" in this company to reopen a candidate.' using errcode = '42501';
  end if;
  if v_app.in_play or coalesce(v_app.outcome, '') not in ('rejected', 'withdrew') then
    raise exception 'Only a rejected or withdrawn candidate can be reopened.' using errcode = '22023';
  end if;
  select e.from_sub_status_key, s.label into v_prev, v_label
    from public.application_events e
    join public.application_sub_statuses s on s.key = e.from_sub_status_key and s.outcome = 'open' and s.archived_at is null
   where e.application_id = v_app.id and e.to_sub_status_key = v_app.sub_status_key
   order by e.created_at desc
   limit 1;
  if v_prev is null then
    raise exception 'There is no earlier step to return to. Set a status instead.' using errcode = '22023';
  end if;
  perform public.set_application_status(array[v_app.id], v_prev, 'Reopened: back to ' || v_label || '.');
  update public.applications set rejected_reason = null, withdrawn_reason = null, reason_code = null where id = v_app.id;
  return jsonb_build_object('sub_status_key', v_prev, 'label', v_label);
end $$;

grant execute on function public.reopen_application(uuid) to authenticated;

-- 1b. Applications already left at an offer stage after their offer was
-- declined (no live offer since): closed as Offer declined, as the card now does.
with stuck as (
  select a.id, a.stage_key, a.sub_status_key,
         (select o.decline_reason from public.offers o where o.application_id = a.id and o.status = 'declined'
           order by o.updated_at desc limit 1) as reason
    from public.applications a
   where a.in_play and a.stage_key = 'offer'
     and exists (select 1 from public.offers o where o.application_id = a.id and o.status = 'declined')
     and not exists (select 1 from public.offers o where o.application_id = a.id
                      and o.status in ('draft', 'in_approval', 'approved', 'extended', 'accepted'))
), logged as (
  insert into public.application_events
    (application_id, kind, body, from_stage_key, to_stage_key, from_sub_status_key, to_sub_status_key)
  select id, 'status_change', reason, stage_key, 'offer', sub_status_key, 'offer_declined' from stuck
)
update public.applications a
   set sub_status_key = 'offer_declined', withdrawn_reason = 'Offer declined'
  from stuck where a.id = stuck.id;

commit;
