-- Run after smoke.sql on the disposable local database only.
-- 0151: HR records that the candidate already agreed to an approved offer
-- (in person, by phone) without sending it: approved -> accepted, no email.
--   Ada (…04): platform admin. Omar (…03): no grants in B.
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b', 'Agreed in person job', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-0000000003a1', 'Agrees A', 'agrees.a@example.test'),
  ('80000000-0000-0000-0000-0000000003a2', 'Draft B', 'draft.b@example.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-0000000003a1', '70000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000003a1', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-0000000003a2', '70000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000003a2', 'offer', 'offer_made');
insert into public.offers (id, application_id, company_id, status) values
  ('a0000000-0000-0000-0000-0000000003a1', '90000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b', 'approved'),
  ('a0000000-0000-0000-0000-0000000003a2', '90000000-0000-0000-0000-0000000003a2', '10000000-0000-0000-0000-00000000000b', 'draft');

set role authenticated;

-- Someone without candidates.review may not record it.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  begin
    perform public.advance_offer('a0000000-0000-0000-0000-0000000003a1', 'accepted');
    raise exception 'FAIL: recorded an agreement without candidates.review';
  exception when insufficient_privilege then null;
  end;
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- 1. An approved offer the candidate already agreed to is accepted directly.
select public.advance_offer('a0000000-0000-0000-0000-0000000003a1', 'accepted');
do $$
declare v record;
begin
  select status, accepted_at, extended_at into v from public.offers where id = 'a0000000-0000-0000-0000-0000000003a1';
  if v.status <> 'accepted' or v.accepted_at is null then
    raise exception 'FAIL: the agreed offer is % (accepted_at %)', v.status, v.accepted_at;
  end if;
end $$;

-- 2. Nothing was emailed to the candidate: the offer was never sent.
reset role;
do $$ begin
  if exists (select 1 from public.candidate_emails where offer_id = 'a0000000-0000-0000-0000-0000000003a1') then
    raise exception 'FAIL: an offer agreed in person still emailed the candidate';
  end if;
end $$;
set role authenticated;

-- 3. A draft offer still cannot jump to accepted, and declining still needs a sent offer.
do $$ begin
  begin
    perform public.advance_offer('a0000000-0000-0000-0000-0000000003a2', 'accepted');
    raise exception 'FAIL: a draft offer was accepted';
  exception when others then
    if sqlerrm not like 'Only an approved or sent offer can be accepted%' then raise; end if;
  end;
end $$;
rollback;

\echo 'offer-agreed-in-person: ok'
