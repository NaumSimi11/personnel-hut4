-- Run after smoke.sql on the disposable local database only.
-- 0147: an archived company leaves the Overview — its setup gaps and its hiring counts.
--   Ada (…04): platform admin. Company C (…0c) was archived by smoke.sql; The Holding (…0e) is live.
begin;
reset role;
set app.test_uid = '';
-- Company F: no IT person, no General Administrator, an open job with a live application.
insert into public.companies (id, kind, name, short_code) values
  ('10000000-0000-0000-0000-0000000001f0', 'company', 'Company F (closing)', 'F');
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000001f0', '10000000-0000-0000-0000-0000000001f0', 'Archived-company job', 'open');
insert into public.hiring_requests (id, company_id, title, status) values
  ('60000000-0000-0000-0000-0000000001f0', '10000000-0000-0000-0000-0000000001f0', 'Archived-company request', 'submitted');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000001f0', 'Fenna Applicant');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-0000000001f0', '70000000-0000-0000-0000-0000000001f0', '10000000-0000-0000-0000-0000000001f0',
   '80000000-0000-0000-0000-0000000001f0');
-- The holding has a gap too, and keeps it on the banner.
delete from public.workflow_owners where company_id = '10000000-0000-0000-0000-00000000000e';

set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- While live, Company F shows on both.
do $$ begin
  if not exists (select 1 from jsonb_array_elements(public.setup_gaps()->'companies') c
                  where c->>'company_id' = '10000000-0000-0000-0000-0000000001f0') then
    raise exception 'FAIL: a live company''s gap is missing from setup_gaps';
  end if;
  if not exists (select 1 from jsonb_array_elements(public.hiring_summary()->'by_job') j
                  where j->>'job_id' = '70000000-0000-0000-0000-0000000001f0') then
    raise exception 'FAIL: a live company''s job is missing from hiring_summary';
  end if;
  if not exists (select 1 from jsonb_array_elements(public.hiring_summary()->'recent') r
                  where r->>'application_id' = '90000000-0000-0000-0000-0000000001f0') then
    raise exception 'FAIL: a live company''s application is missing from hiring_summary.recent';
  end if;
end $$;

reset role;
set app.test_uid = '';
update public.companies set archived_at = now() where id = '10000000-0000-0000-0000-0000000001f0';
set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- Archived, it is gone from both; the holding stays; Company C never shows.
do $$
declare g jsonb := public.setup_gaps(); s jsonb := public.hiring_summary();
begin
  if exists (select 1 from jsonb_array_elements(g->'companies') c
              where c->>'company_id' in ('10000000-0000-0000-0000-0000000001f0', '10000000-0000-0000-0000-00000000000c')) then
    raise exception 'FAIL: setup_gaps still names an archived company: %', g;
  end if;
  if not exists (select 1 from jsonb_array_elements(g->'companies') c
                  where c->>'company_id' = '10000000-0000-0000-0000-00000000000e') then
    raise exception 'FAIL: the holding''s gap left setup_gaps';
  end if;
  if exists (select 1 from jsonb_array_elements(s->'by_job') j
              where j->>'job_id' = '70000000-0000-0000-0000-0000000001f0') then
    raise exception 'FAIL: hiring_summary still counts an archived company''s job';
  end if;
  if exists (select 1 from jsonb_array_elements(s->'recent') r
              where r->>'application_id' = '90000000-0000-0000-0000-0000000001f0') then
    raise exception 'FAIL: hiring_summary still lists an archived company''s application';
  end if;
end $$;
rollback;

\echo 'archived-companies: ok'
