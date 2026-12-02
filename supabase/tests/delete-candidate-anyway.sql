-- Run after smoke.sql on the disposable local database only.
-- 0144: delete_candidate(p_force) takes the candidate with their applications, notes and files;
--   without p_force it refuses as before; a hire is never deleted.  Ada (…04): platform admin.
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000006a1', '10000000-0000-0000-0000-00000000000b', 'Delete cand job', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000006a1', 'Delete Me'),
  ('80000000-0000-0000-0000-0000000006a2', 'Hired Me');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-0000000006a1', '70000000-0000-0000-0000-0000000006a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000006a1', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-0000000006a2', '70000000-0000-0000-0000-0000000006a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000006a2', 'hired', 'hired');
insert into public.offers (id, application_id, company_id, status) values
  ('a0000000-0000-0000-0000-0000000006a1', '90000000-0000-0000-0000-0000000006a1', '10000000-0000-0000-0000-00000000000b', 'draft');
insert into public.candidate_notes (candidate_id, body) values ('80000000-0000-0000-0000-0000000006a1', 'A note.');

set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$ begin
  begin
    perform public.delete_candidate('80000000-0000-0000-0000-0000000006a1');
    raise exception 'FAIL: deleted without p_force';
  exception when others then
    if sqlerrm not like '%Archive them instead.' then raise; end if;
  end;
  begin
    perform public.delete_candidate('80000000-0000-0000-0000-0000000006a2', true);
    raise exception 'FAIL: deleted a hire';
  exception when others then
    if sqlerrm <> 'Hired Me was hired, so they stay on the record. Archive them instead.' then raise; end if;
  end;
end $$;

do $$
declare r jsonb;
begin
  r := public.delete_candidate('80000000-0000-0000-0000-0000000006a1', true);
  if (r->>'applications')::int <> 1 then raise exception 'FAIL: answered %', r; end if;
  if exists (select 1 from public.candidates where id = '80000000-0000-0000-0000-0000000006a1') then
    raise exception 'FAIL: the candidate is still there';
  end if;
  if exists (select 1 from public.offers where id = 'a0000000-0000-0000-0000-0000000006a1') then
    raise exception 'FAIL: the offer outlived the candidate';
  end if;
end $$;
rollback;

\echo 'delete-candidate-anyway: ok'
