-- Run after smoke.sql on the disposable local database only.
-- 0140: a candidate's close is recorded on the application, and can be undone.
--   1. "Candidate declined" on an extended offer closes the application as Offer declined.
--   2. Rejecting or withdrawing an application retires its live offer and the offer's open approval.
--   3. reopen_application returns a closed candidate to the step before the close.
--   Ada (…04): platform admin. Omar (…03): no grants in B.
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000002a1', '10000000-0000-0000-0000-00000000000b', 'Reopen test job', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000002a1', 'Declines A'),
  ('80000000-0000-0000-0000-0000000002a2', 'Rejected B'),
  ('80000000-0000-0000-0000-0000000002a3', 'Fresh C');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-0000000002a1', '70000000-0000-0000-0000-0000000002a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000002a1', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-0000000002a2', '70000000-0000-0000-0000-0000000002a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000002a2', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-0000000002a3', '70000000-0000-0000-0000-0000000002a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000002a3', 'screening', 'sourced');
insert into public.offers (id, application_id, company_id, status) values
  ('a0000000-0000-0000-0000-0000000002a1', '90000000-0000-0000-0000-0000000002a1', '10000000-0000-0000-0000-00000000000b', 'extended'),
  ('a0000000-0000-0000-0000-0000000002a2', '90000000-0000-0000-0000-0000000002a2', '10000000-0000-0000-0000-00000000000b', 'in_approval');
insert into public.approval_tasks (id, company_id, subject_type, subject_id, round, position, label, status) values
  ('c0000000-0000-0000-0000-0000000002a2', '10000000-0000-0000-0000-00000000000b', 'offer',
   'a0000000-0000-0000-0000-0000000002a2', 1, 1, 'Reopen step', 'open');
-- How the candidates got to Offer made (the step Reopen returns to).
insert into public.application_events (application_id, kind, from_stage_key, to_stage_key, from_sub_status_key, to_sub_status_key, created_at) values
  ('90000000-0000-0000-0000-0000000002a1', 'stage_change', 'interview', 'offer', 'interview_hr', 'offer_made', now() - interval '2 days'),
  ('90000000-0000-0000-0000-0000000002a2', 'stage_change', 'interview', 'offer', 'interview_hr', 'offer_made', now() - interval '2 days');

set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- 1. The candidate declines: the application says so.
select public.advance_offer('a0000000-0000-0000-0000-0000000002a1', 'declined', 'Took another job.');
do $$
declare v record;
begin
  select a.sub_status_key, a.in_play, a.stage_key into v from public.applications a where a.id = '90000000-0000-0000-0000-0000000002a1';
  if v.sub_status_key is distinct from 'offer_declined' or v.in_play then
    raise exception 'FAIL: a declined offer left the application at % (in play %)', v.sub_status_key, v.in_play;
  end if;
  if not exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-0000000002a1'
                  and to_sub_status_key = 'offer_declined' and body = 'Took another job.') then
    raise exception 'FAIL: the decline is not in the history with its reason';
  end if;
end $$;

-- 2. Rejected while an offer waits for approval: the offer and its step are retired.
select public.set_application_status(array['90000000-0000-0000-0000-0000000002a2']::uuid[], 'withdrawn_offer', 'Moved abroad.');
do $$ begin
  if (select status from public.offers where id = 'a0000000-0000-0000-0000-0000000002a2') <> 'withdrawn' then
    raise exception 'FAIL: the live offer outlived its closed application';
  end if;
  if (select status from public.approval_tasks where id = 'c0000000-0000-0000-0000-0000000002a2') <> 'superseded' then
    raise exception 'FAIL: the offer''s approval still waits';
  end if;
end $$;

-- 3. Reopen: back to the step before the close, the close's reason cleared.
do $$
declare r jsonb; v record;
begin
  r := public.reopen_application('90000000-0000-0000-0000-0000000002a1');
  select a.sub_status_key, a.in_play, a.stage_key, a.withdrawn_reason into v
    from public.applications a where a.id = '90000000-0000-0000-0000-0000000002a1';
  if v.sub_status_key is distinct from 'offer_made' or not v.in_play or v.stage_key <> 'offer' or v.withdrawn_reason is not null then
    raise exception 'FAIL: reopen left %/% in play % reason %', v.stage_key, v.sub_status_key, v.in_play, v.withdrawn_reason;
  end if;
  if r->>'label' is distinct from 'Offer made' then
    raise exception 'FAIL: reopen answered %', r;
  end if;
end $$;

-- Only a closed candidate reopens; one with no earlier step says so.
do $$ begin
  begin
    perform public.reopen_application('90000000-0000-0000-0000-0000000002a1');
    raise exception 'FAIL: an open candidate was reopened';
  exception when others then
    if sqlerrm <> 'Only a rejected or withdrawn candidate can be reopened.' then raise; end if;
  end;
end $$;
select public.set_application_status(array['90000000-0000-0000-0000-0000000002a3']::uuid[], 'not_interested', null);
reset role;
delete from public.application_events where application_id = '90000000-0000-0000-0000-0000000002a3';
set role authenticated;
do $$ begin
  begin
    perform public.reopen_application('90000000-0000-0000-0000-0000000002a3');
    raise exception 'FAIL: reopened with no earlier step';
  exception when others then
    if sqlerrm <> 'There is no earlier step to return to. Set a status instead.' then raise; end if;
  end;
end $$;

-- Someone without candidates.review may not reopen.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  begin
    perform public.reopen_application('90000000-0000-0000-0000-0000000002a2');
    raise exception 'FAIL: reopened without candidates.review';
  exception when insufficient_privilege then null;
  end;
end $$;
rollback;

\echo 'close-and-reopen: ok'
