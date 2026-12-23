-- Run after smoke.sql on the disposable local database only.
-- 0149 (HR, 16 Dec): working a candidate depends on the application being open,
-- never on the job being Draft rather than Ready.
--   1. On a draft job, Company HR moves a candidate's status, writes a note and books an interview.
--   2. The last hire on a draft job fills it, as on a Ready or Open one.
--   3. Reopening a cancelled request brings a never-opened job back as Ready (0142, unchanged).
--   Bea (…05): Company HR in B. Ada (…04): platform admin.
begin;
reset role;
set app.test_uid = '';
insert into public.hiring_requests (id, company_id, title, status, headcount) values
  ('b0000000-0000-0000-0000-0000000149a1', '10000000-0000-0000-0000-00000000000b', 'Draft and cancelled', 'approved', 1);
insert into public.jobs (id, company_id, title, status, description) values
  ('70000000-0000-0000-0000-0000000149a1', '10000000-0000-0000-0000-00000000000b', 'Draft job, worked', 'draft', '');
insert into public.jobs (id, company_id, title, status, description, hiring_request_id) values
  ('70000000-0000-0000-0000-0000000149a2', '10000000-0000-0000-0000-00000000000b', 'Draft and cancelled', 'draft', '',
   'b0000000-0000-0000-0000-0000000149a1');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000149a1', 'Draft Worked');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-0000000149a1', '70000000-0000-0000-0000-0000000149a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000149a1', 'screening', 'sourced');

-- 1. Company HR works the candidate while the job is still a draft.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
select public.set_application_status(array['90000000-0000-0000-0000-0000000149a1']::uuid[], 'contacted', null);
insert into public.application_events (application_id, kind, body, actor_id)
  values ('90000000-0000-0000-0000-0000000149a1', 'note', 'Called, keen.', '20000000-0000-0000-0000-000000000005');
insert into public.interviews (application_id, company_id, kind, scheduled_at)
  values ('90000000-0000-0000-0000-0000000149a1', '10000000-0000-0000-0000-00000000000b', 'phone', now() + interval '1 day');
do $$
begin
  if (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000149a1') <> 'contacted' then
    raise exception 'FAIL: the status did not move on a draft job';
  end if;
  if not exists (select 1 from public.interviews where application_id = '90000000-0000-0000-0000-0000000149a1') then
    raise exception 'FAIL: no interview was booked on a draft job';
  end if;
end $$;

-- 2. The hire fills the draft job (headcount 1 for a job with no request).
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
update public.applications set stage_key = 'hired', sub_status_key = null
 where id = '90000000-0000-0000-0000-0000000149a1';
do $$
begin
  if (select status from public.jobs where id = '70000000-0000-0000-0000-0000000149a1') <> 'filled' then
    raise exception 'FAIL: the last hire left the draft job %',
      (select status from public.jobs where id = '70000000-0000-0000-0000-0000000149a1');
  end if;
end $$;

-- 3. Cancel and reopen: the never-opened draft job comes back Ready, not stuck in Draft.
set role authenticated;
select public.cancel_hiring_request('b0000000-0000-0000-0000-0000000149a1', 'Budget frozen.');
select public.reopen_hiring_request('b0000000-0000-0000-0000-0000000149a1');
do $$
begin
  if (select status from public.jobs where id = '70000000-0000-0000-0000-0000000149a2') <> 'ready' then
    raise exception 'FAIL: the reopened job came back %',
      (select status from public.jobs where id = '70000000-0000-0000-0000-0000000149a2');
  end if;
end $$;
rollback;

\echo 'draft-job-workable: ok'
