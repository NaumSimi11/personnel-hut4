-- Run after smoke.sql on the disposable local database only.
-- 0141: a closed job can be deleted with its candidates; an open one, or one with a hire, cannot.
--   Ada (…04): platform admin. Omar (…03): no grants in B.
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b', 'Closed with people', 'closed'),
  ('70000000-0000-0000-0000-0000000003a2', '10000000-0000-0000-0000-00000000000b', 'Still open', 'open'),
  ('70000000-0000-0000-0000-0000000003a3', '10000000-0000-0000-0000-00000000000b', 'Closed with a hire', 'closed');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000003a1', 'Delete A'),
  ('80000000-0000-0000-0000-0000000003a2', 'Delete B');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-0000000003a1', '70000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000003a1', 'offer', 'offer_declined'),
  ('90000000-0000-0000-0000-0000000003a2', '70000000-0000-0000-0000-0000000003a2', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000003a2', 'screening', 'sourced'),
  ('90000000-0000-0000-0000-0000000003a3', '70000000-0000-0000-0000-0000000003a3', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000003a2', 'hired', 'hired');
insert into public.offers (id, application_id, company_id, status) values
  ('a0000000-0000-0000-0000-0000000003a1', '90000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b', 'declined');
insert into public.approval_tasks (id, company_id, subject_type, subject_id, round, position, label, status) values
  ('c0000000-0000-0000-0000-0000000003a1', '10000000-0000-0000-0000-00000000000b', 'offer',
   'a0000000-0000-0000-0000-0000000003a1', 1, 1, 'Delete step', 'superseded');

set role authenticated;

-- Someone without jobs.edit may not.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  begin
    perform public.delete_closed_job('70000000-0000-0000-0000-0000000003a1');
    raise exception 'FAIL: deleted without jobs.edit';
  exception when insufficient_privilege then null;
  end;
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- An open job is closed first.
do $$ begin
  begin
    perform public.delete_closed_job('70000000-0000-0000-0000-0000000003a2');
    raise exception 'FAIL: deleted an open job';
  exception when others then
    if sqlerrm <> 'Only a closed job can be deleted with its candidates. Close it first.' then raise; end if;
  end;
end $$;

-- A job someone was hired through stays.
do $$ begin
  begin
    perform public.delete_closed_job('70000000-0000-0000-0000-0000000003a3');
    raise exception 'FAIL: deleted a job with a hire';
  exception when others then
    if sqlerrm <> 'Someone was hired through this job, so it stays as their record.' then raise; end if;
  end;
end $$;

-- A closed job goes, with its applications, offers and their approval steps.
do $$
declare r jsonb;
begin
  r := public.delete_closed_job('70000000-0000-0000-0000-0000000003a1');
  if (r->>'applications')::int <> 1 or (r->>'offers')::int <> 1 then
    raise exception 'FAIL: delete answered %', r;
  end if;
  if exists (select 1 from public.jobs where id = '70000000-0000-0000-0000-0000000003a1') then
    raise exception 'FAIL: the job is still there';
  end if;
  if exists (select 1 from public.applications where id = '90000000-0000-0000-0000-0000000003a1') then
    raise exception 'FAIL: the application outlived its job';
  end if;
  if exists (select 1 from public.approval_tasks where id = 'c0000000-0000-0000-0000-0000000003a1') then
    raise exception 'FAIL: the offer''s approval step outlived its offer';
  end if;
  if not exists (select 1 from public.candidates where id = '80000000-0000-0000-0000-0000000003a1') then
    raise exception 'FAIL: the candidate went with the job';
  end if;
end $$;
rollback;

\echo 'delete-closed-job: ok'
