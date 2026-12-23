-- 0151 — an offer the candidate already agreed to (16 Dec, HR: "we need to be
-- able to confirm the offer by ourselves").
--
-- An approved offer could only be accepted after "Send offer", which emails
-- the candidate. When the offer was agreed in person or by phone, HR now
-- records it straight from Approved: the offer becomes accepted and nothing
-- is emailed (the email trigger fires only on the move to 'extended').
-- Declining still needs a sent offer; an approved one is withdrawn instead.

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
      if not app.has_capability(v_offer.company_id, 'candidates.review') then
        raise exception 'Recording the candidate''s answer requires candidates.review in this company.'
          using errcode = '42501';
      end if;
      -- 0151: an approved offer the candidate already agreed to (in person, by
      -- phone) is accepted without being sent, so no email goes out.
      if p_to_status = 'accepted' and v_offer.status not in ('approved', 'extended') then
        raise exception 'Only an approved or sent offer can be accepted.';
      end if;
      if p_to_status = 'declined' and v_offer.status <> 'extended' then
        raise exception 'Only a sent offer can be declined. To stop an approved one, withdraw it.';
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

commit;
